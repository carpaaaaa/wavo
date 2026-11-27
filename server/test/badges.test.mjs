// Badge: il catalogo, i primi iscritti, quelli dati a mano dagli amministratori, quelli in evidenza e quelli che
// arrivano da soli quando succede il fatto (libreria importata, playlist seguita da 10, 10 stanze ospitate).
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, from, freshIp, track, PASSWORD } from './worker.mjs';
import { BADGES, badgeInfo, earlySupporters } from '../src/badges.js';
import { isAdmin } from '../src/admin.js';

let w;
const ADMIN = 'capo@example.com';
before(async () => { w = await startWorker({ bindings: { ADMIN_ACCOUNTS: ` ${ADMIN.toUpperCase()} , un-altro-id` } }); });
after(async () => { await w?.dispose(); });

const badgesOf = async (who) => (await w.call('GET', '/v1/me', null, who.token)).body.user.badges;
const ids = (list) => list.map((b) => b.id);
const badgeNotes = async (who) => (await w.call('GET', '/v1/notifications', null, who.token)).body.items.filter((n) => n.kind === 'badge');
const grant = (who, handle, badge, extra = {}) => w.call('POST', '/v1/admin/badges', { handle, badge, ...extra }, who.token);
const revoke = (who, handle, badge) => w.call('DELETE', '/v1/admin/badges', { handle, badge }, who.token);

test('il catalogo: ogni badge ha id, tipo, ordine e dice se si può avere più volte; niente nomi né descrizioni', () => {
  const expected = ['founder', 'founder_friend', 'contributor', 'member', 'supporter', 'early_supporter', 'season_champion', 'season_podium', 'season_top10',
    'minutes_100k', 'minutes_10k', 'minutes_1k', 'streak_100', 'streak_30', 'streak_7', 'curator_1k', 'curator_100', 'curator', 'host', 'mover'];
  assert.deepEqual(BADGES.map((b) => b.id), expected);
  for (const badge of BADGES) {
    assert.deepEqual(Object.keys(badge).sort(), ['id', 'kind', 'order', 'repeatable']);
    assert.ok(['manual', 'support', 'early', 'season', 'milestone'].includes(badge.kind));
  }
  const orders = BADGES.map((b) => b.order);
  assert.deepEqual(orders, [...orders].sort((a, b) => a - b), 'in ordine, dal più raro');
  assert.equal(new Set(orders).size, orders.length);
  assert.deepEqual(BADGES.filter((b) => b.repeatable).map((b) => b.id), ['season_champion', 'season_podium', 'season_top10']);
  assert.equal(badgeInfo('founder').kind, 'manual');
  assert.equal(badgeInfo('inventato'), null);
  assert.equal(earlySupporters({}), 100);
  assert.equal(earlySupporters({ EARLY_SUPPORTERS: '3' }), 3);
  assert.equal(earlySupporters({ EARLY_SUPPORTERS: 'tanti' }), 100);
});

