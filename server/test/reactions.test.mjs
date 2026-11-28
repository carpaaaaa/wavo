// Reazioni al brano che qualcuno sta ascoltando: chi può reagire, una per persona e per brano (si cambia, si toglie),
// la notifica che si somma, i numeri nel pulse, la scadenza a 24 ore, blocchi e limiti.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, track, at } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const key = (n) => track(n).key;
const listen = (who, n, headers = {}) => w.call('PUT', '/v1/me/presence', { track: track(n), playing: true }, who.token, headers);
const react = (who, target, n, emoji, headers = {}) => w.call('PUT', `/v1/users/${target.handle}/reactions/${encodeURIComponent(key(n))}`, { emoji }, who.token, headers);
const unreact = (who, target, n, headers = {}) => w.call('DELETE', `/v1/users/${target.handle}/reactions/${encodeURIComponent(key(n))}`, null, who.token, headers);
const activity = async (who, headers = {}) => (await w.call('GET', '/v1/friends/activity', null, who.token, headers)).body.items;
const pulse = async (who, headers = {}) => (await w.call('GET', '/v1/me/pulse', null, who.token, headers)).body;
const reactionNotifications = async (who) => (await w.call('GET', '/v1/notifications', null, who.token)).body.items.filter((n) => n.kind === 'song_reaction');
const read = (who) => w.call('POST', '/v1/notifications/read', {}, who.token);
const rows = async () => (await w.db.prepare('SELECT count(*) AS n FROM song_reactions').first()).n;

async function pair(a, b) {
  const x = await w.account(a, { display_name: a });
  const y = await w.account(b, { display_name: b });
  await w.befriend(x, y);
  return [x, y];
}

test('un amico reagisce al brano in corso: la riga, la notifica e il pulse di chi ascolta', async () => {
  const [anna, bruno] = await pair('anna.reagisce', 'bruno.ascolta');
  await listen(bruno, 1);

  const before = (await activity(anna))[0];
  assert.equal(before.my_reaction, null);
  assert.equal(before.can_react, true);
  assert.deepEqual((await pulse(bruno)).reactions, { track_key: key(1), counts: {}, total: 0 });

  const res = await react(anna, bruno, 1, 'fire');
  assert.equal(res.status, 200, res.text);
  assert.deepEqual(res.body, { emoji: 'fire' });
  assert.equal((await activity(anna))[0].my_reaction, 'fire');

  const notes = await reactionNotifications(bruno);
  assert.equal(notes.length, 1);
  assert.deepEqual(Object.keys(notes[0]).sort(), ['created_at', 'data', 'from', 'id', 'kind', 'read']);
  assert.equal(notes[0].from.handle, 'anna.reagisce');
  assert.deepEqual(notes[0].data, { track_key: key(1), title: 'Brano 1', artist: 'Artista di prova', count: 1, emojis: { fire: 1 } });
  assert.equal(notes[0].read, false);
  assert.deepEqual((await pulse(bruno)).reactions, { track_key: key(1), counts: { fire: 1 }, total: 1 });
  // Chi reagisce non riceve niente, e il pulse di chi non ascolta non ha reazioni.
  assert.deepEqual(await reactionNotifications(anna), []);
  assert.equal((await pulse(anna)).reactions, null);
});

test('cambiare segno e togliere: una riga sola, la notifica ricontata e non riportata fra le nuove', async () => {
  const [anna, bruno] = await pair('anna.cambia', 'bruno.cambiato');
  await listen(bruno, 2);
  await react(anna, bruno, 2, 'fire');
  await read(bruno);
  const id = (await reactionNotifications(bruno))[0].id;

  // Stesso segno: niente da scrivere. Altro segno: la stessa riga cambia, la notifica resta letta.
  const rowsBefore = await rows();
  assert.deepEqual((await react(anna, bruno, 2, 'fire')).body, { emoji: 'fire' });
  assert.equal((await react(anna, bruno, 2, 'love')).status, 200);
  assert.equal(await rows(), rowsBefore);
  const [note] = await reactionNotifications(bruno);
  assert.equal(note.id, id);
  assert.equal(note.read, true);
  assert.deepEqual(note.data.emojis, { love: 1 });
  assert.equal((await activity(anna))[0].my_reaction, 'love');

  assert.equal((await unreact(anna, bruno, 2)).status, 204);
  assert.equal((await unreact(anna, bruno, 2)).status, 204, 'toglierla due volte non è un errore');
  assert.equal(await rows(), rowsBefore - 1);
  assert.deepEqual(await reactionNotifications(bruno), [], 'senza reazioni la notifica non c’è più');
  assert.equal((await activity(anna))[0].my_reaction, null);
  assert.deepEqual((await pulse(bruno)).reactions.counts, {});
});

