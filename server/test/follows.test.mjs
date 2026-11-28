// Seguire una persona senza essere amici: «segui» e «smetti», i numeri sul profilo, le liste, le impostazioni
// (chi può seguirmi, numeri nascosti), la notifica che si somma, blocchi, limiti.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, at } from './worker.mjs';

let w;
let limited;
before(async () => {
  w = await startWorker();
  limited = await startWorker({ ratelimits: { RL_SOCIAL: { limit: 4 } } });
});
after(async () => {
  await w?.dispose();
  await limited?.dispose();
});

const follow = (who, target, worker = w) => worker.call('PUT', `/v1/users/${target.handle}/follow`, null, who.token);
const unfollow = (who, target, worker = w) => worker.call('DELETE', `/v1/users/${target.handle}/follow`, null, who.token);
const profile = async (viewer, target) => (await w.call('GET', `/v1/users/${target.handle}`, null, viewer.token)).body.user;
const followersOf = async (viewer, target, query = '') => (await w.call('GET', `/v1/users/${target.handle}/followers${query}`, null, viewer.token)).body;
const followingOf = async (viewer, target, query = '') => (await w.call('GET', `/v1/users/${target.handle}/following${query}`, null, viewer.token)).body;
const notificationsOf = async (who) => (await w.call('GET', '/v1/notifications', null, who.token)).body;
const followNotifications = async (who) => (await notificationsOf(who)).items.filter((n) => n.kind === 'follow');
const setPrivacy = (who, privacy) => w.call('PATCH', '/v1/me', { privacy }, who.token);
const counters = async (who) => (await w.call('GET', '/v1/me', null, who.token)).body.counts;

test('segui e smetti: i numeri su tutti e due i profili, e cosa sono l’uno per l’altro', async () => {
  const anna = await w.account('anna.segue');
  const bruno = await w.account('bruno.seguito');

  let seen = await profile(anna, bruno);
  assert.deepEqual(seen.follow, { following: false, follows_you: false, can_follow: true });
  assert.equal(seen.followers, 0);
  assert.equal(seen.following, 0);
  assert.equal(seen.relation, 'none', 'seguire non è amicizia');

  assert.equal((await follow(anna, bruno)).status, 204);
  seen = await profile(anna, bruno);
  assert.deepEqual(seen.follow, { following: true, follows_you: false, can_follow: true });
  assert.equal(seen.followers, 1);
  assert.equal(seen.relation, 'none');
  assert.equal((await counters(bruno)).followers, 1);
  assert.equal((await counters(bruno)).following, 0);
  assert.equal((await counters(anna)).following, 1);
  const back = await profile(bruno, anna);
  assert.deepEqual(back.follow, { following: false, follows_you: true, can_follow: true });
  assert.equal(back.following, 1);

  // Ripetere non cambia niente: né i numeri, né le righe, né la notifica.
  assert.equal((await follow(anna, bruno)).status, 204);
  assert.equal((await profile(anna, bruno)).followers, 1);
  assert.equal((await followNotifications(bruno)).length, 1);

  assert.equal((await unfollow(anna, bruno)).status, 204);
  assert.equal((await unfollow(anna, bruno)).status, 204, 'smettere due volte non è un errore');
  assert.equal((await profile(anna, bruno)).followers, 0);
  assert.equal((await counters(anna)).following, 0);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM follows').first()).n, 0);
});

test('errori: se stessi, sconosciuti, senza sessione', async () => {
  const anna = await w.account('anna.errori');
  assert.equal((await follow(anna, anna)).body.error, 'self_follow');
  assert.equal((await w.call('PUT', '/v1/users/nessuno.qui/follow', null, anna.token)).status, 404);
  assert.equal((await w.call('DELETE', '/v1/users/nessuno.qui/follow', null, anna.token)).status, 404);
  assert.equal((await w.call('GET', '/v1/users/nessuno.qui/followers', null, anna.token)).status, 404);
  assert.equal((await w.call('PUT', '/v1/users/anna.errori/follow', null, null)).status, 401);
  assert.equal((await w.call('POST', '/v1/users/anna.errori/follow', null, anna.token)).status, 405);
  // Un account non ancora verificato non esiste per chi cerca.
  await w.call('POST', '/v1/auth/signup', { email: 'mai.verificata@example.com', password: 'password-lunga', handle: 'mai.verificata' });
  assert.equal((await w.call('PUT', '/v1/users/mai.verificata/follow', null, anna.token)).status, 404);
});