test('early_supporter: ai primi che confermano l’email, fino al numero giusto e non oltre', async () => {
  const few = await startWorker({ bindings: { EARLY_SUPPORTERS: '3' } });
  try {
    const people = [];
    for (let i = 1; i <= 4; i++) people.push(await few.account(`iscritto${i}`));
    const has = async (who) => (await few.call('GET', '/v1/me', null, who.token)).body.user.badges;
    for (const early of people.slice(0, 3)) {
      const list = await has(early);
      assert.deepEqual(ids(list), ['early_supporter']);
      assert.deepEqual(Object.keys(list[0]).sort(), ['awarded_at', 'id']);
    }
    // Il terzo lo riceve, il quarto no.
    assert.deepEqual(await has(people[3]), []);
    // È già nella risposta della verifica, e arriva una notifica.
    assert.deepEqual(ids(people[0].user.badges), ['early_supporter']);
    const notes = (await few.call('GET', '/v1/notifications', null, people[0].token)).body.items;
    assert.equal(notes.length, 1);
    assert.equal(notes[0].kind, 'badge');
    assert.deepEqual(notes[0].data, { badge_id: 'early_supporter' });
    assert.equal(notes[0].from, null);
    assert.equal((await few.call('GET', '/v1/notifications', null, people[3].token)).body.items.length, 0);
    // Si vede anche nel profilo pubblico.
    assert.deepEqual(ids((await few.call('GET', '/v1/users/iscritto1', null, people[3].token)).body.user.badges), ['early_supporter']);

    // Chi elimina l'account non libera il posto: conta l'ordine di arrivo.
    await few.call('DELETE', '/v1/me', { password: PASSWORD }, people[0].token);
    assert.deepEqual(await has(await few.account('iscritto5')), []);
    // Chi si registra e non conferma non occupa un posto.
    assert.equal((await few.db.prepare("SELECT value FROM counters WHERE key = 'verified_accounts'").first()).value, 5);
  } finally {
    await few.dispose();
  }
});

test('early_supporter: tante verifiche insieme, e i posti sono esattamente quelli', async () => {
  const few = await startWorker({ bindings: { EARLY_SUPPORTERS: '2' } });
  try {
    const emails = Array.from({ length: 6 }, (_, i) => `insieme${i}@example.com`);
    for (const [i, email] of emails.entries()) {
      await few.call('POST', '/v1/auth/signup', { email, password: PASSWORD, handle: `insieme${i}` }, null, from(freshIp()));
    }
    const done = await Promise.all(emails.map((email) => few.call('POST', '/v1/auth/verify', { email, code: few.codeFor(email) }, null, from(freshIp()))));
    assert.ok(done.every((r) => r.status === 200));
    assert.equal(done.filter((r) => r.body.user.badges.length === 1).length, 2);
    assert.equal((await few.db.prepare("SELECT count(*) AS n FROM user_badges WHERE badge_id = 'early_supporter'").first()).n, 2);
    assert.equal((await few.db.prepare("SELECT count(*) AS n FROM notifications WHERE kind = 'badge'").first()).n, 2);
  } finally {
    await few.dispose();
  }
});

test('con EARLY_SUPPORTERS a zero nessuno lo riceve; di base sono 100', async () => {
  const anna = await w.account('tardiva');
  assert.deepEqual(await badgesOf(anna), []);
});

test('amministratori: danno e tolgono founder, founder_friend e contributor; gli altri ricevono 403', async () => {
  const boss = await w.account('capo', { email: ADMIN });
  const anna = await w.account('premiata');
  const bruno = await w.account('qualunque');

  const given = await grant(boss, '@Premiata', 'founder');
  assert.equal(given.status, 201, given.text);
  assert.deepEqual(ids(given.body.badges), ['founder']);
  assert.equal((await grant(boss, 'premiata', 'founder')).status, 200, 'darlo due volte non lo raddoppia');
  await grant(boss, 'premiata', 'contributor');
  await grant(boss, 'premiata', 'founder_friend');
  assert.deepEqual(ids(await badgesOf(anna)), ['founder', 'founder_friend', 'contributor'], 'nell’ordine del catalogo');
  assert.equal((await badgeNotes(anna)).length, 3, 'una notifica per badge, non per tentativo');
  assert.deepEqual((await badgeNotes(anna)).map((n) => n.data.badge_id).sort(), ['contributor', 'founder', 'founder_friend']);

  // Chi non è amministratore: 403, per dare e per togliere, anche a se stesso.
  for (const who of [anna, bruno]) {
    const refused = await grant(who, 'qualunque', 'founder');
    assert.equal(refused.status, 403);
    assert.equal(refused.body.error, 'forbidden');
    assert.equal((await revoke(who, 'premiata', 'founder')).status, 403);
  }
  assert.equal((await w.call('POST', '/v1/admin/badges', { handle: 'premiata', badge: 'founder' }, null)).status, 401);
  assert.deepEqual(await badgesOf(bruno), []);

  // Solo i badge manuali (e quelli di sostegno): quelli che nascono dai fatti non si danno a mano.
  for (const badge of ['early_supporter', 'season_champion', 'season_podium', 'season_top10', 'minutes_1k', 'streak_7', 'curator', 'curator_100', 'curator_1k', 'host', 'mover', 'inventato', '', null]) {
    const refused = await grant(boss, 'premiata', badge);
    assert.equal(refused.status, 400, String(badge));
    assert.equal(refused.body.error, 'invalid_badge');
    assert.equal((await revoke(boss, 'premiata', badge)).status, 400);
  }
  assert.equal((await grant(boss, 'nessuno.qui', 'founder')).status, 404);

  // Tolto: sparisce dal profilo (e dalle notifiche); togliere quello che non ha è un 404.
  assert.equal((await revoke(boss, 'premiata', 'founder_friend')).status, 204);
  assert.deepEqual(ids(await badgesOf(anna)), ['founder', 'contributor']);
  assert.equal((await badgeNotes(anna)).length, 2);
  assert.equal((await revoke(boss, 'premiata', 'founder_friend')).status, 404);
});