test('più persone sullo stesso brano: una notifica sola, col conto, l’ultimo che ha reagito e i segni', async () => {
  const [anna, bruno] = await pair('anna.coro', 'bruno.palco');
  const carla = await w.account('carla.coro');
  const dino = await w.account('dino.coro');
  await w.befriend(carla, bruno);
  await w.befriend(dino, bruno);
  await listen(bruno, 3);
  await react(anna, bruno, 3, 'fire');
  await read(bruno);
  await react(carla, bruno, 3, 'fire');
  await react(dino, bruno, 3, 'love');

  const notes = await reactionNotifications(bruno);
  assert.equal(notes.length, 1, 'tre reazioni, una notifica');
  assert.equal(notes[0].from.handle, 'dino.coro');
  assert.equal(notes[0].data.count, 3);
  assert.deepEqual(notes[0].data.emojis, { fire: 2, love: 1 });
  assert.equal(notes[0].read, false, 'chi reagisce di nuovo la riporta fra quelle da leggere');
  assert.deepEqual((await pulse(bruno)).reactions, { track_key: key(3), counts: { fire: 2, love: 1 }, total: 3 });

  // Se l'ultimo toglie la sua, l'ultimo diventa quello di prima.
  await unreact(dino, bruno, 3);
  const [after] = await reactionNotifications(bruno);
  assert.equal(after.data.count, 2);
  assert.deepEqual(after.data.emojis, { fire: 2 });
  assert.equal(after.from.handle, 'carla.coro');
  // Un altro brano ha la sua notifica.
  await listen(bruno, 4);
  await react(anna, bruno, 4, 'bolt');
  assert.equal((await reactionNotifications(bruno)).length, 2);
  assert.deepEqual((await pulse(bruno)).reactions, { track_key: key(4), counts: { bolt: 1 }, total: 1 }, 'il pulse guarda solo il brano di adesso');
});

test('chi non può reagire riceve sempre lo stesso 404: sconosciuto, non amico, brano sbagliato, niente condivisione', async () => {
  const [anna, bruno] = await pair('anna.prova', 'bruno.prova');
  const estraneo = await w.account('estraneo.prova');
  await listen(bruno, 5);
  const notFound = async (res) => {
    assert.equal(res.status, 404, res.text);
    assert.equal(res.body.error, 'not_found');
    return res.body.message;
  };
  const messages = new Set();
  messages.add(await notFound(await react(estraneo, bruno, 5, 'fire')));
  messages.add(await notFound(await react(anna, bruno, 6, 'fire')));
  messages.add(await notFound(await w.call('PUT', '/v1/users/nessuno.qui/reactions/x', { emoji: 'fire' }, anna.token)));
  messages.add(await notFound(await react(bruno, bruno, 5, 'fire')));
  assert.equal(messages.size, 1, 'nessuna differenza fra «non permesso» e «non è quel brano»');

  // Condivisione spenta o sessione privata: niente brano, niente reazione.
  await w.call('PATCH', '/v1/me', { privacy: { private_until: Date.now() + 600_000 } }, bruno.token);
  await notFound(await react(anna, bruno, 5, 'fire'));
  await w.call('PATCH', '/v1/me', { privacy: { private_until: null } }, bruno.token);
  await listen(bruno, 5);
  assert.equal((await react(anna, bruno, 5, 'fire')).status, 200);
  await w.call('PATCH', '/v1/me', { privacy: { share_listening: 'off' } }, bruno.token);
  await notFound(await react(anna, bruno, 5, 'love'));
  await w.call('PATCH', '/v1/me', { privacy: { share_listening: 'friends' } }, bruno.token);

  // Il brano cambia: quello vecchio non vale più.
  await listen(bruno, 7);
  await notFound(await react(anna, bruno, 5, 'love'));
  assert.equal((await react(anna, bruno, 7, 'love')).status, 200);

  // Segni e corpo: solo quelli dell'elenco.
  assert.equal((await react(anna, bruno, 7, '🔥')).body.error, 'invalid_emoji');
  assert.equal((await react(anna, bruno, 7, 'face')).body.error, 'invalid_emoji');
  assert.equal((await w.call('PUT', `/v1/users/bruno.prova/reactions/${encodeURIComponent(key(7))}`, {}, anna.token)).body.error, 'invalid_emoji');
  assert.equal((await w.call('PUT', `/v1/users/bruno.prova/reactions/${'k'.repeat(201)}`, { emoji: 'fire' }, anna.token)).body.error, 'invalid_track_key');
  assert.equal((await w.call('PUT', `/v1/users/bruno.prova/reactions/${encodeURIComponent(key(7))}`, { emoji: 'fire' }, null)).status, 401);
  assert.equal((await w.call('POST', `/v1/users/bruno.prova/reactions/${encodeURIComponent(key(7))}`, { emoji: 'fire' }, anna.token)).status, 405);
});

