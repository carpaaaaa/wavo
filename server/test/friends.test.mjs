// Amicizie: richiesta, accettazione, rifiuto, ritiro, rimozione; le tre impostazioni di chi riceve; i blocchi.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const ask = (from, to) => w.call('POST', '/v1/friends/requests', { handle: to.handle }, from.token);
const friendsOf = async (who) => (await w.call('GET', '/v1/friends', null, who.token)).body;
const notificationsOf = async (who) => (await w.call('GET', '/v1/notifications', null, who.token)).body.items;
const setRequests = (who, mode) => w.call('PATCH', '/v1/me', { privacy: { friend_requests: mode } }, who.token);
const relation = async (viewer, target) => (await w.call('GET', `/v1/users/${target.handle}`, null, viewer.token)).body.user;

test('uno chiede, l’altro accetta: amici nei due versi', async () => {
  const anna = await w.account('anna', { display_name: 'Anna' });
  const bruno = await w.account('bruno', { display_name: 'Bruno' });

  const asked = await ask(anna, bruno);
  assert.equal(asked.status, 201, asked.text);
  assert.equal(asked.body.status, 'pending');
  assert.deepEqual(asked.body.request.user, { id: bruno.id, handle: 'bruno', display_name: 'Bruno', avatar: null, accent: null });
  const id = asked.body.request.id;

  // Chi ha chiesto la vede fra le uscite, chi l'ha ricevuta fra le entrate; nessuno è ancora amico.
  const a = await friendsOf(anna);
  assert.deepEqual(a.friends, []);
  assert.deepEqual(a.incoming, []);
  assert.equal(a.outgoing.length, 1);
  assert.equal(a.outgoing[0].id, id);
  assert.equal(a.outgoing[0].user.handle, 'bruno');
  const b = await friendsOf(bruno);
  assert.equal(b.incoming.length, 1);
  assert.equal(b.incoming[0].user.handle, 'anna');
  assert.deepEqual(b.outgoing, []);
  assert.deepEqual((await relation(anna, bruno)).relation, 'request_sent');
  assert.deepEqual((await relation(bruno, anna)).relation, 'request_received');
  assert.equal((await relation(bruno, anna)).request_id, id);
  assert.equal((await w.call('GET', '/v1/me', null, bruno.token)).body.counts.friend_requests, 1);

  // Chiedere due volte non crea una seconda richiesta.
  const twice = await ask(anna, bruno);
  assert.equal(twice.status, 200);
  assert.equal(twice.body.request.id, id);

  // Solo chi l'ha ricevuta può accettarla.
  assert.equal((await w.call('POST', `/v1/friends/requests/${id}/accept`, null, anna.token)).status, 404);
  const accepted = await w.call('POST', `/v1/friends/requests/${id}/accept`, null, bruno.token);
  assert.equal(accepted.status, 200);
  assert.equal(accepted.body.friend.handle, 'anna');
  assert.ok(accepted.body.friend.since > 0);

  for (const [who, other] of [[anna, 'bruno'], [bruno, 'anna']]) {
    const list = await friendsOf(who);
    assert.deepEqual(list.friends.map((f) => f.handle), [other]);
    assert.deepEqual(Object.keys(list.friends[0]).sort(), ['accent', 'avatar', 'display_name', 'handle', 'id', 'note', 'since', 'status']);
    assert.deepEqual(list.incoming, []);
    assert.deepEqual(list.outgoing, []);
  }
  assert.equal((await relation(anna, bruno)).relation, 'friend');
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.counts.friends, 1);
  assert.equal((await ask(anna, bruno)).body.error, 'already_friends');
  assert.equal((await w.call('POST', `/v1/friends/requests/${id}/accept`, null, bruno.token)).status, 404, 'la richiesta è chiusa');
});

test('chiedere a chi aveva già chiesto accetta subito', async () => {
  const anna = await w.account('reciproca');
  const bruno = await w.account('reciproco');
  assert.equal((await ask(anna, bruno)).status, 201);
  const back = await ask(bruno, anna);
  assert.equal(back.status, 200);
  assert.equal(back.body.status, 'friends');
  assert.equal(back.body.friend.handle, 'reciproca');
  assert.deepEqual((await friendsOf(anna)).friends.map((f) => f.handle), ['reciproco']);
  assert.deepEqual((await friendsOf(anna)).outgoing, []);
  assert.deepEqual((await friendsOf(bruno)).incoming, []);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM friend_requests WHERE from_id IN (?1, ?2)').bind(anna.id, bruno.id).first()).n, 0);
  // Chi aveva chiesto per prima viene a sapere che è stata accettata.
  assert.ok((await notificationsOf(anna)).some((n) => n.kind === 'friend_accepted' && n.from.handle === 'reciproco'));
});