test('amministratori: per id o per email (senza maiuscole), e nessuno se la variabile è vuota', async () => {
  const user = { id: 'id-del-capo', email: 'capo@example.com' };
  assert.equal(isAdmin({ ADMIN_ACCOUNTS: 'id-del-capo' }, user), true);
  assert.equal(isAdmin({ ADMIN_ACCOUNTS: 'altro, Capo@Example.com ' }, user), true);
  assert.equal(isAdmin({ ADMIN_ACCOUNTS: 'altro,ancora@example.com' }, user), false);
  assert.equal(isAdmin({ ADMIN_ACCOUNTS: '' }, user), false);
  assert.equal(isAdmin({}, user), false);
  assert.equal(isAdmin({ ADMIN_ACCOUNTS: ',,' }, { id: '', email: null }), false, 'una voce vuota non apre a chi non ha email');

  const none = await startWorker();
  try {
    const anna = await none.account('senza.capo');
    assert.equal((await none.call('POST', '/v1/admin/badges', { handle: 'senza.capo', badge: 'founder' }, anna.token)).status, 403);
  } finally {
    await none.dispose();
  }
});

test('featured_badges: fino a 6 fra quelli che si hanno, con la stagione per quelli di stagione', async () => {
  const anna = await w.account('vetrina');
  const give = (badge, season = '', rank = null) => w.db
    .prepare('INSERT INTO user_badges (user_id, badge_id, season, rank, awarded_at) VALUES (?1, ?2, ?3, ?4, ?5)')
    .bind(anna.id, badge, season, rank, Date.now())
    .run();
  await give('founder');
  await give('mover');
  await give('season_champion', '2031-01', 1);
  await give('season_champion', '2031-02', 1);
  await give('season_top10', '2031-03', 7);
  const patch = (featured_badges) => w.call('PATCH', '/v1/me', { featured_badges }, anna.token);

  const list = await badgesOf(anna);
  assert.deepEqual(list.map((b) => [b.id, b.season ?? null, b.rank ?? null]), [
    ['founder', null, null], ['season_champion', '2031-02', 1], ['season_champion', '2031-01', 1], ['season_top10', '2031-03', 7], ['mover', null, null],
  ], 'ordine del catalogo, poi dal più recente');

  const ok = await patch([{ id: 'season_champion', season: '2031-01' }, { id: 'mover' }, { id: 'founder' }]);
  assert.equal(ok.status, 200, ok.text);
  assert.deepEqual(ok.body.user.featured_badges, [{ id: 'season_champion', season: '2031-01' }, { id: 'mover' }, { id: 'founder' }], 'nell’ordine scelto');
  const bruno = await w.account('guarda.vetrina');
  assert.deepEqual((await w.call('GET', '/v1/users/vetrina', null, bruno.token)).body.user.featured_badges, ok.body.user.featured_badges);

  for (const bad of [
    [{ id: 'host' }], // non lo ha
    [{ id: 'season_champion' }], // di stagione senza stagione: non è quello che ha
    [{ id: 'season_champion', season: '2031-05' }],
    [{ id: 'founder', season: '2031-01' }],
    [{ id: 'founder' }, { id: 'founder' }],
    [{ id: 'season_champion', season: 'gennaio' }],
    ['founder'], [{}], 'founder', [{ id: 7 }],
    Array.from({ length: 7 }, () => ({ id: 'founder' })),
  ]) {
    const refused = await patch(bad);
    assert.equal(refused.status, 400, JSON.stringify(bad));
    assert.equal(refused.body.error, 'invalid_featured_badges');
  }
  assert.equal((await badgesOf(anna)).length, 5);
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.user.featured_badges.length, 3, 'un rifiuto non cambia niente');

  // Un badge tolto esce da solo da quelli in evidenza.
  await w.db.prepare("DELETE FROM user_badges WHERE user_id = ?1 AND badge_id = 'mover'").bind(anna.id).run();
  assert.deepEqual((await w.call('GET', '/v1/me', null, anna.token)).body.user.featured_badges, [{ id: 'season_champion', season: '2031-01' }, { id: 'founder' }]);
  assert.deepEqual((await patch([])).body.user.featured_badges, []);
});

