// Ascoltare insieme: stanza, biglietto monouso, WebSocket, coda, permessi, tempo deciso dal server, passaggio
// dell'ospite, chiusura. Il Durable Object vero in Miniflare, con socket veri.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, track, sleep } from './worker.mjs';

let w;
// La stanza vuota si chiude dopo 5 minuti: qui 700 ms, per poterlo vedere.
before(async () => { w = await startWorker({ bindings: { JAM_EMPTY_MS: '700' } }); });
after(async () => { await w?.dispose(); });

const open = async (host, settings = {}) => (await w.call('POST', '/v1/jams', settings, host.token)).body;
const ticket = (who, code) => w.call('POST', `/v1/jams/${code}/ticket`, null, who.token);
const connect = (path) => w.raw(path, { headers: { Upgrade: 'websocket' } });
const info = (who, code) => w.call('GET', `/v1/jams/${code}`, null, who.token);
const ids = (state) => state.people.map((p) => p.user_id);
const titles = (state) => state.queue.map((i) => i.track.title);

test('aprire una stanza: codice di 6 caratteri, impostazioni di base, una per volta', async () => {
  const anna = await w.account('anna', { display_name: 'Anna' });
  const res = await w.call('POST', '/v1/jams', {}, anna.token);
  assert.equal(res.status, 201, res.text);
  assert.match(res.body.code, /^[A-HJKMNP-Z2-9]{6}$/);
  assert.deepEqual(res.body.host, { id: anna.id, handle: 'anna', display_name: 'Anna', avatar: null, accent: null });
  assert.deepEqual(res.body.settings, { guests_can_add: true, guests_can_control: false, only_friends_add: false });

  const seen = await info(anna, res.body.code.toLowerCase());
  assert.equal(seen.status, 200, 'il codice vale anche in minuscolo');
  assert.deepEqual(seen.body, {
    code: res.body.code, host: res.body.host, settings: res.body.settings, people: [], track: null, playing: false,
    title: null, description: '', public: false,
  });

  const again = await w.call('POST', '/v1/jams', {}, anna.token);
  assert.equal(again.status, 409);
  assert.equal(again.body.error, 'already_hosting');
  assert.equal(again.body.code, res.body.code, 'torna il codice della stanza che ha già');

  const bruno = await w.account('bruno');
  const custom = await open(bruno, { guests_can_add: false, guests_can_control: true });
  assert.deepEqual(custom.settings, { guests_can_add: false, guests_can_control: true, only_friends_add: false });
  assert.equal((await w.call('POST', '/v1/jams', { guests_can_add: 'sì' }, await w.account('carla').then((c) => c.token))).status, 400);

  assert.equal((await info(anna, 'ZZZZZZ')).status, 404);
  assert.equal((await info(anna, 'corto')).status, 404);
  assert.equal((await w.call('GET', `/v1/jams/${res.body.code}`, null, null)).status, 401);
});

test('il biglietto apre un solo socket, vale 30 secondi e solo per la sua stanza', async () => {
  const anna = await w.account('biglietti');
  const bruno = await w.account('altra.stanza');
  const { code } = await open(anna);
  const other = await open(bruno);

  const t = await ticket(anna, code);
  assert.equal(t.status, 200);
  assert.match(t.body.ticket, /^tkt_[a-z2-7]{32}$/);
  assert.ok(t.body.expires_at - Date.now() <= 30_000 && t.body.expires_at > Date.now());
  const row = await w.db.prepare('SELECT hash FROM jam_tickets WHERE code = ?1').bind(code).first();
  assert.ok(!row.hash.includes(t.body.ticket.slice(4)), 'nel database c’è solo l’hash');

  // Senza Upgrade non è un WebSocket; nella stanza sbagliata il biglietto non vale (e non si consuma).
  const plain = await w.raw(`/v1/jams/${code}/ws?ticket=${t.body.ticket}`);
  assert.equal(plain.status, 426);
  assert.equal((await connect(`/v1/jams/${other.code}/ws?ticket=${t.body.ticket}`)).status, 401);

  const first = await connect(`/v1/jams/${code}/ws?ticket=${t.body.ticket}`);
  assert.equal(first.status, 101);
  first.webSocket.accept();
  const second = await connect(`/v1/jams/${code}/ws?ticket=${t.body.ticket}`);
  assert.equal(second.status, 401, 'usato una volta, non vale più');
  assert.equal((await second.json()).error, 'invalid_ticket');
  first.webSocket.close(1000, 'fine');

  // Scaduto: dopo 30 secondi non apre niente.
  const late = await ticket(anna, code);
  await w.db.prepare('UPDATE jam_tickets SET expires_at = ?1').bind(Date.now() - 1).run();
  assert.equal((await connect(`/v1/jams/${code}/ws?ticket=${late.body.ticket}`)).status, 401);

  for (const bad of ['', 'tkt_corto', `tkt_${'a'.repeat(32)}`, 'ses_qualcosa']) {
    assert.equal((await connect(`/v1/jams/${code}/ws?ticket=${bad}`)).status, 401);
  }
  assert.equal((await connect(`/v1/jams/${code}/ws`)).status, 401, 'senza biglietto');
  assert.equal((await ticket(anna, 'ZZZZZZ')).status, 404);
  assert.equal((await w.call('POST', `/v1/jams/${code}/ticket`, null, null)).status, 401);
});