test('rifiutare: la richiesta sparisce, senza amicizia e senza notifiche a chi aveva chiesto', async () => {
  const anna = await w.account('respinta');
  const bruno = await w.account('severo');
  const id = (await ask(anna, bruno)).body.request.id;
  assert.equal((await notificationsOf(bruno)).filter((n) => n.kind === 'friend_request').length, 1);

  assert.equal((await w.call('POST', `/v1/friends/requests/${id}/decline`, null, anna.token)).status, 404, 'solo chi l’ha ricevuta');
  assert.equal((await w.call('POST', `/v1/friends/requests/${id}/decline`, null, bruno.token)).status, 204);
  assert.deepEqual((await friendsOf(bruno)).incoming, []);
  assert.deepEqual((await friendsOf(anna)).outgoing, []);
  assert.deepEqual((await friendsOf(anna)).friends, []);
  assert.deepEqual(await notificationsOf(anna), []);
  assert.deepEqual(await notificationsOf(bruno), [], 'anche la notifica della richiesta va via');
  assert.equal((await relation(anna, bruno)).relation, 'none');
  // Dopo un rifiuto si può chiedere di nuovo.
  assert.equal((await ask(anna, bruno)).status, 201);
});

test('ritirare la propria richiesta', async () => {
  const anna = await w.account('ripensa');
  const bruno = await w.account('ignaro');
  const id = (await ask(anna, bruno)).body.request.id;
  assert.equal((await w.call('DELETE', `/v1/friends/requests/${id}`, null, bruno.token)).status, 404, 'solo chi l’ha mandata');
  assert.equal((await w.call('DELETE', `/v1/friends/requests/${id}`, null, anna.token)).status, 204);
  assert.deepEqual((await friendsOf(bruno)).incoming, []);
  assert.deepEqual(await notificationsOf(bruno), []);
  assert.equal((await w.call('DELETE', `/v1/friends/requests/${id}`, null, anna.token)).status, 404);
  assert.equal((await w.call('POST', `/v1/friends/requests/${id}/accept`, null, bruno.token)).status, 404);
});

test('togliere un amico: sparisce per tutti e due', async () => {
  const anna = await w.account('exa');
  const bruno = await w.account('exb');
  await w.befriend(anna, bruno);
  assert.equal((await w.call('DELETE', `/v1/friends/${bruno.id}`, null, anna.token)).status, 204);
  assert.deepEqual((await friendsOf(anna)).friends, []);
  assert.deepEqual((await friendsOf(bruno)).friends, []);
  assert.equal((await w.call('DELETE', `/v1/friends/${bruno.id}`, null, anna.token)).status, 404);
  assert.equal((await relation(bruno, anna)).relation, 'none');
});

test('casi che non hanno senso: se stessi, handle sconosciuti o malformati', async () => {
  const anna = await w.account('sola');
  assert.equal((await ask(anna, anna)).body.error, 'self_request');
  assert.equal((await w.call('POST', '/v1/friends/requests', { handle: 'nessuno.qui' }, anna.token)).status, 404);
  assert.equal((await w.call('POST', '/v1/friends/requests', { handle: '..' }, anna.token)).status, 404);
  assert.equal((await w.call('POST', '/v1/friends/requests', {}, anna.token)).status, 404);
  assert.equal((await w.call('GET', '/v1/friends', null, null)).status, 401);
});

test('friend_requests = nobody: nessuno può chiedere; = everyone: tutti', async () => {
  const anna = await w.account('chiusa');
  const bruno = await w.account('qualcuno');
  await setRequests(anna, 'nobody');
  const res = await ask(bruno, anna);
  assert.equal(res.status, 403);
  assert.equal(res.body.error, 'requests_closed');
  assert.deepEqual((await friendsOf(anna)).incoming, []);
  assert.deepEqual(await notificationsOf(anna), []);

  // Lei però può chiedere agli altri, e chi riceve può accettare.
  assert.equal((await ask(anna, bruno)).status, 201);

  await setRequests(anna, 'everyone');
  const carla = await w.account('chiunque');
  assert.equal((await ask(carla, anna)).status, 201);
});

test('friend_requests = friends_of_friends: solo chi ha un amico in comune', async () => {
  const anna = await w.account('cerchia');
  const amica = await w.account('amica.comune');
  const vicino = await w.account('vicino');
  const estraneo = await w.account('estraneo');
  await w.befriend(anna, amica);
  await w.befriend(vicino, amica);
  await setRequests(anna, 'friends_of_friends');

  const far = await ask(estraneo, anna);
  assert.equal(far.status, 403);
  assert.equal(far.body.error, 'requests_closed');
  const near = await ask(vicino, anna);
  assert.equal(near.status, 201, 'ha un’amica in comune');

  // Se l'amicizia in comune finisce, chi non l'aveva ancora chiesto non può più.
  const tardivo = await w.account('tardivo');
  await w.befriend(tardivo, amica);
  await w.call('DELETE', `/v1/friends/${amica.id}`, null, tardivo.token);
  assert.equal((await ask(tardivo, anna)).status, 403);
});

test('chi aveva già ricevuto una richiesta la accetta anche se ora non ne accetta di nuove', async () => {
  const anna = await w.account('prima.aperta');
  const bruno = await w.account('in.tempo');
  const id = (await ask(bruno, anna)).body.request.id;
  await setRequests(anna, 'nobody');
  assert.equal((await w.call('POST', `/v1/friends/requests/${id}/accept`, null, anna.token)).status, 200);
});

