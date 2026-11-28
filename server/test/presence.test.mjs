// Cosa ascoltano gli amici, e la privacy applicata dal server: con la condivisione spenta o in sessione privata
// non si salva nulla; l'elenco esce solo per gli amici; dopo 2 minuti è «ultimo ascolto».
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, track } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const listen = (who, n = 1, extra = {}) => w.call('PUT', '/v1/me/presence', { track: track(n), position_ms: 1000, playing: true, ...extra }, who.token);
const activity = async (who) => (await w.call('GET', '/v1/friends/activity', null, who.token)).body.items;
const stored = async (who) => w.db.prepare('SELECT * FROM presence WHERE user_id = ?1').bind(who.id).first();
const privacy = (who, settings) => w.call('PATCH', '/v1/me', { privacy: settings }, who.token);

test('un amico vede cosa ascolto, col brano com’era e il contesto', async () => {
  const anna = await w.account('anna', { display_name: 'Anna' });
  const bruno = await w.account('bruno');
  await w.befriend(anna, bruno);
  assert.deepEqual(await activity(bruno), []);

  const res = await listen(anna, 7, { position_ms: 42_000, context: { kind: 'playlist', id: 'pl-1', name: 'Mattina' } });
  assert.equal(res.status, 200);
  assert.deepEqual(res.body, { shared: true, presence_seconds: 30 });

  const [entry] = await activity(bruno);
  assert.deepEqual(Object.keys(entry).sort(), ['can_react', 'context', 'my_reaction', 'note', 'playing', 'position_ms', 'status', 'track', 'updated_at', 'user']);
  assert.deepEqual(entry.user, { id: anna.id, handle: 'anna', display_name: 'Anna', avatar: null, accent: null });
  assert.deepEqual(entry.track, track(7), 'l’istantanea torna uguale');
  assert.equal(entry.playing, true);
  assert.equal(entry.position_ms, 42_000);
  assert.deepEqual(entry.context, { kind: 'playlist', id: 'pl-1', name: 'Mattina' });
  assert.ok(Date.now() - entry.updated_at < 5000);

  // Un brano nuovo prende il posto di quello di prima: una riga sola per persona.
  await listen(anna, 8, { playing: false });
  const after = await activity(bruno);
  assert.equal(after.length, 1);
  assert.equal(after[0].track.title, 'Brano 8');
  assert.equal(after[0].playing, false);
  assert.equal(after[0].context, null);
  assert.deepEqual(await activity(anna), [], 'bruno non ha ascoltato niente');
});

test('share_listening = off: non si salva nulla, e quello che c’era sparisce subito', async () => {
  const anna = await w.account('spenta');
  const bruno = await w.account('amico.di.spenta');
  await w.befriend(anna, bruno);
  await listen(anna);
  assert.equal((await activity(bruno)).length, 1);

  await privacy(anna, { share_listening: 'off' });
  assert.equal(await stored(anna), null, 'la riga va via appena si spegne');
  assert.deepEqual(await activity(bruno), []);

  const res = await listen(anna, 2);
  assert.equal(res.status, 200);
  assert.deepEqual(res.body, { shared: false, presence_seconds: 30 });
  assert.equal(await stored(anna), null, 'con la condivisione spenta nel database non entra niente');
  assert.deepEqual(await activity(bruno), []);

  await privacy(anna, { share_listening: 'friends' });
  assert.deepEqual(await activity(bruno), [], 'riaccendere non fa riapparire il passato');
  await listen(anna, 3);
  assert.equal((await activity(bruno))[0].track.title, 'Brano 3');
});

test('sessione privata: niente si salva finché dura, poi si riprende', async () => {
  const anna = await w.account('privata');
  const bruno = await w.account('amico.di.privata');
  await w.befriend(anna, bruno);
  await listen(anna);
  await privacy(anna, { private_until: Date.now() + 3_600_000 });
  assert.equal(await stored(anna), null);
  assert.deepEqual((await listen(anna, 2)).body, { shared: false, presence_seconds: 30 });
  assert.equal(await stored(anna), null);
  assert.deepEqual(await activity(bruno), []);

  // Finita la sessione privata (qui: riportata nel passato) si torna a condividere.
  await w.db.prepare('UPDATE users SET private_until = ?2 WHERE id = ?1').bind(anna.id, Date.now() - 1).run();
  assert.deepEqual((await listen(anna, 3)).body, { shared: true, presence_seconds: 30 });
  assert.equal((await activity(bruno))[0].track.title, 'Brano 3');
});

