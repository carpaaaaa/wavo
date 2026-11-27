// Notifiche: richieste di amicizia, richieste accettate, inviti a una playlist (gli inviti a una stanza stanno in
// jam.test.mjs, i badge in badges.test.mjs). Elenco, `since`, letto fino a un istante.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const list = async (who, query = '') => (await w.call('GET', `/v1/notifications${query}`, null, who.token)).body;
const read = (who, body = {}) => w.call('POST', '/v1/notifications/read', body, who.token);

test('richiesta di amicizia e richiesta accettata: chi le riceve, cosa portano', async () => {
  const anna = await w.account('anna', { display_name: 'Anna' });
  const bruno = await w.account('bruno', { display_name: 'Bruno' });
  assert.deepEqual(await list(bruno), { items: [], next_cursor: null, unread: 0 });

  const request = (await w.call('POST', '/v1/friends/requests', { handle: 'bruno' }, anna.token)).body.request;
  const forBruno = await list(bruno);
  assert.equal(forBruno.unread, 1);
  assert.equal(forBruno.items.length, 1);
  const n = forBruno.items[0];
  assert.deepEqual(Object.keys(n).sort(), ['created_at', 'data', 'from', 'id', 'kind', 'read']);
  assert.equal(n.kind, 'friend_request');
  assert.deepEqual(n.from, { id: anna.id, handle: 'anna', display_name: 'Anna', avatar: null, accent: null });
  assert.deepEqual(n.data, { request_id: request.id });
  assert.equal(n.read, false);
  assert.ok(Date.now() - n.created_at < 5000);
  assert.equal((await w.call('GET', '/v1/me', null, bruno.token)).body.counts.unread_notifications, 1);
  assert.deepEqual((await list(anna)).items, [], 'chi chiede non riceve niente');

  // Accettata: a chi aveva chiesto arriva la notizia; la notifica della richiesta, ormai chiusa, sparisce.
  await w.call('POST', `/v1/friends/requests/${request.id}/accept`, null, bruno.token);
  const forAnna = await list(anna);
  assert.deepEqual(forAnna.items.map((x) => [x.kind, x.from.handle]), [['friend_accepted', 'bruno']]);
  assert.deepEqual(forAnna.items[0].data, {});
  assert.deepEqual((await list(bruno)).items, []);
});

test('invito a una playlist: arriva al collaboratore, sparisce se viene tolto o se la playlist si elimina', async () => {
  const anna = await w.account('invita');
  const bruno = await w.account('invitato');
  const carla = await w.account('invitata');
  await w.befriend(anna, bruno);
  await w.befriend(anna, carla);
  await read(anna);
  await read(bruno);
  const p = (await w.call('POST', '/v1/playlists', { name: 'A più mani', collaborative: true }, anna.token)).body.playlist;
  await w.call('PUT', `/v1/playlists/${p.id}/collaborators/${bruno.id}`, null, anna.token);
  await w.call('PUT', `/v1/playlists/${p.id}/collaborators/${bruno.id}`, null, anna.token);
  await w.call('PUT', `/v1/playlists/${p.id}/collaborators/${carla.id}`, null, anna.token);

  const invites = (await list(bruno)).items.filter((x) => x.kind === 'playlist_invite');
  assert.equal(invites.length, 1, 'aggiungerlo due volte non lo avvisa due volte');
  assert.deepEqual(invites[0].data, { playlist_id: p.id, name: 'A più mani' });
  assert.equal(invites[0].from.handle, 'invita');

  await w.call('DELETE', `/v1/playlists/${p.id}/collaborators/${bruno.id}`, null, anna.token);
  assert.deepEqual((await list(bruno)).items.filter((x) => x.kind === 'playlist_invite'), []);
  assert.equal((await list(carla)).items.filter((x) => x.kind === 'playlist_invite').length, 1);
  await w.call('DELETE', `/v1/playlists/${p.id}`, null, anna.token);
  assert.deepEqual((await list(carla)).items.filter((x) => x.kind === 'playlist_invite'), []);
});

test('letto fino a un istante: quelle dopo restano da leggere', async () => {
  const anna = await w.account('lettrice');
  const senders = [];
  for (let i = 0; i < 3; i++) senders.push(await w.account(`mittente${i}`));
  for (const [i, sender] of senders.entries()) {
    await w.call('POST', '/v1/friends/requests', { handle: 'lettrice' }, sender.token);
    await w.db.prepare("UPDATE notifications SET created_at = ?2 WHERE user_id = ?1 AND from_id = ?3").bind(anna.id, 1000 * (i + 1), sender.id).run();
  }
  assert.equal((await list(anna)).unread, 3);
  assert.deepEqual((await list(anna)).items.map((x) => x.from.handle), ['mittente2', 'mittente1', 'mittente0'], 'dalla più recente');

  assert.equal((await read(anna, { up_to: 2000 })).status, 204);
  const after = await list(anna);
  assert.equal(after.unread, 1);
  assert.deepEqual(after.items.map((x) => x.read), [false, true, true]);
  // Senza up_to: tutte. Rileggere non cambia niente.
  assert.equal((await read(anna)).status, 204);
  assert.equal((await list(anna)).unread, 0);
  assert.equal((await read(anna)).status, 204);
  assert.equal((await read(anna, { up_to: 'ieri' })).body.error, 'invalid_up_to');
  // Le notifiche di un altro non si toccano.
  const other = await w.account('altra.lettrice');
  await w.call('POST', '/v1/friends/requests', { handle: 'altra.lettrice' }, senders[0].token);
  await read(anna);
  assert.equal((await list(other)).unread, 1);
});

test('since e pagine', async () => {
  const anna = await w.account('tante.notifiche');
  for (let i = 1; i <= 5; i++) {
    await w.db
      .prepare("INSERT INTO notifications (id, user_id, kind, from_id, ref, data, created_at) VALUES (?1, ?2, 'friend_accepted', NULL, NULL, '{}', ?3)")
      .bind(`n-${i}`, anna.id, 1000 * i)
      .run();
  }
  assert.deepEqual((await list(anna, '?since=3000')).items.map((x) => x.id), ['n-5', 'n-4'], 'solo quelle nate dopo');
  assert.deepEqual((await list(anna, '?since=5000')).items, []);
  const first = await list(anna, '?limit=2');
  assert.deepEqual(first.items.map((x) => x.id), ['n-5', 'n-4']);
  const second = await list(anna, `?limit=2&cursor=${first.next_cursor}`);
  assert.deepEqual(second.items.map((x) => x.id), ['n-3', 'n-2']);
  const third = await list(anna, `?limit=2&cursor=${second.next_cursor}`);
  assert.deepEqual(third.items.map((x) => x.id), ['n-1']);
  assert.equal(third.next_cursor, null);
  assert.equal(first.items[0].from, null, 'una notifica senza mittente');
  assert.equal((await w.call('GET', '/v1/notifications', null, null)).status, 401);
});

test('le notifiche più vecchie di 90 giorni si cancellano da sole', async () => {
  const anna = await w.account('vecchie.notifiche');
  const insert = (id, age) => w.db
    .prepare("INSERT INTO notifications (id, user_id, kind, data, created_at) VALUES (?1, ?2, 'friend_accepted', '{}', ?3)")
    .bind(id, anna.id, Date.now() - age * 86_400_000)
    .run();
  await insert('vecchia', 91);
  await insert('recente', 89);
  await w.cleanup(anna.token);
  assert.deepEqual((await list(anna)).items.map((x) => x.id), ['recente']);
});