test('due persone entrano e ricevono tutte e due lo stato; la coda è in comune', async () => {
  const anna = await w.account('ospite', { display_name: 'Ospite' });
  const bruno = await w.account('invitato', { display_name: 'Invitato' });
  const { code } = await open(anna);

  const a = await w.socket(code, anna.token);
  const first = await a.state();
  assert.deepEqual(Object.keys(first).sort(), ['current', 'host_id', 'people', 'queue', 'rev', 'server_time', 'settings', 't']);
  assert.equal(first.host_id, anna.id);
  assert.deepEqual(ids(first), [anna.id]);
  assert.deepEqual(first.queue, []);
  assert.equal(first.current, null);
  assert.deepEqual(first.settings, { guests_can_add: true, guests_can_control: false, only_friends_add: false });
  assert.ok(Math.abs(first.server_time - Date.now()) < 5000);
  assert.deepEqual(Object.keys(first.people[0]).sort(), ['accent', 'avatar', 'avatar_ring', 'display_name', 'handle', 'joined_at', 'user_id']);
  assert.equal(first.people[0].display_name, 'Ospite');
  assert.equal(first.people[0].avatar_ring, null, 'senza anello scelto');

  const b = await w.socket(code, bruno.token);
  const forA = await a.state((s) => s.people.length === 2);
  const forB = await b.state((s) => s.people.length === 2);
  assert.deepEqual(ids(forA), [anna.id, bruno.id], 'chi è qui da più tempo viene prima');
  assert.deepEqual(forB, forA, 'lo stesso stato a tutti e due');
  assert.ok(forA.rev > first.rev);

  // L'ospite aggiunge; tutti e due vedono la coda, con chi ha aggiunto e quando.
  a.send({ t: 'queue.add', tracks: [track(1), track(2)] });
  const queued = await b.state((s) => s.queue.length === 2);
  assert.deepEqual(titles(queued), ['Brano 1', 'Brano 2']);
  assert.deepEqual(Object.keys(queued.queue[0]).sort(), ['added_at', 'added_by', 'id', 'track']);
  assert.equal(queued.queue[0].added_by, anna.id);
  assert.deepEqual(queued.queue[0].track, track(1));
  assert.equal(queued.current, null, 'aggiungere non fa partire niente');
  await a.state((s) => s.queue.length === 2);

  // Da fuori si vede chi c'è.
  const seen = (await info(bruno, code)).body;
  assert.deepEqual(seen.people.map((p) => p.handle), ['ospite', 'invitato']);
  assert.equal(seen.host.handle, 'ospite');
  a.close();
  b.close();
});

test('gli invitati aggiungono se guests_can_add, altrimenti no; l’ospite cambia l’impostazione', async () => {
  const anna = await w.account('padrona');
  const bruno = await w.account('propone');
  const { code } = await open(anna);
  const a = await w.socket(code, anna.token);
  const b = await w.socket(code, bruno.token);
  await b.state((s) => s.people.length === 2);

  // Di base gli invitati possono proporre brani.
  b.send({ t: 'queue.add', tracks: [track(1)] });
  const one = await a.state((s) => s.queue.length === 1);
  assert.equal(one.queue[0].added_by, bruno.id);

  // L'ospite lo spegne: all'invitato torna un errore e la coda non cambia.
  a.send({ t: 'settings', guests_can_add: false });
  assert.equal((await b.state((s) => s.settings.guests_can_add === false)).settings.guests_can_control, false);
  b.send({ t: 'queue.add', tracks: [track(2)] });
  assert.deepEqual(await b.next((m) => m.t === 'error'), { t: 'error', code: 'forbidden' });
  // L'ospite può sempre.
  a.send({ t: 'queue.add', tracks: [track(3)], next: true });
  assert.deepEqual(titles(await b.state((s) => s.queue.length === 2)), ['Brano 3', 'Brano 1'], 'next senza brano in corso: in cima');

  // Un invitato non cambia le impostazioni.
  b.send({ t: 'settings', guests_can_add: true });
  assert.equal((await b.next((m) => m.t === 'error')).code, 'forbidden');
  a.send({ t: 'settings', guests_can_add: 'forse' });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'invalid_settings');

  // Brani sbagliati o troppi.
  a.send({ t: 'queue.add', tracks: [{ key: 'senza-titolo' }] });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'invalid_track');
  a.send({ t: 'queue.add', tracks: [] });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'invalid_tracks');
  a.send({ t: 'queue.add', tracks: Array.from({ length: 51 }, (_, i) => track(i)) });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'invalid_tracks');
  a.close();
  b.close();
});

