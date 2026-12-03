// Ascoltare la sessione di qualcuno (src/session.js): chi può farlo secondo listen_along, il 404 sempre uguale, la
// posizione portata ad adesso, chi ascolta nel pulse e in /v1/me/listeners, una persona alla volta, l'uscita, la
// scadenza, i blocchi; i gusti mostrati a tutti (taste_audience) e la jam dove aggiungono solo gli amici.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, track, at, PASSWORD } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const T = Date.UTC(2026, 11, 3, 18, 0, 0);
const patch = (who, body, headers = {}) => w.call('PATCH', '/v1/me', body, who.token, headers);
const listen = (who, n, headers = at(T), extra = {}) => w.call('PUT', '/v1/me/presence', { track: track(n, { duration_ms: 200_000 }), playing: true, position_ms: 10_000, ...extra }, who.token, headers);
const session = (who, host, headers = at(T)) => w.call('GET', `/v1/users/${host.handle}/session`, null, who.token, headers);
const leave = (who, host, headers = at(T)) => w.call('DELETE', `/v1/users/${host.handle}/session`, null, who.token, headers);
const listeners = async (who, headers = at(T)) => (await w.call('GET', '/v1/me/listeners', null, who.token, headers)).body;
const pulse = async (who, headers = at(T)) => (await w.call('GET', '/v1/me/pulse', null, who.token, headers)).body;
const profile = async (who, other, headers = at(T)) => (await w.call('GET', `/v1/users/${other.handle}`, null, who.token, headers)).body.user;
const along = (who, policy) => patch(who, { privacy: { listen_along: policy } });
const follow = (who, other) => w.call('PUT', `/v1/users/${other.handle}/follow`, null, who.token);
const handles = (list) => list.map((p) => p.user.handle);

test('di base solo gli amici: un amico segue la sessione, chi segue e gli altri prendono 404', async () => {
  const host = await w.account('ospite.base');
  const amica = await w.account('amica.base');
  const fan = await w.account('fan.base');
  const altro = await w.account('altro.base');
  await w.befriend(host, amica);
  await follow(fan, host);
  assert.equal((await listen(host, 1)).status, 200);

  const res = await session(amica, host, at(T + 5_000));
  assert.equal(res.status, 200, res.text);
  assert.equal(res.body.host.handle, 'ospite.base');
  assert.equal(res.body.track.key, track(1).key);
  assert.equal(res.body.playing, true);
  assert.equal(res.body.position_ms, 15_000, 'la posizione salvata più i 5 secondi passati');
  assert.equal(res.body.listeners, 1);

  for (const who of [fan, altro]) {
    const no = await session(who, host);
    assert.equal(no.status, 404);
    assert.equal(no.body.error, 'not_found');
  }
  // Se stessi: niente da seguire.
  assert.equal((await session(host, host)).status, 404);
  // Le scelte sbagliate non si salvano.
  assert.equal((await along(host, 'tutti')).status, 400);
});

test('le quattro scelte: tutti, amici e follower, solo amici, nessuno', async () => {
  const host = await w.account('ospite.scelte');
  const amica = await w.account('amica.scelte');
  const fan = await w.account('fan.scelte');
  const altro = await w.account('altro.scelte');
  await w.befriend(host, amica);
  await follow(fan, host);
  await listen(host, 2);
  const can = async () => Promise.all([amica, fan, altro].map(async (who) => (await session(who, host)).status === 200));

  assert.equal((await along(host, 'everyone')).status, 200);
  assert.deepEqual(await can(), [true, true, true]);
  await along(host, 'friends_followers');
  assert.deepEqual(await can(), [true, true, false]);
  await along(host, 'friends');
  assert.deepEqual(await can(), [true, false, false]);
  await along(host, 'off');
  assert.deepEqual(await can(), [false, false, false]);
  assert.equal((await w.call('GET', '/v1/me', null, host.token)).body.user.privacy.listen_along, 'off');
});

test('senza condivisione, in sessione privata o con l’ascolto fermo da tempo non c’è sessione', async () => {
  const host = await w.account('ospite.spento');
  const amica = await w.account('amica.spento');
  await w.befriend(host, amica);
  await listen(host, 3);
  assert.equal((await session(amica, host)).status, 200);
  // Fermo da più dell'intervallo di presenza (almeno 2 minuti): 404.
  assert.equal((await session(amica, host, at(T + 10 * 60_000))).status, 404);

  await patch(host, { privacy: { private_until: T + 3_600_000 } }, at(T));
  await listen(host, 3);
  assert.equal((await session(amica, host)).status, 404, 'sessione privata');
  await patch(host, { privacy: { private_until: null, share_listening: 'off' } }, at(T));
  await listen(host, 3);
  assert.equal((await session(amica, host)).status, 404, 'condivisione spenta');
});

