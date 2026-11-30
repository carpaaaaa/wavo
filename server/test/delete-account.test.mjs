// Eliminazione dell'account: serve la password, e non resta niente. Righe, sessioni, immagini in R2, playlist sue,
// il suo posto nelle playlist e nelle stanze degli altri.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, from, freshIp, track, at, PASSWORD } from './worker.mjs';

let w;
before(async () => { w = await startWorker({ bindings: { EARLY_SUPPORTERS: '100' } }); });
after(async () => { await w?.dispose(); });

const png = () => Uint8Array.from(Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64'));
const put = (path, token) => w.raw(path, { method: 'PUT', headers: { authorization: `Bearer ${token}` }, body: png() });

// Ogni tabella e ogni colonna di testo: l'id di chi se n'è andato non deve comparire da nessuna parte.
async function traces(needles) {
  const tables = (await w.db.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE '_cf_%' AND name NOT LIKE 'd1_%'").all()).results;
  const found = [];
  for (const { name } of tables) {
    const rows = (await w.db.prepare(`SELECT * FROM ${name}`).all()).results;
    for (const row of rows) {
      const text = JSON.stringify(row);
      for (const needle of needles) if (text.includes(needle)) found.push(`${name}: ${text.slice(0, 160)}`);
    }
  }
  return found;
}

test('serve la password giusta; cinque errori bloccano per 15 minuti', async () => {
  const anna = await w.account('prudente');
  assert.equal((await w.call('DELETE', '/v1/me', {}, anna.token)).body.error, 'password_required');
  assert.equal((await w.call('DELETE', '/v1/me', null, anna.token)).body.error, 'password_required');
  for (let i = 0; i < 5; i++) {
    const res = await w.call('DELETE', '/v1/me', { password: `sbagliata-${i}` }, anna.token);
    assert.equal(res.status, 403);
    assert.equal(res.body.error, 'wrong_password');
  }
  const locked = await w.call('DELETE', '/v1/me', { password: PASSWORD }, anna.token);
  assert.equal(locked.status, 429, 'bloccata anche con quella giusta');
  assert.equal(locked.body.error, 'too_many_attempts');
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).status, 200, 'l’account c’è ancora');
  await w.db.prepare('UPDATE login_attempts SET locked_until = 1 WHERE key = ?1').bind(`user:${anna.id}`).run();
  assert.equal((await w.call('DELETE', '/v1/me', { password: PASSWORD }, anna.token)).status, 204);
  assert.equal((await w.call('DELETE', '/v1/me', { password: PASSWORD }, null)).status, 401);
});