test('mover: a chi importa una libreria, una volta sola', async () => {
  const anna = await w.account('trasloca');
  await w.call('POST', '/v1/library/import', {}, anna.token);
  assert.deepEqual(await badgesOf(anna), [], 'un import vuoto non vale');
  await w.call('PUT', `/v1/library/track/${encodeURIComponent(track(1).key)}`, track(1), anna.token);
  assert.deepEqual(await badgesOf(anna), [], 'un brano messo a mano non è un trasloco');

  await w.call('POST', '/v1/library/import', { tracks: [track(1), track(2)] }, anna.token);
  assert.deepEqual(ids(await badgesOf(anna)), ['mover']);
  await w.call('POST', '/v1/library/import', { tracks: [track(3)] }, anna.token);
  assert.deepEqual(ids(await badgesOf(anna)), ['mover']);
  const notes = await badgeNotes(anna);
  assert.equal(notes.length, 1, 'una notifica sola');
  assert.deepEqual(notes[0].data, { badge_id: 'mover' });
});

test('curator: quando una playlist pubblica arriva a 10 persone che la seguono', async () => {
  const anna = await w.account('curatrice');
  const p = (await w.call('POST', '/v1/playlists', { name: 'Seguita', visibility: 'public' }, anna.token)).body.playlist;
  const fans = [];
  for (let i = 0; i < 10; i++) fans.push(await w.account(`fan${i}`));
  for (const fan of fans.slice(0, 9)) assert.equal((await w.call('PUT', `/v1/playlists/${p.id}/follow`, null, fan.token)).status, 204);
  assert.deepEqual(await badgesOf(anna), [], 'a 9 non ancora');
  await w.call('PUT', `/v1/playlists/${p.id}/follow`, null, fans[0].token);
  assert.deepEqual(await badgesOf(anna), [], 'chi la segue già non conta due volte');
  await w.call('PUT', `/v1/playlists/${p.id}/follow`, null, fans[9].token);
  assert.deepEqual(ids(await badgesOf(anna)), ['curator']);
  // Non si toglie se poi qualcuno smette di seguirla.
  await w.call('DELETE', `/v1/playlists/${p.id}/follow`, null, fans[9].token);
  assert.deepEqual(ids(await badgesOf(anna)), ['curator']);
  assert.equal((await badgeNotes(anna)).length, 1);
  assert.deepEqual(await badgesOf(fans[0]), []);
});