test('play, pausa e seek dell’ospite arrivano a tutti, e i conti del tempo tornano', async () => {
  const anna = await w.account('dirige');
  const bruno = await w.account('segue.tempo');
  const { code } = await open(anna);
  const a = await w.socket(code, anna.token);
  const b = await w.socket(code, bruno.token);
  await a.state((s) => s.people.length === 2);
  a.send({ t: 'queue.add', tracks: [track(1), track(2), track(3)] });
  const queue = (await b.state((s) => s.queue.length === 3)).queue;

  // Play: parte il primo brano da zero, all'istante `at` del server.
  const before = Date.now();
  a.send({ t: 'play' });
  const played = (await b.state((s) => s.current?.playing === true)).current;
  assert.equal(played.item_id, queue[0].id);
  assert.equal(played.position_ms, 0);
  assert.ok(played.at >= before - 50 && played.at <= Date.now() + 50, 'at è l’ora del server al momento del play');
  assert.deepEqual((await a.state((s) => s.current?.playing === true)).current, played, 'lo stesso tempo a tutti');

  // Pausa dopo un po': la posizione è quella di prima più il tempo passato, esatto.
  await sleep(300);
  a.send({ t: 'pause' });
  const paused = (await b.state((s) => s.current?.playing === false)).current;
  assert.equal(paused.item_id, queue[0].id);
  assert.equal(paused.position_ms, played.position_ms + (paused.at - played.at));
  assert.ok(paused.position_ms >= 280 && paused.position_ms < 3000, `posizione ${paused.position_ms}`);

  // In pausa il tempo non scorre: un seek lo sposta e resta fermo.
  a.send({ t: 'seek', position_ms: 60_000 });
  const sought = (await b.state((s) => s.current?.position_ms === 60_000)).current;
  assert.equal(sought.playing, false);
  assert.ok(sought.at >= paused.at);

  // Play riparte da lì; un seek mentre suona sposta la posizione e l'istante insieme.
  a.send({ t: 'play' });
  const resumed = (await b.state((s) => s.current?.playing === true)).current;
  assert.equal(resumed.position_ms, 60_000);
  a.send({ t: 'seek', position_ms: 90_000 });
  const moved = (await b.state((s) => s.current?.position_ms === 90_000)).current;
  assert.equal(moved.playing, true);
  assert.ok(moved.at >= resumed.at);
  // Dove deve essere adesso un client: posizione più il tempo passato da `at`.
  const now = Date.now();
  const expected = moved.position_ms + (now - moved.at);
  assert.ok(expected >= 90_000 && expected < 93_000);

  // Play con una posizione; seek oltre la fine si ferma alla durata; posizioni senza senso sono un errore.
  a.send({ t: 'play', position_ms: 5000 });
  assert.equal((await b.state((s) => s.current?.position_ms === 5000)).current.playing, true);
  a.send({ t: 'pause' });
  await b.state((s) => s.current?.playing === false);
  a.send({ t: 'seek', position_ms: 999_999_999 });
  assert.equal((await b.state((s) => s.current?.position_ms === 180_000)).current.position_ms, 180_000);
  a.send({ t: 'seek', position_ms: -1 });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'invalid_position');
  a.send({ t: 'seek' });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'invalid_position');

  // Skip: al prossimo, a quello prima, a un brano preciso; ripartono da zero suonando.
  a.send({ t: 'skip', to: 'next' });
  const next = (await b.state((s) => s.current?.item_id === queue[1].id)).current;
  assert.deepEqual([next.position_ms, next.playing], [0, true]);
  a.send({ t: 'skip', to: queue[2].id });
  await b.state((s) => s.current?.item_id === queue[2].id);
  a.send({ t: 'skip', to: 'next' });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'end_of_queue');
  a.send({ t: 'skip', to: 'prev' });
  await b.state((s) => s.current?.item_id === queue[1].id);
  a.send({ t: 'skip', to: 'non-esiste' });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'not_found');

  // Da fuori: il brano in corso.
  const seen = (await info(bruno, code)).body;
  assert.equal(seen.track.title, 'Brano 2');
  assert.equal(seen.playing, true);
  a.close();
  b.close();
});