test('non resta niente: righe, sessioni, immagini, playlist, amicizie, stanze, ascolti, badge', async () => {
  const anna = await w.account('se.ne.va', { display_name: 'Anna Che Va' });
  const bruno = await w.account('resta');
  const carla = await w.account('resta.anche.lei');
  const second = (await w.call('POST', '/v1/auth/login', { login: 'se.ne.va', password: PASSWORD, device: 'Telefono' }, null, from(freshIp()))).body.session_token;

  // Tutto quello che un account può avere.
  await w.befriend(anna, bruno);
  await w.call('POST', '/v1/friends/requests', { handle: 'resta.anche.lei' }, anna.token);
  await w.call('POST', '/v1/blocks', { user_id: (await w.account('bloccata')).id }, anna.token);
  await w.call('PATCH', '/v1/me', { handle: 'se.ne.va.davvero', bio: 'Ciao', status: { text: 'in partenza' }, theme: { colors: ['#112233'] } }, anna.token);
  const avatar = (await (await put('/v1/me/avatar', anna.token)).json()).avatar;
  const banner = (await (await put('/v1/me/banner', anna.token)).json()).banner;
  // L'immagine dietro la scheda e la stanza col titolo sono bonus dei membri: Anna ha il badge member.
  await w.db.prepare(`INSERT INTO user_badges (user_id, badge_id, season, rank, tier, awarded_at) VALUES (?1, 'member', '', NULL, 1, ?2)`).bind(anna.id, Date.now()).run();
  await w.call('PATCH', '/v1/me', { plate: { style: 'gold' } }, anna.token);
  const background = (await (await put('/v1/me/background', anna.token)).json()).background;
  const own = (await w.call('POST', '/v1/playlists', { name: 'Sua', visibility: 'public' }, anna.token)).body.playlist;
  const cover = (await (await put(`/v1/playlists/${own.id}/cover`, anna.token)).json()).cover;
  await w.call('POST', `/v1/playlists/${own.id}/items`, { tracks: [track(1), track(2)] }, anna.token);
  await w.call('PUT', `/v1/playlists/${own.id}/follow`, null, carla.token);
  await w.call('PUT', `/v1/playlists/${own.id}/collaborators/${bruno.id}`, null, anna.token);
  // Nelle playlist degli altri: collabora, ha aggiunto brani, ne segue una.
  const shared = (await w.call('POST', '/v1/playlists', { name: 'Di Bruno', collaborative: true }, bruno.token)).body.playlist;
  await w.call('PUT', `/v1/playlists/${shared.id}/collaborators/${anna.id}`, null, bruno.token);
  await w.call('POST', `/v1/playlists/${shared.id}/items`, { tracks: [track(7)] }, anna.token);
  await w.call('POST', `/v1/playlists/${shared.id}/items`, { tracks: [track(8)] }, bruno.token);
  const followed = (await w.call('POST', '/v1/playlists', { name: 'Pubblica di Carla', visibility: 'public' }, carla.token)).body.playlist;
  await w.call('PUT', `/v1/playlists/${followed.id}/follow`, null, anna.token);
  const t0 = Date.UTC(2031, 2, 10, 12);
  await w.call('PUT', `/v1/library/track/${encodeURIComponent(track(1).key)}`, track(1), anna.token);
  await w.call('POST', '/v1/library/import', { tracks: [track(2)] }, anna.token);
  await w.call('DELETE', `/v1/library/track/${encodeURIComponent(track(2).key)}`, null, anna.token);
  await w.call('PUT', '/v1/me/presence', { track: track(1) }, anna.token, at(t0));
  await w.call('PUT', '/v1/me/presence', { track: track(1) }, anna.token, at(t0 + 60_000));
  await w.call('GET', '/v1/users/resta', null, anna.token);
  await w.call('GET', '/v1/users/se.ne.va.davvero', null, bruno.token);
  // Chi segue chi (due versi, e una notifica «follow» in cui Anna non è l'ultima), le reazioni date e ricevute, il
  // registro delle playlist a più mani (quella di Bruno e la sua).
  await w.call('PUT', '/v1/users/resta/follow', null, anna.token);
  await w.call('PUT', '/v1/users/se.ne.va.davvero/follow', null, bruno.token);
  await w.call('PUT', '/v1/users/resta/follow', null, carla.token);
  await w.call('PUT', '/v1/users/se.ne.va.davvero/follow', null, carla.token);
  await w.call('PUT', '/v1/me/presence', { track: track(2) }, bruno.token, at(t0));
  assert.equal((await w.call('PUT', `/v1/users/resta/reactions/${encodeURIComponent(track(2).key)}`, { emoji: 'fire' }, anna.token, at(t0))).status, 200);
  assert.equal((await w.call('PUT', `/v1/users/se.ne.va.davvero/reactions/${encodeURIComponent(track(1).key)}`, { emoji: 'love' }, bruno.token, at(t0 + 1000))).status, 200);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM song_reactions').first()).n, 2);
  await w.call('PATCH', '/v1/me', { privacy: { song_reactions: 'followers' } }, anna.token);
  assert.equal((await w.call('GET', '/v1/notifications', null, bruno.token)).body.items.filter((n) => n.kind === 'follow')[0].data.count, 2);
  assert.ok((await w.db.prepare('SELECT count(*) AS n FROM playlist_activity').first()).n >= 3, 'il registro ha righe sue');
  await w.call('POST', '/v1/auth/password/forgot', { email: anna.email }, null, from(freshIp()));
  // Una stanza sua con dentro un'altra persona, e una stanza di un altro in cui è entrata e ha messo un brano.
  const mine = (await w.call('POST', '/v1/jams', { title: 'Se ne va', public: true }, anna.token)).body.code;
  const inMine = await w.socket(mine, bruno.token);
  const hostSocket = await w.socket(mine, anna.token);
  await inMine.state((s) => s.people.length === 2);
  await w.call('POST', `/v1/jams/${mine}/invite`, { user_ids: [bruno.id] }, anna.token);
  const theirs = (await w.call('POST', '/v1/jams', {}, carla.token)).body.code;
  const carlaSocket = await w.socket(theirs, carla.token);
  const guestSocket = await w.socket(theirs, anna.token);
  await carlaSocket.state((s) => s.people.length === 2);
  guestSocket.send({ t: 'queue.add', tracks: [track(3)] });
  await carlaSocket.state((s) => s.queue.length === 1);
  await w.call('POST', `/v1/jams/${theirs}/ticket`, null, anna.token);

  const keys = [avatar, banner, background, cover].map((image) => image.url.split('/').pop());
  const objects = async () => (await w.bucket.list()).objects.map((o) => o.key);
  for (const key of keys) assert.ok((await objects()).includes(key));
  assert.ok((await traces([anna.id])).length > 20, 'prima ce n’è ovunque');

  const res = await w.call('DELETE', '/v1/me', { password: PASSWORD }, anna.token);
  assert.equal(res.status, 204, res.text);

  // Nel database non c'è più il suo id, né la sua email, né i suoi handle, in nessuna tabella.
  assert.deepEqual(await traces([anna.id, anna.email, 'se.ne.va', 'Anna Che Va']), []);
  // Le sue sessioni non valgono più, nessuna delle due.
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).status, 401);
  assert.equal((await w.call('GET', '/v1/me', null, second)).status, 401);
  // Le immagini non sono più in R2 né raggiungibili.
  const left = await objects();
  for (const key of keys) assert.ok(!left.includes(key));
  for (const image of [avatar, banner, background, cover]) assert.equal((await w.raw(image.url)).status, 404);

  // Per gli altri: non è più fra gli amici, il suo profilo e le sue playlist non esistono.
  assert.deepEqual((await w.call('GET', '/v1/friends', null, bruno.token)).body, { friends: [], incoming: [], outgoing: [] });
  assert.deepEqual((await w.call('GET', '/v1/friends', null, carla.token)).body.incoming, []);
  assert.equal((await w.call('GET', '/v1/users/se.ne.va.davvero', null, bruno.token)).status, 404);
  assert.equal((await w.call('GET', `/v1/playlists/${own.id}`, null, bruno.token)).status, 404);
  assert.deepEqual((await w.call('GET', '/v1/playlists', null, carla.token)).body.items.map((p) => p.name), ['Pubblica di Carla']);
  assert.deepEqual((await w.call('GET', '/v1/friends/activity', null, bruno.token)).body.items, []);
  assert.deepEqual((await w.call('GET', '/v1/notifications', null, bruno.token)).body.items.filter((n) => n.from && n.from.handle.startsWith('se.ne')), []);

  // Nella playlist di Bruno non collabora più; il brano che aveva aggiunto resta, senza il suo nome.
  const after = (await w.call('GET', `/v1/playlists/${shared.id}`, null, bruno.token)).body;
  assert.deepEqual(after.playlist.collaborators, []);
  assert.deepEqual(after.items.map((i) => [i.track.title, i.added_by]), [['Brano 7', null], ['Brano 8', bruno.id]]);
  assert.equal((await w.call('GET', `/v1/playlists/${followed.id}`, null, carla.token)).body.playlist.followers, 0);

  // La stanza che ospitava è passata a chi c'era; da quella di Carla è uscita, e il brano in coda non porta il suo nome.
  const passed = await inMine.state((s) => s.people.length === 1);
  assert.equal(passed.host_id, bruno.id);
  assert.deepEqual(await hostSocket.next((m) => m.t === 'error'), { t: 'error', code: 'account_deleted' });
  const emptied = await carlaSocket.state((s) => s.people.length === 1);
  assert.deepEqual(emptied.queue.map((i) => [i.track.title, i.added_by]), [['Brano 3', null]]);
  assert.equal((await w.call('GET', `/v1/jams/${mine}`, null, bruno.token)).body.host.handle, 'resta');
  assert.deepEqual((await w.call('GET', `/v1/jams/${theirs}`, null, carla.token)).body.people.map((p) => p.handle), ['resta.anche.lei']);
  inMine.close();
  carlaSocket.close();

  // I numeri di chi seguiva e di chi era seguito tornano giusti, e la notifica di Bruno resta senza il suo nome.
  assert.deepEqual([(await w.call('GET', '/v1/me', null, bruno.token)).body.counts.followers, (await w.call('GET', '/v1/me', null, bruno.token)).body.counts.following], [1, 0]);
  assert.equal((await w.call('GET', '/v1/users/resta', null, carla.token)).body.user.followers, 1);
  assert.deepEqual((await w.call('GET', '/v1/me/pulse', null, bruno.token)).body.reactions.counts, {}, 'la sua reazione non c’è più');
  assert.deepEqual((await w.call('GET', '/v1/playlists/' + shared.id + '/activity', null, bruno.token)).body.items.filter((e) => e.user === null).map((e) => e.kind), ['add']);

  // Email e handle tornano liberi: ci si può registrare di nuovo, da zero.
  assert.deepEqual((await w.call('GET', '/v1/handles/check?handle=se.ne.va.davvero')).body, { available: true });
  const again = await w.account('se.ne.va.davvero', { email: anna.email });
  assert.notEqual(again.id, anna.id);
  assert.deepEqual((await w.call('GET', '/v1/me/stats', null, again.token)).body.total_seconds, 0);
  assert.deepEqual((await w.call('GET', '/v1/library', null, again.token)).body.items, []);
});

test('una stanza ospitata da sola si chiude con l’account', async () => {
  const anna = await w.account('ospite.sola');
  const bruno = await w.account('passante');
  const { code } = (await w.call('POST', '/v1/jams', {}, anna.token)).body;
  assert.equal((await w.call('DELETE', '/v1/me', { password: PASSWORD }, anna.token)).status, 204);
  assert.equal((await w.call('GET', `/v1/jams/${code}`, null, bruno.token)).status, 404);
  assert.equal(await w.db.prepare('SELECT 1 AS x FROM jams WHERE code = ?1').bind(code).first(), null);
});
