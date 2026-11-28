// Il profilo vivo: la nota veloce (24 ore, solo amici), lo stato scritto negli elenchi, e per un amico cosa sta
// ascoltando e la stanza che ospita, sempre dentro la privacy di chi ascolta.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, track, at } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const HOUR = 3600 * 1000;
const patch = (who, body, headers) => w.call('PATCH', '/v1/me', body, who.token, headers);
const profileOf = (viewer, handle, headers) => w.call('GET', `/v1/users/${handle}`, null, viewer.token, headers);
const friendsOf = async (who, headers) => (await w.call('GET', '/v1/friends', null, who.token, headers)).body.friends;
const activityOf = async (who, headers) => (await w.call('GET', '/v1/friends/activity', null, who.token, headers)).body.items;
const listen = (who, n = 1, extra = {}, headers) => w.call('PUT', '/v1/me/presence', { track: track(n), position_ms: 1000, playing: true, ...extra }, who.token, headers);
// Apre una stanza come la apre l'app: crea, entra col socket, e aspetta che il registro dei presenti la conosca.
const hostRoom = async (who) => {
  const created = await w.call('POST', '/v1/jams', {}, who.token);
  assert.equal(created.status, 201, created.text);
  const socket = await w.socket(created.body.code, who.token);
  await socket.state((state) => state.people.length === 1);
  await w.until(async () => await w.db.prepare('SELECT 1 AS x FROM jam_members WHERE code = ?1').bind(created.body.code).first());
  return { code: created.body.code, socket };
};
const pair = async (handle, other) => {
  const a = await w.account(handle);
  const b = await w.account(other);
  await w.befriend(a, b);
  return [a, b];
};

// ---------- La nota veloce ----------

test('nota: 60 caratteri su una riga, dura 24 ore dal momento in cui si scrive, la scadenza non la sceglie il client', async () => {
  const anna = await w.account('nota.base');
  const t0 = Date.now();
  const set = await patch(anna, { note: { text: '  ascolto solo questo  ', expires_at: t0 + 999 * HOUR } }, at(t0));
  assert.equal(set.status, 200, set.text);
  assert.deepEqual(set.body.user.note, { text: 'ascolto solo questo', expires_at: t0 + 24 * HOUR, created_at: t0 });

  // Si legge anche in GET /v1/me, e un testo vale come { text }.
  assert.equal((await w.call('GET', '/v1/me', null, anna.token, at(t0 + 1000))).body.user.note.text, 'ascolto solo questo');
  assert.equal((await patch(anna, { note: 'solo testo' }, at(t0))).body.user.note.text, 'solo testo');

  // Sessanta caratteri veri (un'emoji vale uno) vanno, sessantuno no; niente a capo.
  assert.equal((await patch(anna, { note: { text: '🎧'.repeat(60) } })).status, 200);
  for (const note of [{ text: 'x'.repeat(61) }, { text: 'due\nrighe' }, { text: 5 }, 12, [], { text: ['a'] }]) {
    const res = await patch(anna, { note });
    assert.equal(res.status, 400, JSON.stringify(note));
    assert.equal(res.body.error, 'invalid_note');
  }
  // Una richiesta sbagliata non ha toccato la nota di prima.
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.user.note.text, '🎧'.repeat(60));
});