test('un invitato non comanda, finché l’ospite non glielo lascia fare', async () => {
  const anna = await w.account('comanda');
  const bruno = await w.account('vorrebbe');
  const { code } = await open(anna);
  const a = await w.socket(code, anna.token);
  const b = await w.socket(code, bruno.token);
  await a.state((s) => s.people.length === 2);
  a.send({ t: 'queue.add', tracks: [track(1), track(2)] });
  const queue = (await b.state((s) => s.queue.length === 2)).queue;
  b.send({ t: 'queue.add', tracks: [track(3)] });
  const own = (await b.state((s) => s.queue.length === 3)).queue[2];
  a.send({ t: 'play' });
  const rev = (await b.state((s) => s.current?.playing === true)).rev;

  for (const message of [
    { t: 'pause' }, { t: 'play' }, { t: 'seek', position_ms: 1000 }, { t: 'skip', to: 'next' },
    { t: 'queue.move', id: queue[1].id }, { t: 'queue.remove', id: queue[1].id }, { t: 'queue.remove', id: queue[0].id },
    { t: 'kick', user_id: anna.id }, { t: 'host', user_id: bruno.id }, { t: 'end' },
  ]) {
    b.send(message);
    assert.deepEqual(await b.next((m) => m.t === 'error'), { t: 'error', code: 'forbidden' }, JSON.stringify(message));
  }
  // Niente è cambiato per nessuno: la revisione è la stessa.
  b.send({ t: 'ping', c: 1 });
  await b.next((m) => m.t === 'pong');
  assert.equal(b.all.filter((m) => m.t === 'state').at(-1).rev, rev);

  // Un brano proposto da lui lo può togliere (se non sta suonando).
  b.send({ t: 'queue.remove', id: own.id });
  assert.equal((await a.state((s) => s.queue.length === 2)).queue.some((i) => i.id === own.id), false);

  // L'ospite accende guests_can_control: ora pausa, seek, skip e spostamenti passano.
  a.send({ t: 'settings', guests_can_control: true });
  await b.state((s) => s.settings.guests_can_control === true);
  b.send({ t: 'pause' });
  assert.equal((await a.state((s) => s.current?.playing === false)).current.playing, false);
  b.send({ t: 'queue.move', id: queue[1].id });
  assert.equal((await a.state((s) => s.queue[0].id === queue[1].id)).queue[0].id, queue[1].id);
  // Ma l'ospite resta lui: togliere persone, cambiare ospite, impostazioni e chiudere no.
  for (const message of [{ t: 'kick', user_id: anna.id }, { t: 'host', user_id: bruno.id }, { t: 'settings', guests_can_add: false }, { t: 'end' }]) {
    b.send(message);
    assert.equal((await b.next((m) => m.t === 'error')).code, 'forbidden');
  }
  a.close();
  b.close();
});

test('ping e pong con l’ora del server; messaggi rotti ricevono un errore e il socket resta aperto', async () => {
  const anna = await w.account('orologio');
  const { code } = await open(anna);
  const a = await w.socket(code, anna.token);
  await a.state();

  const sent = Date.now();
  a.send({ t: 'ping', c: 42 });
  const pong = await a.next((m) => m.t === 'pong');
  const received = Date.now();
  assert.deepEqual(Object.keys(pong).sort(), ['c', 's', 't']);
  assert.equal(pong.c, 42, 'torna quello che il client ha mandato');
  assert.ok(pong.s >= sent - 50 && pong.s <= received + 50, 's è l’ora del server');
  a.send({ t: 'ping', c: 'andata-7' });
  assert.equal((await a.next((m) => m.t === 'pong')).c, 'andata-7');
  a.send({ t: 'ping' });
  assert.equal((await a.next((m) => m.t === 'pong')).c, null);

  // Il ping non cambia lo stato: nessuna revisione nuova.
  const states = a.all.filter((m) => m.t === 'state').length;
  a.send({ t: 'ping', c: 1 });
  await a.next((m) => m.t === 'pong');
  assert.equal(a.all.filter((m) => m.t === 'state').length, states);

  a.send({ t: 'ballo' });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'unknown_type');
  a.send({ senza: 'tipo' });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'bad_message');
  a.send({ t: 'play' });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'empty_queue');
  a.send({ t: 'pause' });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'nothing_playing');
  a.send({ t: 'ping', c: 2 });
  assert.equal((await a.next((m) => m.t === 'pong')).c, 2, 'il socket è ancora aperto');
  a.close();
});