test('chi ascolta lo vede chi è ascoltato: nel pulse e nella lista, una persona alla volta, l’uscita e la scadenza', async () => {
  const host = await w.account('ospite.lista', { display_name: 'Ospite' });
  const altroHost = await w.account('ospite.altro');
  const prima = await w.account('prima.lista');
  const seconda = await w.account('seconda.lista');
  for (const who of [prima, seconda]) {
    await w.befriend(host, who);
    await w.befriend(altroHost, who);
  }
  await listen(host, 4);
  await listen(altroHost, 5);
  assert.deepEqual((await pulse(host)).listeners, { count: 0, people: [] });

  await session(prima, host, at(T + 1_000));
  const two = await session(seconda, host, at(T + 2_000));
  assert.equal(two.body.listeners, 2);
  // Chiedere ancora a breve distanza non conta due volte.
  assert.equal((await session(prima, host, at(T + 3_000))).body.listeners, 2);

  const seen = (await pulse(host, at(T + 4_000))).listeners;
  assert.equal(seen.count, 2);
  assert.deepEqual(handles(seen.people), ['prima.lista', 'seconda.lista'], 'dal primo arrivato');
  assert.equal(seen.people[0].since, T + 1_000);
  const list = await listeners(host, at(T + 4_000));
  assert.equal(list.count, 2);
  assert.deepEqual(Object.keys(list.items[0]).sort(), ['since', 'user']);

  // Passare a un'altra persona toglie dalla lista di prima.
  assert.equal((await session(prima, altroHost, at(T + 5_000))).status, 200);
  assert.deepEqual(handles((await listeners(host, at(T + 6_000))).items), ['seconda.lista']);
  assert.deepEqual(handles((await listeners(altroHost, at(T + 6_000))).items), ['prima.lista']);

  // Smettere: subito fuori. Due volte va bene lo stesso.
  assert.equal((await leave(seconda, host, at(T + 7_000))).status, 204);
  assert.equal((await leave(seconda, host, at(T + 7_000))).status, 204);
  assert.equal((await listeners(host, at(T + 8_000))).count, 0);

  // Chi non chiede più per 45 secondi esce da solo.
  await listen(altroHost, 5, at(T + 9_000));
  assert.equal((await listeners(altroHost, at(T + 40_000))).count, 1);
  assert.equal((await listeners(altroHost, at(T + 60_000))).count, 0);
  // E tornando ricomincia da adesso.
  await listen(altroHost, 5, at(T + 61_000));
  await session(prima, altroHost, at(T + 62_000));
  assert.equal((await listeners(altroHost, at(T + 63_000))).items[0].since, T + 62_000);

  // Con la condivisione spenta la lista è vuota.
  await patch(altroHost, { privacy: { share_listening: 'off' } }, at(T + 63_000));
  assert.deepEqual(await listeners(altroHost, at(T + 64_000)), { count: 0, items: [] });
});

test('un blocco toglie l’ascolto e la sessione; l’account eliminato non resta nelle liste', async () => {
  const host = await w.account('ospite.blocca');
  const fan = await w.account('fan.blocca');
  await along(host, 'everyone');
  await listen(host, 6);
  assert.equal((await session(fan, host)).status, 200);
  assert.equal((await listeners(host)).count, 1);

  assert.equal((await w.call('POST', '/v1/blocks', { user_id: fan.id }, host.token)).status, 204);
  assert.equal((await listeners(host)).count, 0);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM listeners WHERE host_id = ?1').bind(host.id).first()).n, 0);
  assert.equal((await session(fan, host)).status, 404);

  // Chi ascoltava elimina l'account: la sua riga va via con lui.
  const via = await w.account('via.blocca');
  assert.equal((await session(via, host)).status, 200);
  assert.equal((await listeners(host)).count, 1);
  assert.equal((await w.call('DELETE', '/v1/me', { password: PASSWORD }, via.token)).status, 204);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM listeners WHERE listener_id = ?1').bind(via.id).first()).n, 0);
});