test('nota: scrivere di nuovo rimette le 24 ore, scaduta sparisce da sola, null e testo vuoto la tolgono', async () => {
  const anna = await w.account('nota.tempo');
  const t0 = Date.now();
  await patch(anna, { note: { text: 'prima' } }, at(t0));
  const second = await patch(anna, { note: { text: 'seconda' } }, at(t0 + 20 * HOUR));
  assert.equal(second.body.user.note.expires_at, t0 + 44 * HOUR, 'riscritta: 24 ore da adesso');

  const read = (ms) => w.call('GET', '/v1/me', null, anna.token, at(ms));
  assert.equal((await read(t0 + 43 * HOUR)).body.user.note.text, 'seconda');
  assert.equal((await read(t0 + 44 * HOUR)).body.user.note, null, 'allo scadere sparisce, senza che nessuno scriva niente');
  assert.equal((await read(t0 + 50 * HOUR)).body.user.note, null);

  await patch(anna, { note: { text: 'tolgo' } }, at(t0));
  assert.equal((await patch(anna, { note: null }, at(t0))).body.user.note, null);
  await patch(anna, { note: { text: 'ancora' } }, at(t0));
  assert.equal((await patch(anna, { note: { text: '   ' } }, at(t0))).body.user.note, null, 'solo spazi: vuota');
  await patch(anna, { note: 'di nuovo' }, at(t0));
  assert.equal((await patch(anna, { note: '' }, at(t0))).body.user.note, null);
  // Le altre modifiche non toccano la nota (né ne rimettono la scadenza).
  await patch(anna, { note: { text: 'resta' } }, at(t0));
  await patch(anna, { bio: 'cambio la bio' }, at(t0 + 10 * HOUR));
  assert.equal((await read(t0 + 11 * HOUR)).body.user.note.expires_at, t0 + 24 * HOUR);
});

test('nota: la vedono gli amici (profilo, elenco, ascolti) e chi la scrive; gli altri no', async () => {
  const [anna, bruno] = await pair('nota.amica', 'nota.amico');
  const estraneo = await w.account('nota.estraneo');
  const pending = await w.account('nota.in.attesa');
  await w.call('POST', '/v1/friends/requests', { handle: 'nota.amica' }, pending.token);

  await patch(anna, { note: { text: 'oggi solo dischi lenti' } });
  await listen(anna, 3);

  const asFriend = (await profileOf(bruno, 'nota.amica')).body.user;
  assert.equal(asFriend.relation, 'friend');
  assert.equal(asFriend.note.text, 'oggi solo dischi lenti');
  assert.equal((await profileOf(anna, 'nota.amica')).body.user.note.text, 'oggi solo dischi lenti', 'chi la scrive la vede');
  assert.equal((await profileOf(estraneo, 'nota.amica')).body.user.note, null);
  assert.equal((await profileOf(pending, 'nota.amica')).body.user.note, null, 'una richiesta non basta');

  assert.equal((await friendsOf(bruno)).find((f) => f.handle === 'nota.amica').note.text, 'oggi solo dischi lenti');
  assert.equal((await activityOf(bruno))[0].note.text, 'oggi solo dischi lenti');
  // Nell'elenco dell'altro verso la nota di bruno non c'è (non ne ha scritta una).
  assert.equal((await friendsOf(anna)).find((f) => f.handle === 'nota.amico').note, null);

  // Dopo 25 ore: sparita dal profilo, dall'elenco e dagli ascolti.
  const later = at(Date.now() + 25 * HOUR);
  assert.equal((await profileOf(bruno, 'nota.amica', later)).body.user.note, null);
  assert.equal((await friendsOf(bruno, later)).find((f) => f.handle === 'nota.amica').note, null);

  // Se l'amicizia finisce la nota non si vede più.
  const friend = (await friendsOf(bruno)).find((f) => f.handle === 'nota.amica');
  await w.call('DELETE', `/v1/friends/${friend.id}`, null, bruno.token);
  assert.equal((await profileOf(bruno, 'nota.amica')).body.user.note, null);
});

// ---------- Lo stato scritto ----------