test('reazioni: arrivano a tutti con chi le ha mandate', async () => {
  const anna = await w.account('reagisce');
  const bruno = await w.account('guarda.reazioni');
  const { code } = await open(anna);
  const a = await w.socket(code, anna.token);
  const b = await w.socket(code, bruno.token);
  await a.state((s) => s.people.length === 2);
  b.send({ t: 'react', emoji: '🔥' });
  assert.deepEqual(await a.next((m) => m.t === 'reaction'), { t: 'reaction', user_id: bruno.id, emoji: '🔥' });
  assert.deepEqual(await b.next((m) => m.t === 'reaction'), { t: 'reaction', user_id: bruno.id, emoji: '🔥' });
  b.send({ t: 'react', emoji: '' });
  assert.equal((await b.next((m) => m.t === 'error')).code, 'invalid_emoji');
  a.close();
  b.close();
});

test('coda: spostare, togliere il brano in corso, inserire subito dopo quello che suona', async () => {
  const anna = await w.account('coda');
  const { code } = await open(anna);
  const a = await w.socket(code, anna.token);
  await a.state();
  a.send({ t: 'queue.add', tracks: [track(1), track(2), track(3)] });
  const queue = (await a.state((s) => s.queue.length === 3)).queue;
  a.send({ t: 'play' });
  await a.state((s) => s.current?.playing === true);

  a.send({ t: 'queue.add', tracks: [track(4)], next: true });
  assert.deepEqual(titles(await a.state((s) => s.queue.length === 4)), ['Brano 1', 'Brano 4', 'Brano 2', 'Brano 3'], 'next: subito dopo quello in corso');
  a.send({ t: 'queue.move', id: queue[2].id, after: queue[0].id });
  assert.deepEqual(titles(await a.state((s) => s.queue[1].id === queue[2].id)), ['Brano 1', 'Brano 3', 'Brano 4', 'Brano 2']);
  a.send({ t: 'queue.move', id: queue[1].id });
  assert.deepEqual(titles(await a.state((s) => s.queue[0].id === queue[1].id)), ['Brano 2', 'Brano 1', 'Brano 3', 'Brano 4'], 'senza after: in cima');

  // Togliere il brano che suona passa a quello dopo, da zero, sempre suonando.
  a.send({ t: 'queue.remove', id: queue[0].id });
  const after = await a.state((s) => s.queue.length === 3);
  assert.equal(after.current.item_id, queue[2].id);
  assert.deepEqual([after.current.position_ms, after.current.playing], [0, true]);

  a.send({ t: 'queue.remove', id: 'non-esiste' });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'not_found');
  a.send({ t: 'queue.move', id: queue[1].id, after: queue[1].id });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'not_found');
  a.close();
});

test('la coda ha un tetto: 200 brani', async () => {
  const anna = await w.account('tetto');
  const { code } = await open(anna);
  const a = await w.socket(code, anna.token);
  await a.state();
  for (let i = 0; i < 4; i++) a.send({ t: 'queue.add', tracks: Array.from({ length: 50 }, (_, n) => track(i * 50 + n)) });
  await a.state((s) => s.queue.length === 200);
  a.send({ t: 'queue.add', tracks: [track(999)] });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'queue_full');
  a.close();
});