test('le liste: chi mi segue e chi seguo, dal più recente, a pagine, con «lo seguo anch’io»', async () => {
  const star = await w.account('star.liste');
  const fans = [];
  for (let i = 1; i <= 5; i++) {
    const fan = await w.account(`fan.liste${i}`);
    fans.push(fan);
    await w.call('PUT', `/v1/users/star.liste/follow`, null, fan.token, at(1_000_000 + i * 1000));
  }
  const viewer = await w.account('chi.guarda');
  await follow(viewer, fans[1]);

  const first = await followersOf(viewer, star, '?limit=2');
  assert.deepEqual(first.items.map((x) => x.handle), ['fan.liste5', 'fan.liste4']);
  assert.deepEqual(Object.keys(first.items[0]).sort(), ['accent', 'avatar', 'display_name', 'following', 'handle', 'id', 'since']);
  assert.equal(first.items[0].since, 1_000_000 + 5000);
  const second = await followersOf(viewer, star, `?limit=2&cursor=${first.next_cursor}`);
  assert.deepEqual(second.items.map((x) => x.handle), ['fan.liste3', 'fan.liste2']);
  const third = await followersOf(viewer, star, `?limit=2&cursor=${second.next_cursor}`);
  assert.deepEqual(third.items.map((x) => x.handle), ['fan.liste1']);
  assert.equal(third.next_cursor, null);
  const all = await followersOf(viewer, star);
  assert.deepEqual(all.items.map((x) => [x.handle, x.following]), [
    ['fan.liste5', false], ['fan.liste4', false], ['fan.liste3', false], ['fan.liste2', true], ['fan.liste1', false],
  ], 'following dice se chi chiede segue quella persona');
  assert.equal((await w.call('GET', '/v1/users/star.liste/followers?limit=0', null, viewer.token)).body.error, 'invalid_limit');
  assert.equal((await w.call('GET', '/v1/users/star.liste/followers?cursor=zzz', null, viewer.token)).body.error, 'invalid_cursor');

  // Chi segue la fan 1: la sua lista «following» ha lui; il conto di chi la guarda è giusto.
  assert.deepEqual((await followingOf(viewer, fans[0])).items.map((x) => x.handle), ['star.liste']);
  assert.deepEqual((await followingOf(viewer, viewer)).items.map((x) => x.handle), ['fan.liste2']);
  assert.equal((await profile(viewer, star)).followers, 5);
});

test('chi può seguirmi: «nobody» chiude ai nuovi, chi già segue resta', async () => {
  const anna = await w.account('anna.chiusa');
  const bruno = await w.account('bruno.gia');
  const carla = await w.account('carla.nuova');
  await follow(bruno, anna);

  assert.equal((await setPrivacy(anna, { follow_policy: 'nobody' })).body.user.privacy.follow_policy, 'nobody');
  const refused = await follow(carla, anna);
  assert.equal(refused.status, 403);
  assert.equal(refused.body.error, 'follows_closed');
  assert.equal((await profile(carla, anna)).follow.can_follow, false);
  assert.equal((await follow(bruno, anna)).status, 204, 'chi già segue: nessun errore');
  assert.equal((await profile(carla, anna)).followers, 1);
  assert.equal((await followNotifications(anna)).length, 1);

  assert.equal((await setPrivacy(anna, { follow_policy: 'everyone' })).body.user.privacy.follow_policy, 'everyone');
  assert.equal((await follow(carla, anna)).status, 204);
  assert.equal((await setPrivacy(anna, { follow_policy: 'tutti' })).body.error, 'invalid_follow_policy');
});

test('numeri nascosti: gli altri non vedono né numeri né liste, io sì', async () => {
  const anna = await w.account('anna.riservata');
  const bruno = await w.account('bruno.curioso');
  await follow(bruno, anna);
  await follow(anna, bruno);

  assert.equal((await setPrivacy(anna, { show_follow_counts: false })).body.user.privacy.show_follow_counts, false);
  const seen = await profile(bruno, anna);
  assert.equal(seen.followers, null);
  assert.equal(seen.following, null);
  assert.equal(seen.follow.following, true, 'ma quello che riguarda chi guarda resta');
  assert.deepEqual((await followersOf(bruno, anna)).items, []);
  assert.deepEqual((await followingOf(bruno, anna)).items, []);
  const own = await profile(anna, anna);
  assert.equal(own.followers, 1);
  assert.deepEqual((await followersOf(anna, anna)).items.map((x) => x.handle), ['bruno.curioso']);
  assert.deepEqual((await followingOf(anna, anna)).items.map((x) => x.handle), ['bruno.curioso']);
  await setPrivacy(anna, { show_follow_counts: true });
  assert.equal((await profile(bruno, anna)).followers, 1);
  assert.equal((await setPrivacy(anna, { show_follow_counts: 'no' })).body.error, 'invalid_show_follow_counts');
});