test('chi permette le reazioni: amici (di base), anche chi mi segue, o nessuno', async () => {
  const [anna, bruno] = await pair('anna.regole', 'bruno.regole');
  const fan = await w.account('fan.regole');
  await listen(bruno, 8);
  await w.call('PUT', '/v1/users/bruno.regole/follow', null, fan.token);

  assert.equal((await react(fan, bruno, 8, 'fire')).status, 404, 'seguire non basta, di base');
  assert.equal((await w.call('PATCH', '/v1/me', { privacy: { song_reactions: 'followers' } }, bruno.token)).body.user.privacy.song_reactions, 'followers');
  assert.equal((await react(fan, bruno, 8, 'fire')).status, 200, 'chi segue può, se la persona lo apre');
  assert.equal((await react(anna, bruno, 8, 'love')).status, 200);
  assert.equal((await reactionNotifications(bruno))[0].data.count, 2);

  await w.call('PATCH', '/v1/me', { privacy: { song_reactions: 'off' } }, bruno.token);
  assert.equal((await react(anna, bruno, 8, 'bolt')).status, 404, 'spente per tutti');
  assert.equal((await activity(anna))[0].can_react, false);
  await w.call('PATCH', '/v1/me', { privacy: { song_reactions: 'friends' } }, bruno.token);
  assert.equal((await react(fan, bruno, 8, 'bolt')).status, 404, 'tornate agli amici: chi segue non può più');
  assert.equal((await w.call('PATCH', '/v1/me', { privacy: { song_reactions: 'tutti' } }, bruno.token)).body.error, 'invalid_song_reactions');
});