test('finito un brano si passa al successivo da soli, e finita la coda ci si ferma', async () => {
  const anna = await w.account('automatica');
  const bruno = await w.account('ascolta.coda');
  const { code } = await open(anna);
  const a = await w.socket(code, anna.token);
  const b = await w.socket(code, bruno.token);
  await a.state((s) => s.people.length === 2);
  a.send({ t: 'queue.add', tracks: [track(1, { duration_ms: 400 }), track(2, { duration_ms: 300 }), track(3, { duration_ms: 180_000 })] });
  const queue = (await b.state((s) => s.queue.length === 3)).queue;
  a.send({ t: 'play' });
  const first = (await b.state((s) => s.current?.item_id === queue[0].id && s.current.playing)).current;

  // Nessuno manda niente: la sveglia della stanza passa al secondo brano nell'istante in cui il primo finisce.
  const second = (await b.state((s) => s.current?.item_id === queue[1].id, 5000)).current;
  assert.equal(second.position_ms, 0);
  assert.equal(second.playing, true);
  assert.equal(second.at, first.at + 400, 'il secondo parte esattamente quando finisce il primo');
  const third = (await b.state((s) => s.current?.item_id === queue[2].id, 5000)).current;
  assert.equal(third.at, second.at + 300, 'senza buchi nel tempo, anche se la sveglia arriva un attimo dopo');

  // Ultimo brano: portato a 250 ms dalla fine, finisce e la coda si ferma in fondo.
  a.send({ t: 'seek', position_ms: 179_750 });
  const end = (await b.state((s) => s.current?.playing === false, 5000)).current;
  assert.equal(end.item_id, queue[2].id);
  assert.equal(end.position_ms, 180_000);
  // Play a coda finita fa ripartire l'ultimo brano da capo.
  a.send({ t: 'play' });
  const replay = (await b.state((s) => s.current?.playing === true)).current;
  assert.deepEqual([replay.item_id, replay.position_ms], [queue[2].id, 0]);
  a.close();
  b.close();
});

test('un brano finito mentre nessuno guardava ha già lasciato il posto al prossimo messaggio', async () => {
  const anna = await w.account('in.pari');
  const { code } = await open(anna);
  const a = await w.socket(code, anna.token);
  await a.state();
  a.send({ t: 'queue.add', tracks: [track(1, { duration_ms: 60_000 }), track(2)] });
  const queue = (await a.state((s) => s.queue.length === 2)).queue;
  a.send({ t: 'play', position_ms: 59_900 });
  await a.state((s) => s.current?.playing === true);
  await sleep(250);
  // Qualunque cosa arrivi dopo trova il tempo già messo in pari: qui chi guarda da fuori.
  const seen = (await info(anna, code)).body;
  assert.equal(seen.track.title, 'Brano 2');
  const now = a.all.filter((m) => m.t === 'state').at(-1);
  assert.equal(now.current.item_id, queue[1].id);
  a.close();
});

test('togliere una persona: esce subito, lo sanno tutti, e non rientra', async () => {
  const anna = await w.account('butta.fuori');
  const bruno = await w.account('buttato.fuori');
  const carla = await w.account('resta');
  const { code } = await open(anna);
  const a = await w.socket(code, anna.token);
  const b = await w.socket(code, bruno.token);
  const c = await w.socket(code, carla.token);
  await a.state((s) => s.people.length === 3);

  a.send({ t: 'kick', user_id: bruno.id });
  assert.deepEqual(await b.next((m) => m.t === 'error'), { t: 'error', code: 'kicked' });
  assert.deepEqual(ids(await a.state((s) => s.people.length === 2)), [anna.id, carla.id]);
  assert.deepEqual(ids(await c.state((s) => s.people.length === 2)), [anna.id, carla.id]);
  assert.deepEqual((await info(anna, code)).body.people.map((p) => p.handle), ['butta.fuori', 'resta']);

  // Con un biglietto nuovo non rientra.
  const again = await ticket(bruno, code);
  assert.equal(again.status, 200);
  const refused = await connect(`/v1/jams/${code}/ws?ticket=${again.body.ticket}`);
  assert.equal(refused.status, 403);
  assert.equal((await refused.json()).error, 'kicked');

  a.send({ t: 'kick', user_id: anna.id });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'not_found', 'non si toglie da sola');
  a.send({ t: 'kick', user_id: bruno.id });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'not_found', 'non c’è più');
  a.close();
  c.close();
});