test('togliere un follower: sparisce dalla lista, i numeri tornano giusti, e la sua notifica con lui', async () => {
  const anna = await w.account('anna.toglie');
  const bruno = await w.account('bruno.tolto');
  await follow(bruno, anna);
  assert.equal((await followNotifications(anna)).length, 1);
  assert.equal((await w.call('DELETE', `/v1/me/followers/${bruno.id}`, null, anna.token)).status, 204);
  assert.equal((await w.call('DELETE', `/v1/me/followers/${bruno.id}`, null, anna.token)).status, 204, 'una seconda volta non fa niente');
  assert.deepEqual((await followersOf(anna, anna)).items, []);
  assert.equal((await counters(anna)).followers, 0);
  assert.equal((await counters(bruno)).following, 0);
  assert.deepEqual(await followNotifications(anna), []);
  // Poi può seguire di nuovo: non lo ha bloccato.
  assert.equal((await follow(bruno, anna)).status, 204);
  assert.equal((await w.call('DELETE', `/v1/me/followers/${bruno.id}`, null, null)).status, 401);
});

test('la notifica «follow»: una sola finché non si legge, col conto e l’ultimo che ha seguito', async () => {
  const anna = await w.account('anna.notifica');
  const fans = [];
  for (const n of [1, 2, 3]) fans.push(await w.account(`fan.notifica${n}`));
  await follow(fans[0], anna);
  let list = await followNotifications(anna);
  assert.equal(list.length, 1);
  assert.equal(list[0].from.handle, 'fan.notifica1');
  assert.deepEqual(Object.keys(list[0]).sort(), ['created_at', 'data', 'from', 'id', 'kind', 'read']);
  assert.equal(list[0].data.count, 1);
  assert.equal(list[0].read, false);

  await follow(fans[1], anna);
  await follow(fans[2], anna);
  list = await followNotifications(anna);
  assert.equal(list.length, 1, 'tre «segui» sono una notifica sola');
  assert.equal(list[0].data.count, 3);
  assert.equal(list[0].from.handle, 'fan.notifica3');
  assert.equal((await notificationsOf(anna)).unread, 1);
  assert.equal((await counters(anna)).unread_notifications, 1);
  const id = list[0].id;

  // Chi smette prima che si legga esce dal conto; se era l'ultimo, l'ultimo diventa quello di prima.
  await unfollow(fans[2], anna);
  list = await followNotifications(anna);
  assert.equal(list[0].id, id);
  assert.equal(list[0].data.count, 2);
  assert.equal(list[0].from.handle, 'fan.notifica2');
  // Smettere e riprendere a seguire, anche cento volte, non gonfia niente.
  for (let i = 0; i < 4; i++) {
    await unfollow(fans[1], anna);
    await follow(fans[1], anna);
  }
  list = await followNotifications(anna);
  assert.equal(list.length, 1);
  assert.equal(list[0].data.count, 2);
  await unfollow(fans[0], anna);
  await unfollow(fans[1], anna);
  assert.deepEqual(await followNotifications(anna), [], 'senza nessuno la notifica non c’è più');

  // Letta, la prossima ne comincia una nuova; chi smette dopo la lettura non tocca quella già letta.
  await follow(fans[0], anna);
  await w.call('POST', '/v1/notifications/read', {}, anna.token);
  assert.equal((await followNotifications(anna))[0].read, true);
  await follow(fans[1], anna);
  list = await followNotifications(anna);
  assert.equal(list.length, 2);
  assert.deepEqual(list.map((n) => [n.read, n.data.count, n.from.handle]), [[false, 1, 'fan.notifica2'], [true, 1, 'fan.notifica1']]);
  await unfollow(fans[0], anna);
  assert.equal((await followNotifications(anna)).length, 2, 'quella letta resta com’era');
  assert.equal((await followNotifications(anna)).find((n) => n.read).data.count, 1);
});