test('24 ore di vita: dopo, non si vedono più e la pulizia le toglie; il tetto per brano', async () => {
  const [anna, bruno] = await pair('anna.tempo', 'bruno.tempo');
  const T = Date.UTC(2031, 2, 10, 12);
  await listen(bruno, 9, at(T));
  assert.equal((await react(anna, bruno, 9, 'fire', at(T))).status, 200);
  assert.equal((await activity(anna, at(T + 23 * 3_600_000)))[0].my_reaction, 'fire');
  assert.equal((await activity(anna, at(T + 25 * 3_600_000)))[0].my_reaction, null, 'oltre 24 ore non si vede');
  assert.deepEqual((await pulse(bruno, at(T + 25 * 3_600_000))).reactions.counts, {});
  assert.equal((await pulse(bruno, at(T + 23 * 3_600_000))).reactions.total, 1);
  // Reagire di nuovo dopo la scadenza è una reazione nuova, non un cambio.
  assert.equal((await react(anna, bruno, 9, 'love', at(T + 26 * 3_600_000))).status, 200);
  assert.equal((await activity(anna, at(T + 26 * 3_600_000)))[0].my_reaction, 'love');

  // La pulizia di ogni ora toglie le righe vecchie e lascia le nuove.
  const day = 86_400_000;
  const insert = (reactor, age) => w.db
    .prepare('INSERT INTO song_reactions (target_id, track_key, reactor_id, emoji, created_at) VALUES (?1, ?2, ?3, ?4, ?5)')
    .bind(bruno.id, 'old:key', reactor, 'fire', Date.now() - age).run();
  await insert('vecchia', 25 * 3_600_000);
  await insert('recente', 23 * 3_600_000);
  await insert('ieri', day + 1000);
  await w.cleanup(anna.token);
  const left = (await w.db.prepare("SELECT reactor_id FROM song_reactions WHERE track_key = 'old:key' ORDER BY reactor_id").all()).results.map((r) => r.reactor_id);
  assert.deepEqual(left, ['recente']);

  // Il tetto: oltre 250 persone sullo stesso brano, 409; chi ha già reagito può ancora cambiare.
  const [carla, dino] = await pair('carla.tetto', 'dino.tetto');
  await listen(dino, 10);
  await react(carla, dino, 10, 'fire');
  const stmt = w.db.prepare('INSERT INTO song_reactions (target_id, track_key, reactor_id, emoji, created_at) VALUES (?1, ?2, ?3, ?4, ?5)');
  await w.db.batch(Array.from({ length: 249 }, (_, i) => stmt.bind(dino.id, key(10), `riempi-${i}`, 'fire', Date.now())));
  const ella = await w.account('ella.tetto');
  await w.befriend(ella, dino);
  const full = await react(ella, dino, 10, 'love');
  assert.equal(full.status, 409);
  assert.equal(full.body.error, 'reactions_full');
  assert.equal((await react(carla, dino, 10, 'love')).status, 200, 'chi c’è già cambia senza spazio nuovo');
});

test('blocco: le reazioni fra i due vanno via; e il limitatore per account', async () => {
  const [anna, bruno] = await pair('anna.blocca.r', 'bruno.blocca.r');
  await listen(bruno, 11);
  await listen(anna, 12);
  await react(anna, bruno, 11, 'fire');
  await react(bruno, anna, 12, 'love');
  assert.equal(await rows() >= 2, true);
  const before = await rows();
  await w.call('POST', '/v1/blocks', { user_id: anna.id }, bruno.token);
  assert.equal(await rows(), before - 2);
  assert.deepEqual(await reactionNotifications(bruno), []);
  assert.deepEqual(await reactionNotifications(anna), []);
  assert.equal((await react(anna, bruno, 11, 'fire')).status, 404);

  const limited = await startWorker({ ratelimits: { RL_SOCIAL: { limit: 3 } } });
  try {
    const a = await limited.account('anna.limite.r');
    const b = await limited.account('bruno.limite.r');
    await limited.befriend(a, b);
    await limited.call('PUT', '/v1/me/presence', { track: track(13) }, b.token);
    const put = (emoji) => limited.call('PUT', `/v1/users/bruno.limite.r/reactions/${encodeURIComponent(key(13))}`, { emoji }, a.token);
    assert.equal((await put('fire')).status, 200);
    assert.equal((await put('love')).status, 200);
    assert.equal((await put('bolt')).status, 200);
    const slowed = await put('clap');
    assert.equal(slowed.status, 429);
    assert.equal(slowed.body.error, 'rate_limited');
  } finally {
    await limited.dispose();
  }
});

test('quanto costa: una reazione nuova scrive la riga e la notifica; ripetere o cambiare non crea altre righe', async () => {
  const [anna, bruno] = await pair('anna.costo.r', 'bruno.costo.r');
  await listen(bruno, 14);
  const count = async () => ({
    reactions: (await w.db.prepare('SELECT count(*) AS n FROM song_reactions').first()).n,
    notes: (await w.db.prepare("SELECT count(*) AS n FROM notifications WHERE kind = 'song_reaction'").first()).n,
  });
  const before = await count();
  for (const emoji of ['fire', 'fire', 'love', 'love', 'bolt']) await react(anna, bruno, 14, emoji);
  const after = await count();
  assert.equal(after.reactions - before.reactions, 1);
  assert.equal(after.notes - before.notes, 1);
});