test('se l’ospite esce la stanza passa a chi è lì da più tempo', async () => {
  const anna = await w.account('se.ne.va');
  const bruno = await w.account('secondo');
  const carla = await w.account('terza');
  const { code } = await open(anna);
  const a = await w.socket(code, anna.token);
  const b = await w.socket(code, bruno.token);
  await a.state((s) => s.people.length === 2);
  await sleep(5);
  const c = await w.socket(code, carla.token);
  await c.state((s) => s.people.length === 3);
  a.send({ t: 'queue.add', tracks: [track(1)] });
  await c.state((s) => s.queue.length === 1);

  // Il socket dell'ospite si chiude: tocca a bruno, entrato prima di carla.
  a.close();
  const forB = await b.state((s) => s.host_id === bruno.id);
  assert.deepEqual(ids(forB), [bruno.id, carla.id]);
  assert.equal((await c.state((s) => s.people.length === 2)).host_id, bruno.id);
  assert.equal(forB.rev, c.all.filter((m) => m.t === 'state').at(-1).rev, 'lo stesso stato a chi resta');
  assert.equal((await info(carla, code)).body.host.handle, 'secondo');
  assert.equal((await w.db.prepare('SELECT host_id FROM jams WHERE code = ?1').bind(code).first()).host_id, bruno.id);

  // Ora comanda lui, e chi era ospite non ospita più niente: può aprire un'altra stanza.
  b.send({ t: 'play' });
  assert.equal((await c.state((s) => s.current?.playing === true)).current.playing, true);
  c.send({ t: 'pause' });
  assert.equal((await c.next((m) => m.t === 'error')).code, 'forbidden');
  assert.equal((await w.call('POST', '/v1/jams', {}, anna.token)).status, 201);

  // L'ospite può anche passare la stanza a chi vuole.
  b.send({ t: 'host', user_id: carla.id });
  assert.equal((await b.state((s) => s.host_id === carla.id)).host_id, carla.id);
  b.send({ t: 'pause' });
  assert.equal((await b.next((m) => m.t === 'error')).code, 'forbidden');
  c.send({ t: 'host', user_id: crypto.randomUUID() });
  assert.equal((await c.next((m) => m.t === 'error')).code, 'not_found', 'solo a chi è nella stanza');
  b.close();
  c.close();
});

test('la stessa persona con due dispositivi conta una volta, ed esce quando chiude l’ultimo', async () => {
  const anna = await w.account('due.schermi');
  const bruno = await w.account('testimone');
  const { code } = await open(anna);
  const b = await w.socket(code, bruno.token);
  const a1 = await w.socket(code, anna.token);
  const a2 = await w.socket(code, anna.token);
  const both = await a2.state((s) => s.people.length === 2);
  assert.deepEqual(ids(both).sort(), [anna.id, bruno.id].sort());
  a1.close();
  await sleep(150);
  assert.equal((await info(bruno, code)).body.people.length, 2, 'ha ancora un dispositivo dentro');
  a2.close();
  assert.deepEqual(ids(await b.state((s) => s.people.length === 1)), [bruno.id]);
  b.close();
});

test('fine: l’ospite chiude, tutti ricevono `ended`, la stanza non esiste più', async () => {
  const anna = await w.account('chiude');
  const bruno = await w.account('fino.alla.fine');
  const { code } = await open(anna);
  const a = await w.socket(code, anna.token);
  const b = await w.socket(code, bruno.token);
  await a.state((s) => s.people.length === 2);
  a.send({ t: 'queue.add', tracks: [track(1)] });
  await b.state((s) => s.queue.length === 1);

  a.send({ t: 'end' });
  assert.deepEqual(await a.next((m) => m.t === 'ended'), { t: 'ended' });
  assert.deepEqual(await b.next((m) => m.t === 'ended'), { t: 'ended' });
  assert.equal((await info(anna, code)).status, 404);
  assert.equal((await ticket(bruno, code)).status, 404);
  assert.equal(await w.db.prepare('SELECT 1 AS x FROM jams WHERE code = ?1').bind(code).first(), null);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM jam_members WHERE code = ?1').bind(code).first()).n, 0);
  // Chiusa quella, se ne può aprire un'altra.
  assert.equal((await w.call('POST', '/v1/jams', {}, anna.token)).status, 201);
});

test('una stanza rimasta vuota si chiude da sola; chi rientra in tempo la trova com’era, in pausa', async () => {
  const anna = await w.account('torna');
  const { code } = await open(anna);
  const a = await w.socket(code, anna.token);
  await a.state();
  a.send({ t: 'queue.add', tracks: [track(1)] });
  await a.state((s) => s.queue.length === 1);
  a.send({ t: 'play' });
  await a.state((s) => s.current?.playing === true);
  await sleep(150);
  a.close();
  await sleep(250);

  // Rientra prima che scada il tempo: la coda c'è, il brano è fermo dov'era, lei è ancora l'ospite.
  const back = await w.socket(code, anna.token);
  const state = await back.state();
  assert.deepEqual(titles(state), ['Brano 1']);
  assert.equal(state.current.playing, false, 'senza nessuno il tempo si era fermato');
  assert.ok(state.current.position_ms >= 140 && state.current.position_ms < 380, `fermo a ${state.current.position_ms} ms: dove era quando è uscita`);
  assert.equal(state.host_id, anna.id);
  back.close();

  // Vuota oltre il tempo (qui 700 ms al posto dei 5 minuti): non esiste più.
  await sleep(1300);
  assert.equal((await info(anna, code)).status, 404);
  assert.equal(await w.db.prepare('SELECT 1 AS x FROM jams WHERE code = ?1').bind(code).first(), null);

  // Anche una stanza in cui non è mai entrato nessuno.
  const empty = await open(anna);
  await sleep(1300);
  assert.equal((await info(anna, empty.code)).status, 404);
});