test('una riga rimasta nel database non esce se chi l’ha scritta ora non condivide', async () => {
  // Difesa in più: l'elenco ricontrolla le impostazioni dell'amico, non si fida della sola esistenza della riga.
  const anna = await w.account('doppio.controllo');
  const bruno = await w.account('amico.del.controllo');
  await w.befriend(anna, bruno);
  await listen(anna);
  await w.db.prepare("UPDATE users SET share_listening = 'off' WHERE id = ?1").bind(anna.id).run();
  assert.deepEqual(await activity(bruno), []);
  await w.db.prepare("UPDATE users SET share_listening = 'friends', private_until = ?2 WHERE id = ?1").bind(anna.id, Date.now() + 60_000).run();
  assert.deepEqual(await activity(bruno), []);
});

test('solo gli amici: chi non lo è, chi lo era e chi è bloccato non vedono niente', async () => {
  const anna = await w.account('ascolta');
  const amico = await w.account('amico.vero');
  const estraneo = await w.account('non.amico');
  const richiedente = await w.account('solo.richiesta');
  const ex = await w.account('ex.amico');
  const bloccato = await w.account('poi.bloccato');
  await w.befriend(anna, amico);
  await w.befriend(anna, ex);
  await w.befriend(anna, bloccato);
  await w.call('POST', '/v1/friends/requests', { handle: 'ascolta' }, richiedente.token);
  await listen(anna);

  assert.equal((await activity(amico)).length, 1);
  assert.deepEqual(await activity(estraneo), []);
  assert.deepEqual(await activity(richiedente), [], 'una richiesta in sospeso non basta');

  await w.call('DELETE', `/v1/friends/${ex.id}`, null, anna.token);
  assert.deepEqual(await activity(ex), []);
  await w.call('POST', '/v1/blocks', { user_id: bloccato.id }, anna.token);
  assert.deepEqual(await activity(bloccato), []);
  // E non esce nemmeno dal profilo pubblico.
  const profile = await w.call('GET', '/v1/users/ascolta', null, estraneo.token);
  assert.ok(!JSON.stringify(profile.body).includes('Brano 1'));
});

test('dopo 2 minuti senza aggiornamenti è «ultimo ascolto»; dopo una settimana non c’è più', async () => {
  const anna = await w.account('ferma');
  const bruno = await w.account('amico.di.ferma');
  await w.befriend(anna, bruno);
  await listen(anna);
  assert.equal((await activity(bruno))[0].playing, true);

  await w.db.prepare('UPDATE presence SET updated_at = ?2 WHERE user_id = ?1').bind(anna.id, Date.now() - 119_000).run();
  assert.equal((await activity(bruno))[0].playing, true, 'entro i 2 minuti sta ancora ascoltando');
  const stale = Date.now() - 121_000;
  await w.db.prepare('UPDATE presence SET updated_at = ?2 WHERE user_id = ?1').bind(anna.id, stale).run();
  const [entry] = await activity(bruno);
  assert.equal(entry.playing, false, 'oltre i 2 minuti: ultimo ascolto');
  assert.equal(entry.track.title, 'Brano 1');
  assert.equal(entry.updated_at, stale);

  await w.db.prepare('UPDATE presence SET updated_at = ?2 WHERE user_id = ?1').bind(anna.id, Date.now() - 8 * 86_400_000).run();
  assert.deepEqual(await activity(bruno), []);
  // Niente cron: le pulizie partono con una richiesta, al massimo una volta l'ora.
  await w.cleanup(bruno.token);
  assert.equal(await stored(anna), null, 'le pulizie la cancellano');
});

test('DELETE smette di condividere subito; i campi sbagliati sono un 400', async () => {
  const anna = await w.account('smette');
  const bruno = await w.account('amico.di.smette');
  await w.befriend(anna, bruno);
  await listen(anna);
  assert.equal((await w.call('DELETE', '/v1/me/presence', null, anna.token)).status, 204);
  assert.deepEqual(await activity(bruno), []);
  assert.equal((await w.call('DELETE', '/v1/me/presence', null, anna.token)).status, 204);

  const bad = [
    [{ track: null }, 'invalid_track'],
    [{ track: { key: 'k' } }, 'invalid_track'],
    [{ track: { title: 'Senza chiave' } }, 'invalid_track'],
    [{ track: track(1, { note: 'x'.repeat(2100) }) }, 'snapshot_too_large'],
    [{ track: track(1), position_ms: -5 }, 'invalid_position_ms'],
    [{ track: track(1), playing: 'sì' }, 'invalid_playing'],
    [{ track: track(1), context: { kind: 'radio' } }, 'invalid_context'],
    [{ track: track(1), context: 'playlist' }, 'invalid_context'],
  ];
  for (const [body, error] of bad) {
    const res = await w.call('PUT', '/v1/me/presence', body, anna.token);
    assert.equal(res.status, 400, JSON.stringify(body).slice(0, 60));
    assert.equal(res.body.error, error);
  }
  assert.equal((await w.call('PUT', '/v1/me/presence', { track: track(1) }, null)).status, 401);
});