test('blocco: via l’amicizia e le richieste, e i due non si vedono più in nessun modo', async () => {
  const anna = await w.account('blocca');
  const bruno = await w.account('bloccato');
  const carla = await w.account('terza');
  await w.befriend(anna, bruno);
  await w.call('PATCH', '/v1/me', { display_name: 'Bloccato Trovabile' }, bruno.token);
  const publicList = (await w.call('POST', '/v1/playlists', { name: 'Pubblica di Anna', visibility: 'public' }, anna.token)).body.playlist;
  const linkList = (await w.call('POST', '/v1/playlists', { name: 'Col link di Bruno', visibility: 'link' }, bruno.token)).body.playlist;
  assert.equal((await w.call('PUT', `/v1/playlists/${publicList.id}/follow`, null, bruno.token)).status, 204);

  const blocked = await w.call('POST', '/v1/blocks', { user_id: bruno.id }, anna.token);
  assert.equal(blocked.status, 204);
  const list = await w.call('GET', '/v1/blocks', null, anna.token);
  assert.equal(list.body.items.length, 1);
  assert.equal(list.body.items[0].user.handle, 'bloccato');
  assert.deepEqual((await w.call('GET', '/v1/blocks', null, bruno.token)).body.items, [], 'chi è bloccato non lo vede in un elenco');

  // Non sono più amici, e nessuno dei due trova l'altro: profilo, ricerca, playlist, richieste.
  assert.deepEqual((await friendsOf(anna)).friends, []);
  assert.deepEqual((await friendsOf(bruno)).friends, []);
  for (const [viewer, target] of [[anna, bruno], [bruno, anna]]) {
    assert.equal((await w.call('GET', `/v1/users/${target.handle}`, null, viewer.token)).status, 404);
    assert.equal((await w.call('GET', `/v1/users/${target.handle}/playlists`, null, viewer.token)).status, 404);
    const found = (await w.call('GET', `/v1/users/search?q=${target.handle.slice(0, 5)}`, null, viewer.token)).body.items;
    assert.deepEqual(found.filter((u) => u.id === target.id), []);
    const req = await ask(viewer, target);
    assert.equal(req.status, 404, 'come se non esistesse');
  }
  assert.equal((await w.call('GET', `/v1/playlists/${publicList.id}`, null, bruno.token)).status, 404, 'nemmeno la playlist pubblica');
  assert.equal((await w.call('GET', `/v1/playlists/${linkList.id}`, null, anna.token)).status, 404, 'nemmeno col link');
  assert.equal((await w.call('PUT', `/v1/playlists/${publicList.id}/follow`, null, bruno.token)).status, 404);
  assert.equal((await w.call('GET', '/v1/playlists', null, bruno.token)).body.items.filter((p) => p.id === publicList.id).length, 0, 'non la segue più');
  assert.equal((await w.call('GET', `/v1/playlists/${publicList.id}`, null, anna.token)).body.playlist.followers, 0);

  // Gli altri continuano a vedere tutti e due.
  assert.equal((await w.call('GET', '/v1/users/blocca', null, carla.token)).status, 200);
  assert.equal((await w.call('GET', '/v1/users/bloccato', null, carla.token)).status, 200);

  // Tolto il blocco si rivedono, ma l'amicizia non torna da sola.
  assert.equal((await w.call('DELETE', `/v1/blocks/${bruno.id}`, null, anna.token)).status, 204);
  assert.equal((await w.call('GET', '/v1/users/blocca', null, bruno.token)).status, 200);
  assert.deepEqual((await friendsOf(anna)).friends, []);
  assert.equal((await ask(bruno, anna)).status, 201);
});

test('un blocco cancella anche le richieste in sospeso e le notifiche fra i due', async () => {
  const anna = await w.account('infastidita');
  const bruno = await w.account('insistente');
  await ask(bruno, anna);
  assert.equal((await notificationsOf(anna)).length, 1);
  await w.call('POST', '/v1/blocks', { user_id: bruno.id }, anna.token);
  assert.deepEqual((await friendsOf(anna)).incoming, []);
  assert.deepEqual((await friendsOf(bruno)).outgoing, []);
  assert.deepEqual(await notificationsOf(anna), []);

  assert.equal((await w.call('POST', '/v1/blocks', { user_id: anna.id }, anna.token)).body.error, 'self_block');
  assert.equal((await w.call('POST', '/v1/blocks', { user_id: crypto.randomUUID() }, anna.token)).status, 404);
  assert.equal((await w.call('POST', '/v1/blocks', { user_id: 'non-un-id' }, anna.token)).status, 400);
  assert.equal((await w.call('POST', '/v1/blocks', { user_id: bruno.id }, anna.token)).status, 204, 'bloccare due volte non è un errore');
  assert.equal((await w.call('GET', '/v1/blocks', null, anna.token)).body.items.length, 1);
});