test('stato: emoji vera, testo fino a 60, scade da solo; sta nel profilo, nell’elenco degli amici e negli ascolti', async () => {
  const [anna, bruno] = await pair('stato.anna', 'stato.bruno');
  const t0 = Date.now();
  const set = await patch(anna, { status: { emoji: '☕', text: 'caffè e cuffie', expires_at: t0 + HOUR } }, at(t0));
  assert.equal(set.status, 200, set.text);
  assert.deepEqual(set.body.user.status, { emoji: '☕', text: 'caffè e cuffie', expires_at: t0 + HOUR });
  await listen(anna, 4, {}, at(t0));

  const expected = { emoji: '☕', text: 'caffè e cuffie', expires_at: t0 + HOUR };
  assert.deepEqual((await profileOf(bruno, 'stato.anna', at(t0))).body.user.status, expected);
  assert.deepEqual((await friendsOf(bruno, at(t0))).find((f) => f.handle === 'stato.anna').status, expected);
  assert.deepEqual((await activityOf(bruno, at(t0)))[0].status, expected);
  // Chi non è amico lo vede sul profilo (lo stato è pubblico, a differenza della nota).
  const estraneo = await w.account('stato.estraneo');
  assert.deepEqual((await profileOf(estraneo, 'stato.anna', at(t0))).body.user.status, expected);

  // Un'ora dopo non c'è più, da nessuna parte.
  const later = at(t0 + HOUR);
  assert.equal((await profileOf(bruno, 'stato.anna', later)).body.user.status, null);
  assert.equal((await friendsOf(bruno, later)).find((f) => f.handle === 'stato.anna').status, null);
  assert.equal((await activityOf(bruno, later))[0].status, null);
  assert.equal((await w.call('GET', '/v1/me', null, anna.token, later)).body.user.status, null);

  // Senza scadenza resta.
  await patch(anna, { status: { emoji: '🎧', text: 'sempre in cuffia' } }, at(t0));
  assert.equal((await friendsOf(bruno, at(t0 + 60 * 24 * HOUR))).find((f) => f.handle === 'stato.anna').status.text, 'sempre in cuffia');
  // Solo l'emoji vale, o solo il testo; niente di tutti e due lo toglie.
  assert.equal((await patch(anna, { status: { emoji: '🌙' } })).body.user.status.text, '');
  assert.equal((await patch(anna, { status: { text: 'solo parole' } })).body.user.status.emoji, null);
  assert.equal((await patch(anna, { status: { emoji: '', text: '' } })).body.user.status, null);
});

test('stato: l’emoji deve essere un’emoji (bandiere e tasti con la cornice vanno, lettere no)', async () => {
  const anna = await w.account('stato.emoji');
  for (const emoji of ['🎧', '🏳️‍🌈', '🇮🇹', '1️⃣', '👩‍💻', '☕']) {
    assert.equal((await patch(anna, { status: { emoji, text: 'ok' } })).status, 200, emoji);
  }
  for (const emoji of ['ciao', 'a', '7', 'due emoji', '🎧 🎧']) {
    const res = await patch(anna, { status: { emoji, text: 'no' } });
    assert.equal(res.status, 400, emoji);
    assert.equal(res.body.error, 'invalid_status');
  }
});

// ---------- Cosa sta ascoltando un amico, e la sua stanza ----------