test('curator_100 e curator_1k: lo stesso, a 100 e a 1.000 persone; ognuno una volta sola', async () => {
  const anna = await w.account('curatrice2');
  const p = (await w.call('POST', '/v1/playlists', { name: 'Famosa', visibility: 'public' }, anna.token)).body.playlist;
  const fans = [];
  for (let i = 0; i < 4; i++) fans.push(await w.account(`tifo${i}`));
  // chi la segue già, scritto direttamente: creare mille account vorrebbe dire aspettare minuti
  const finti = async (da, a) => {
    for (let i = da; i < a; i++) await w.db.prepare('INSERT INTO playlist_follows (playlist_id, user_id, created_at) VALUES (?1, ?2, 0)').bind(p.id, `finto${i}`).run();
  };
  await finti(0, 98);
  assert.equal((await w.call('PUT', `/v1/playlists/${p.id}/follow`, null, fans[0].token)).status, 204);
  assert.deepEqual(ids(await badgesOf(anna)), ['curator'], 'a 99 solo il primo livello');
  await w.call('PUT', `/v1/playlists/${p.id}/follow`, null, fans[1].token);
  assert.deepEqual(ids(await badgesOf(anna)), ['curator_100', 'curator'], 'a 100 il secondo, nell\'ordine del catalogo');
  await finti(98, 996);
  await w.call('PUT', `/v1/playlists/${p.id}/follow`, null, fans[2].token);
  assert.deepEqual(ids(await badgesOf(anna)), ['curator_100', 'curator'], 'a 999 non ancora');
  await w.call('PUT', `/v1/playlists/${p.id}/follow`, null, fans[3].token);
  assert.deepEqual(ids(await badgesOf(anna)), ['curator_1k', 'curator_100', 'curator']);
  assert.deepEqual((await badgeNotes(anna)).map((n) => n.data.badge_id).sort(), ['curator', 'curator_100', 'curator_1k'], 'una notifica per livello');
  // l'avanzamento nelle statistiche: le persone che seguono la playlist pubblica più seguita
  assert.equal((await w.call('GET', '/v1/me/stats', null, anna.token)).body.top_playlist_followers, 1000);
  await w.call('POST', '/v1/playlists', { name: 'Privata', visibility: 'private' }, anna.token);
  assert.equal((await w.call('GET', '/v1/me/stats', null, anna.token)).body.top_playlist_followers, 1000, 'le private non contano');
});

test('host: dieci stanze ospitate in cui sono entrate almeno 3 persone', async () => {
  const anna = await w.account('padrona.di.casa');
  const bruno = await w.account('ospite.uno');
  const carla = await w.account('ospite.due');
  const hosted = async () => (await w.db.prepare('SELECT rooms_hosted FROM user_stats WHERE user_id = ?1').bind(anna.id).first())?.rooms_hosted ?? 0;

  async function room(people) {
    const { code } = (await w.call('POST', '/v1/jams', {}, anna.token)).body;
    const sockets = [];
    for (const who of people) sockets.push(await w.socket(code, who.token));
    await sockets[0].state((s) => s.people.length === people.length);
    sockets[0].send({ t: 'end' });
    await sockets[0].next((m) => m.t === 'ended');
  }

  // Una stanza con due persone non conta.
  await room([anna, bruno]);
  assert.equal(await hosted(), 0);
  for (let i = 1; i <= 9; i++) {
    await room([anna, bruno, carla]);
    await w.until(async () => (await hosted()) === i);
  }
  assert.deepEqual(await badgesOf(anna), [], 'a nove non ancora');
  await room([anna, bruno, carla]);
  await w.until(async () => ids(await badgesOf(anna)).includes('host'));
  assert.equal(await hosted(), 10);
  assert.deepEqual(await badgesOf(bruno), [], 'vale per chi ospita, non per chi entra');
  assert.equal((await badgeNotes(anna)).length, 1);
});