test('al massimo 32 persone', async () => {
  const anna = await w.account('affollata');
  const { code } = await open(anna);
  const sockets = [await w.socket(code, anna.token)];
  for (let i = 0; i < 31; i++) sockets.push(await w.socket(code, (await w.account(`folla${i}`)).token));
  assert.equal((await info(anna, code)).body.people.length, 32);

  const late = await w.account('trentatre');
  const t = await ticket(late, code);
  const refused = await connect(`/v1/jams/${code}/ws?ticket=${t.body.ticket}`);
  assert.equal(refused.status, 409);
  assert.equal((await refused.json()).error, 'room_full');
  // Chi è già dentro può aprire un altro dispositivo.
  sockets.push(await w.socket(code, anna.token));
  for (const s of sockets) s.close();
});

test('inviti: solo agli amici, e solo da chi è nella stanza; arrivano come notifica', async () => {
  const anna = await w.account('invita', { display_name: 'Invita' });
  const amico = await w.account('amico.invitato');
  const estraneo = await w.account('non.amico');
  const fuori = await w.account('fuori.stanza');
  await w.befriend(anna, amico);
  await w.befriend(fuori, amico);
  const { code } = await open(anna);
  const invite = (who, user_ids) => w.call('POST', `/v1/jams/${code}/invite`, { user_ids }, who.token);
  const invitesOf = async (who) => (await w.call('GET', '/v1/notifications', null, who.token)).body.items.filter((n) => n.kind === 'jam_invite');

  const res = await invite(anna, [amico.id, estraneo.id, crypto.randomUUID()]);
  assert.equal(res.status, 200, res.text);
  assert.deepEqual(res.body, { invited: [amico.id] }, 'chi non è amico si salta');
  const [notification] = await invitesOf(amico);
  assert.deepEqual(notification.data, { code });
  assert.equal(notification.from.handle, 'invita');
  assert.equal(notification.read, false);
  assert.deepEqual(await invitesOf(estraneo), []);

  // Lo stesso invito non si ripete finché non è stato letto.
  assert.deepEqual((await invite(anna, [amico.id])).body, { invited: [] });
  assert.equal((await invitesOf(amico)).length, 1);
  await w.call('POST', '/v1/notifications/read', {}, amico.token);
  assert.deepEqual((await invite(anna, [amico.id])).body, { invited: [amico.id] });

  // Chi non è nella stanza non invita, nemmeno i propri amici.
  const outside = await invite(fuori, [amico.id]);
  assert.equal(outside.status, 403);
  assert.equal(outside.body.error, 'not_in_room');
  // Entrato, sì.
  const s = await w.socket(code, fuori.token);
  await s.state();
  await w.call('POST', '/v1/notifications/read', {}, amico.token);
  assert.deepEqual((await invite(fuori, [amico.id])).body, { invited: [amico.id] });
  s.close();

  assert.equal((await invite(anna, [])).body.error, 'invalid_user_ids');
  assert.equal((await invite(anna, ['non-un-id'])).body.error, 'invalid_user_ids');
  assert.equal((await invite(anna, Array.from({ length: 33 }, () => crypto.randomUUID()))).body.error, 'invalid_user_ids');

  // Chiusa la stanza, gli inviti spariscono.
  const a = await w.socket(code, anna.token);
  await a.state();
  a.send({ t: 'end' });
  await a.next((m) => m.t === 'ended');
  assert.deepEqual(await invitesOf(amico), []);
});

test('chi è bloccato dall’ospite non trova la stanza', async () => {
  const anna = await w.account('ospite.blocca');
  const bruno = await w.account('ospite.bloccato');
  const { code } = await open(anna);
  await w.call('POST', '/v1/blocks', { user_id: bruno.id }, anna.token);
  assert.equal((await info(bruno, code)).status, 404);
  assert.equal((await ticket(bruno, code)).status, 404);
});