test('now_playing: lo vede un amico, con posizione e istante dell’ultimo aggiornamento; nessun altro', async () => {
  const [anna, bruno] = await pair('suona.anna', 'suona.bruno');
  const estraneo = await w.account('suona.estraneo');
  const pending = await w.account('suona.in.attesa');
  await w.call('POST', '/v1/friends/requests', { handle: 'suona.anna' }, pending.token);

  const user = async (who) => (await profileOf(who, 'suona.anna')).body.user;
  assert.equal((await user(bruno)).now_playing, null, 'non ascolta niente');
  assert.equal((await user(bruno)).jam, null);

  const t0 = Date.now();
  await listen(anna, 7, { position_ms: 42_000, context: { kind: 'playlist', id: 'pl-1', name: 'Mattina' } }, at(t0));
  const seen = (await profileOf(bruno, 'suona.anna', at(t0 + 5000))).body.user.now_playing;
  assert.deepEqual(Object.keys(seen).sort(), ['context', 'playing', 'position_ms', 'track', 'updated_at']);
  assert.deepEqual(seen.track, track(7));
  assert.equal(seen.playing, true);
  assert.equal(seen.position_ms, 42_000, 'la posizione di quando l’ha detto: il resto lo calcola il client');
  assert.equal(seen.updated_at, t0);
  assert.deepEqual(seen.context, { kind: 'playlist', id: 'pl-1', name: 'Mattina' });
  // Uguale a quello che dice l'elenco degli ascolti.
  const entry = (await activityOf(bruno, at(t0 + 5000)))[0];
  assert.deepEqual({ ...entry, user: undefined, status: undefined, note: undefined, my_reaction: undefined, can_react: undefined }, { ...seen, user: undefined, status: undefined, note: undefined, my_reaction: undefined, can_react: undefined });

  for (const who of [estraneo, pending]) assert.equal((await user(who)).now_playing, null, 'solo gli amici');
  assert.equal((await user(anna)).now_playing, null, 'il proprio lo sa già il lettore');

  // In pausa: resta, ma non suona. Dopo più di due minuti senza aggiornamenti vale come «ultimo ascolto».
  await listen(anna, 8, { position_ms: 9000, playing: false }, at(t0 + 10_000));
  assert.equal((await profileOf(bruno, 'suona.anna', at(t0 + 11_000))).body.user.now_playing.playing, false);
  await listen(anna, 9, { position_ms: 1000 }, at(t0 + 20_000));
  assert.equal((await profileOf(bruno, 'suona.anna', at(t0 + 21_000))).body.user.now_playing.playing, true);
  assert.equal((await profileOf(bruno, 'suona.anna', at(t0 + 20_000 + 3 * 60_000))).body.user.now_playing.playing, false);
  // Oltre una settimana senza segni non si mostra più.
  assert.equal((await profileOf(bruno, 'suona.anna', at(t0 + 8 * 24 * HOUR))).body.user.now_playing, null);
});

test('now_playing: con la condivisione spenta o in sessione privata non c’è niente, nemmeno la stanza', async () => {
  const [anna, bruno] = await pair('privata.anna', 'privata.bruno');
  const seen = async (headers) => (await profileOf(bruno, 'privata.anna', headers)).body.user;
  const created = { body: await hostRoom(anna) };
  await listen(anna, 2);
  const before = await seen();
  assert.equal(before.now_playing.track.title, 'Brano 2');
  assert.deepEqual(before.jam, { code: created.body.code });

  // Sessione privata: sparisce subito (la presenza si cancella) e la stanza non si mostra.
  const t0 = Date.now();
  await patch(anna, { privacy: { private_until: t0 + 2 * HOUR } }, at(t0));
  const priv = await seen(at(t0 + 1000));
  assert.equal(priv.now_playing, null);
  assert.equal(priv.jam, null);
  // Finita la sessione privata la stanza (ancora aperta) torna a vedersi; l'ascolto riparte col prossimo aggiornamento.
  const over = await seen(at(t0 + 3 * HOUR));
  assert.deepEqual(over.jam, { code: created.body.code });
  assert.equal(over.now_playing, null);

  // Condivisione spenta: né ascolto né stanza, anche se la stanza è aperta e la presenza ci sarebbe.
  await patch(anna, { privacy: { private_until: null } });
  await listen(anna, 5);
  assert.equal((await seen()).now_playing.track.title, 'Brano 5');
  await patch(anna, { privacy: { share_listening: 'off' } });
  assert.equal((await seen()).now_playing, null);
  assert.equal((await seen()).jam, null);
  await patch(anna, { privacy: { share_listening: 'friends' } });
  assert.deepEqual((await seen()).jam, { code: created.body.code });
  created.body.socket.close();
});