test('il profilo dice a chi può farlo che può seguire la sessione, e cosa suona anche a chi non è amico', async () => {
  const host = await w.account('ospite.profilo');
  const amica = await w.account('amica.profilo');
  const altro = await w.account('altro.profilo');
  await w.befriend(host, amica);
  await listen(host, 7);

  assert.equal((await profile(amica, host)).can_listen_along, true);
  const stranger = await profile(altro, host);
  assert.equal(stranger.can_listen_along, false);
  assert.equal(stranger.now_playing, null);
  assert.equal((await profile(host, host)).can_listen_along, false);

  await along(host, 'everyone');
  const open = await profile(altro, host);
  assert.equal(open.can_listen_along, true);
  assert.equal(open.now_playing.track.key, track(7).key);
  assert.equal(open.jam, null, 'la stanza resta degli amici');
  // In pausa da poco: si vede cosa c'era, ma non si può seguire.
  await listen(host, 7, at(T), { playing: false });
  assert.equal((await profile(altro, host)).can_listen_along, false);
});

test('i gusti a tutti: chi non è amico li vede, e share_taste rimandato acceso non torna ad amici', async () => {
  const anna = await w.account('anna.gusti.tutti');
  const bruno = await w.account('bruno.gusti.tutti');
  const taste = { top_artists: [{ name: 'Artista Uno', weight: 1 }], top_genres: [] };
  assert.equal((await patch(anna, { privacy: { share_taste: true }, taste })).status, 200);
  assert.equal((await profile(bruno, anna)).taste, null, 'di base solo agli amici');

  const res = await patch(anna, { privacy: { taste_audience: 'everyone' } });
  assert.equal(res.body.user.privacy.taste_audience, 'everyone');
  assert.equal((await profile(bruno, anna)).taste.top_artists[0].name, 'Artista Uno');
  // Un client che conosce solo share_taste lo rimanda acceso: resta «tutti».
  await patch(anna, { privacy: { share_taste: true } });
  assert.equal((await profile(bruno, anna)).taste.top_artists[0].name, 'Artista Uno');
  // Spento, non lo vede più nessuno; e la scelta sbagliata è un 400.
  await patch(anna, { privacy: { share_taste: false } });
  assert.equal((await profile(bruno, anna)).taste, null);
  assert.equal((await patch(anna, { privacy: { taste_audience: 'followers' } })).status, 400);
});

test('jam con only_friends_add: entrano tutti, aggiungono solo gli amici di chi ospita', async () => {
  const host = await w.account('ospite.jam.amici');
  const amica = await w.account('amica.jam.amici');
  const altro = await w.account('altro.jam.amici');
  await w.befriend(host, amica);
  const created = await w.call('POST', '/v1/jams', { only_friends_add: true }, host.token);
  assert.equal(created.status, 201, created.text);
  assert.deepEqual(created.body.settings, { guests_can_add: true, guests_can_control: false, only_friends_add: true });
  assert.equal((await w.call('POST', '/v1/jams', { only_friends_add: 'sì' }, altro.token)).status, 400);
  const { code } = created.body;

  const h = await w.socket(code, host.token);
  const a = await w.socket(code, amica.token);
  const x = await w.socket(code, altro.token);
  await x.state((s) => s.people.length === 3);

  x.send({ t: 'queue.add', tracks: [track(1)] });
  assert.deepEqual(await x.next((m) => m.t === 'error'), { t: 'error', code: 'forbidden' });
  a.send({ t: 'queue.add', tracks: [track(2)] });
  assert.equal((await h.state((s) => s.queue.length === 1)).queue[0].added_by, amica.id);

  // L'ospite lo spegne: adesso aggiunge anche chi non è amico.
  h.send({ t: 'settings', only_friends_add: false });
  await x.state((s) => s.settings.only_friends_add === false);
  x.send({ t: 'queue.add', tracks: [track(3)] });
  assert.equal((await h.state((s) => s.queue.length === 2)).queue[1].added_by, altro.id);
  // Un ospite non cambia l'impostazione, e un valore sbagliato è rifiutato.
  x.send({ t: 'settings', only_friends_add: true });
  assert.equal((await x.next((m) => m.t === 'error')).code, 'forbidden');
  h.send({ t: 'settings', only_friends_add: 'forse' });
  assert.equal((await h.next((m) => m.t === 'error')).code, 'invalid_settings');
  for (const s of [h, a, x]) s.close?.();
});