test('blocco: via i «segui» in tutti e due i versi, i numeri tornano giusti, e non si può più seguire', async () => {
  const anna = await w.account('anna.blocca');
  const bruno = await w.account('bruno.bloccato');
  const carla = await w.account('carla.resta');
  await follow(anna, bruno);
  await follow(bruno, anna);
  await follow(carla, anna);
  await follow(anna, carla);
  assert.deepEqual([(await counters(anna)).followers, (await counters(anna)).following], [2, 2]);

  assert.equal((await w.call('POST', '/v1/blocks', { user_id: bruno.id }, anna.token)).status, 204);
  assert.deepEqual([(await counters(anna)).followers, (await counters(anna)).following], [1, 1], 'resta solo Carla');
  assert.deepEqual([(await counters(bruno)).followers, (await counters(bruno)).following], [0, 0]);
  assert.deepEqual((await followersOf(anna, anna)).items.map((x) => x.handle), ['carla.resta']);
  assert.equal((await follow(bruno, anna)).status, 404);
  assert.equal((await follow(anna, bruno)).status, 404);
  assert.equal((await w.call('GET', '/v1/users/anna.blocca/followers', null, bruno.token)).status, 404);
  assert.equal((await w.call('GET', '/v1/users/bruno.bloccato/following', null, anna.token)).status, 404);
  // Chi guarda l'elenco di Carla non vede chi ha bloccato.
  await follow(bruno, carla);
  assert.deepEqual((await followersOf(anna, carla)).items.map((x) => x.handle), ['anna.blocca'], 'Bruno non compare ad Anna');
  assert.deepEqual((await followersOf(bruno, carla)).items.map((x) => x.handle), ['bruno.bloccato'], 'e Anna non compare a Bruno');
});

test('limiti: un tetto a chi si segue, uno ai nuovi «segui» del giorno, e il limitatore per account', async () => {
  const anna = await w.account('anna.tetti');
  const bruno = await w.account('bruno.tetti');
  const carla = await w.account('carla.tetti');
  await w.db.prepare('UPDATE users SET following_count = 1000 WHERE id = ?1').bind(anna.id).run();
  const full = await follow(anna, bruno);
  assert.equal(full.status, 409);
  assert.equal(full.body.error, 'following_full');
  await w.db.prepare('UPDATE users SET following_count = 999 WHERE id = ?1').bind(anna.id).run();
  assert.equal((await follow(anna, bruno)).status, 204, 'a 999 si può ancora');

  const T = Date.UTC(2031, 2, 10, 12);
  await w.db.prepare('INSERT INTO rate_limits (key, count, reset_at) VALUES (?1, 200, ?2)').bind(`follows:${carla.id}`, T + 3_600_000).run();
  const capped = await w.call('PUT', '/v1/users/anna.tetti/follow', null, carla.token, at(T));
  assert.equal(capped.status, 429);
  assert.equal(capped.body.error, 'rate_limited');
  assert.equal((await profile(bruno, anna)).followers, 0, 'e non è stato scritto niente');
  assert.equal((await w.call('PUT', '/v1/users/anna.tetti/follow', null, carla.token, at(T + 3_700_000))).status, 204, 'il giorno dopo di nuovo');

  // Il limitatore per account: dopo 4 richieste in un minuto, 429 anche per smettere.
  const dana = await limited.account('dana.limite');
  const others = [];
  for (let i = 0; i < 3; i++) others.push(await limited.account(`altra.limite${i}`));
  for (const o of others.slice(0, 2)) assert.equal((await follow(dana, o, limited)).status, 204);
  assert.equal((await follow(dana, others[2], limited)).status, 204);
  assert.equal((await unfollow(dana, others[2], limited)).status, 204);
  const slowed = await follow(dana, others[2], limited);
  assert.equal(slowed.status, 429);
  assert.equal(slowed.body.error, 'rate_limited');
});

test('quanto costa: «segui» scrive la riga, i due numeri e la notifica; ripetere non scrive niente', async () => {
  const anna = await w.account('anna.costa');
  const bruno = await w.account('bruno.costa');
  const rows = async () => ({
    follows: (await w.db.prepare('SELECT count(*) AS n FROM follows').first()).n,
    notifications: (await w.db.prepare("SELECT count(*) AS n FROM notifications WHERE kind = 'follow'").first()).n,
  });
  const before = await rows();
  await follow(anna, bruno);
  await follow(anna, bruno);
  await follow(anna, bruno);
  const after = await rows();
  assert.equal(after.follows - before.follows, 1);
  assert.equal(after.notifications - before.notifications, 1);
});