test('jam: l’amico che ospita una stanza ha il suo codice sul profilo, solo per gli amici; chiusa sparisce', async () => {
  const [anna, bruno] = await pair('stanza.anna', 'stanza.bruno');
  const estraneo = await w.account('stanza.estraneo');
  const jamOf = async (who) => (await profileOf(who, 'stanza.anna')).body.user.jam;
  assert.equal(await jamOf(bruno), null);

  // Appena creata, prima che chi la ospita ci entri, non si propone: non c'è nessuno.
  const created = await w.call('POST', '/v1/jams', {}, anna.token);
  const code = created.body.code;
  assert.equal(await jamOf(bruno), null, 'una stanza dove non è entrato nessuno non si offre');
  const host = await w.socket(code, anna.token);
  await host.state((s) => s.people.length === 1);
  await w.until(async () => (await jamOf(bruno))?.code === code);
  assert.deepEqual(await jamOf(bruno), { code }, 'anche senza che stia suonando niente');
  assert.equal((await profileOf(bruno, 'stanza.anna')).body.user.now_playing, null);
  assert.equal(await jamOf(estraneo), null, 'gli estranei non vedono il codice');
  assert.equal(await jamOf(anna), null, 'né io il mio: la stanza la conosco già');

  // Chi entra nella stanza di un amico come ospite non la «ospita»: sul suo profilo non compare niente.
  const room = await w.socket(code, bruno.token);
  await room.state((s) => s.people.length === 2);
  assert.equal((await profileOf(anna, 'stanza.bruno')).body.user.jam, null);

  // L'ospite passa a bruno: ora è lui a ospitarla.
  host.send({ t: 'host', user_id: bruno.id });
  await w.until(async () => (await w.db.prepare('SELECT host_id FROM jams WHERE code = ?1').bind(code).first())?.host_id === bruno.id);
  assert.equal(await jamOf(bruno), null);
  assert.deepEqual((await profileOf(anna, 'stanza.bruno')).body.user.jam, { code });

  // Chiusa la stanza, il codice sparisce dal profilo.
  room.send({ t: 'end' });
  await room.next((m) => m.t === 'ended');
  await w.until(async () => !(await w.db.prepare('SELECT 1 AS x FROM jams WHERE code = ?1').bind(code).first()));
  assert.equal((await profileOf(anna, 'stanza.bruno')).body.user.jam, null);
  host.close();
  room.close();
});

test('jam: una stanza rimasta vuota (chi la ospitava è uscito) non si offre più', async () => {
  const [anna, bruno] = await pair('vuota.anna', 'vuota.bruno');
  const { code, socket } = await hostRoom(anna);
  assert.deepEqual((await profileOf(bruno, 'vuota.anna')).body.user.jam, { code });
  socket.close();
  await w.until(async () => !(await w.db.prepare('SELECT 1 AS x FROM jam_members WHERE code = ?1').bind(code).first()));
  // La riga della stanza c'è ancora (si chiude da sola dopo 5 minuti), ma dentro non c'è nessuno.
  assert.ok(await w.db.prepare('SELECT 1 AS x FROM jams WHERE code = ?1').bind(code).first());
  assert.equal((await profileOf(bruno, 'vuota.anna')).body.user.jam, null);
});

test('blocco: chi è bloccato non vede più niente, nemmeno nota, ascolto o stanza', async () => {
  const [anna, bruno] = await pair('blocco.anna', 'blocco.bruno');
  await patch(anna, { note: 'ciao amici' });
  await listen(anna, 1);
  await w.call('POST', '/v1/jams', {}, anna.token);
  assert.equal((await profileOf(bruno, 'blocco.anna')).status, 200);
  await w.call('POST', '/v1/blocks', { user_id: anna.id }, bruno.token);
  assert.equal((await profileOf(bruno, 'blocco.anna')).status, 404);
  assert.equal((await profileOf(anna, 'blocco.bruno')).status, 404);
  assert.deepEqual(await activityOf(bruno), []);
});
