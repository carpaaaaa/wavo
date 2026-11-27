// Tempo di ascolto: lo accredita il server a ogni PUT /v1/me/presence, mai il client. I conti: al massimo 90
// secondi per chiamata, un orologio solo per account, niente dopo una pausa, anche con la condivisione spenta
// (ma senza salvare il brano). Poi il tetto del giorno per la classifica, le serie di giorni, i traguardi.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, track, at } from './worker.mjs';
import { dailyCapSeconds } from '../src/stats.js';
import { dayOf, seasonOf, seasonBounds, previousDay, requestNow } from '../src/clock.js';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

// Un mezzogiorno qualunque, lontano dalla fine del mese.
const T0 = Date.UTC(2031, 2, 10, 12, 0, 0);
const S = 1000;
const beat = (who, t, playing = true, extra = {}) => w.call('PUT', '/v1/me/presence', { track: track(1), playing, ...extra }, who.token, at(t));
const stats = async (who, t) => (await w.call('GET', '/v1/me/stats', null, who.token, at(t))).body;
const total = async (who, t = T0) => (await stats(who, t)).total_seconds;
const row = (table, who) => w.db.prepare(`SELECT * FROM ${table} WHERE user_id = ?1`).bind(who.id).first();

test('le date: giorni e stagioni in UTC', () => {
  assert.equal(dayOf(Date.UTC(2031, 0, 31, 23, 59, 59)), '2031-01-31');
  assert.equal(seasonOf(Date.UTC(2031, 0, 31, 23, 59, 59, 999)), '2031-01');
  assert.equal(seasonOf(Date.UTC(2031, 1, 1, 0, 0, 0)), '2031-02');
  assert.equal(previousDay('2031-03-01'), '2031-02-28');
  assert.deepEqual(seasonBounds('2031-12'), { starts_at: Date.UTC(2031, 11, 1), ends_at: Date.UTC(2032, 0, 1) });
  // L'ora di una richiesta si sposta solo con la variabile dei test accesa.
  const request = new Request('https://x.test', { headers: { 'x-test-now': '12345' } });
  assert.equal(requestNow(request, { TEST_CLOCK: '1' }), 12345);
  assert.ok(requestNow(request, {}) > 1_700_000_000_000);
  assert.ok(requestNow(request, { TEST_CLOCK: 'true' }) > 1_700_000_000_000);
});

test('senza TEST_CLOCK l’intestazione X-Test-Now non sposta niente', async () => {
  const real = await startWorker({ bindings: { TEST_CLOCK: undefined } });
  try {
    const anna = await real.account('ora.vera');
    const res = await real.call('GET', '/v1/me/stats', null, anna.token, at(T0));
    assert.equal(res.body.season.id, seasonOf(Date.now()));
    assert.equal(res.body.days.at(-1).day, dayOf(Date.now()));
  } finally {
    await real.dispose();
  }
});

test('il tempo fra due chiamate conta se la prima diceva che stava suonando', async () => {
  const anna = await w.account('anna');
  assert.equal(await total(anna), 0);
  await beat(anna, T0);
  assert.equal(await total(anna), 0, 'la prima chiamata apre solo l’orologio');
  await beat(anna, T0 + 30 * S);
  assert.equal(await total(anna), 30);
  await beat(anna, T0 + 60 * S);
  await beat(anna, T0 + 95 * S);
  assert.equal(await total(anna), 95);

  const s = await stats(anna, T0 + 100 * S);
  assert.deepEqual(Object.keys(s).sort(), ['best_streak_days', 'days', 'rooms_hosted', 'season', 'streak_days', 'top_playlist_followers', 'total_seconds']);
  assert.deepEqual([s.rooms_hosted, s.top_playlist_followers], [0, 0], 'a zero per chi non ha ancora niente');
  assert.deepEqual(s.season, { id: '2031-03', seconds: 95, counted_seconds: 95, rank: 1 });
  assert.equal(s.days.length, 30);
  assert.deepEqual(s.days.at(-1), { day: '2031-03-10', seconds: 95 });
  assert.deepEqual(s.days[0], { day: '2031-02-09', seconds: 0 }, 'trenta giorni, dal più vecchio, anche quelli a zero');
  assert.equal((await row('listen_days', anna)).seconds, 95);
});

test('al massimo 90 secondi per chiamata: chi smette di chiamare smette di contare', async () => {
  const anna = await w.account('lontana');
  await beat(anna, T0);
  await beat(anna, T0 + 90 * S);
  assert.equal(await total(anna), 90, '90 secondi esatti passano interi');
  await beat(anna, T0 + 90 * S + 91 * S);
  assert.equal(await total(anna), 180, '91 secondi valgono 90');
  // Il computer va a dormire con la musica «accesa» e si risveglia 8 ore dopo: 90 secondi, non 8 ore.
  await beat(anna, T0 + 9 * 3600 * S);
  assert.equal(await total(anna), 270);
  // Un orologio che torna indietro non toglie niente.
  await beat(anna, T0);
  assert.equal(await total(anna), 270);
});

test('dopo playing: false non si conta niente finché non riparte', async () => {
  const anna = await w.account('in.pausa');
  await beat(anna, T0);
  await beat(anna, T0 + 20 * S, false);
  assert.equal(await total(anna), 20, 'fino alla pausa sì');
  await beat(anna, T0 + 80 * S, false);
  await beat(anna, T0 + 140 * S, true);
  assert.equal(await total(anna), 20, 'in pausa il tempo non scorre');
  await beat(anna, T0 + 170 * S);
  assert.equal(await total(anna), 50, 'ripartito, conta di nuovo');

  // DELETE (smetto di condividere) conta fino a lì e ferma l'orologio.
  await w.call('DELETE', '/v1/me/presence', null, anna.token, at(T0 + 180 * S));
  assert.equal(await total(anna), 60);
  await beat(anna, T0 + 240 * S);
  assert.equal(await total(anna), 60);
});

test('un orologio solo per account: due dispositivi insieme non contano doppio', async () => {
  const anna = await w.account('due.dispositivi');
  const second = (await w.call('POST', '/v1/auth/login', { login: 'due.dispositivi', password: 'password-lunga' })).body.session_token;
  const other = { token: second };
  // Mac e telefono chiamano tutti e due ogni 30 secondi, sfalsati di 15: passano 2 minuti veri.
  await beat(anna, T0);
  for (let t = 15; t <= 120; t += 15) await beat(t % 30 === 0 ? anna : other, T0 + t * S);
  assert.equal(await total(anna), 120, 'due minuti veri, non quattro');

  // Anche se arrivano nello stesso istante: il tempo fra due chiamate si conta una volta.
  await Promise.all([beat(anna, T0 + 150 * S), beat(other, T0 + 150 * S), beat(anna, T0 + 150 * S)]);
  assert.equal(await total(anna), 150);
});

test('i millisecondi non si perdono: tanti intervalli da 30,4 secondi fanno il totale giusto', async () => {
  const anna = await w.account('precisa');
  for (let i = 0; i <= 10; i++) await beat(anna, T0 + i * 30_400);
  assert.equal(await total(anna), 304, '10 × 30,4 s = 304 s, non 300');
});

test('con la condivisione spenta, o in sessione privata, il tempo si conta ma il brano non si salva', async () => {
  const anna = await w.account('riservata');
  const bruno = await w.account('amico.riservata');
  await w.befriend(anna, bruno);
  await w.call('PATCH', '/v1/me', { privacy: { share_listening: 'off' } }, anna.token);
  assert.deepEqual((await beat(anna, T0)).body, { shared: false, presence_seconds: 30 });
  assert.deepEqual((await beat(anna, T0 + 30 * S)).body, { shared: false, presence_seconds: 30 });
  assert.equal(await total(anna), 30, 'il tempo c’è');
  assert.equal(await w.db.prepare('SELECT 1 AS x FROM presence WHERE user_id = ?1').bind(anna.id).first(), null, 'il brano no');
  assert.deepEqual((await w.call('GET', '/v1/friends/activity', null, bruno.token, at(T0 + 31 * S))).body.items, []);
  // Nelle tabelle del tempo non c'è traccia di cosa ascoltava.
  for (const table of ['user_stats', 'listen_days', 'listen_seasons']) {
    assert.ok(!JSON.stringify(await row(table, anna)).includes('Brano'), table);
  }

  const carla = await w.account('in.privato');
  await w.call('PATCH', '/v1/me', { privacy: { private_until: T0 + 3600 * S } }, carla.token, at(T0));
  await beat(carla, T0);
  assert.deepEqual((await beat(carla, T0 + 45 * S)).body, { shared: false, presence_seconds: 30 });
  assert.equal(await total(carla), 45);
  assert.equal(await w.db.prepare('SELECT 1 AS x FROM presence WHERE user_id = ?1').bind(carla.id).first(), null);
});

test('tetto del giorno: in classifica contano al massimo 12 ore al giorno, il totale vero continua', async () => {
  assert.equal(dailyCapSeconds({}), 12 * 3600);
  assert.equal(dailyCapSeconds({ LEADERBOARD_DAILY_CAP_HOURS: '8' }), 8 * 3600);
  assert.equal(dailyCapSeconds({ LEADERBOARD_DAILY_CAP_HOURS: '0' }), 12 * 3600);
  assert.equal(dailyCapSeconds({ LEADERBOARD_DAILY_CAP_HOURS: 'tante' }), 12 * 3600);

  // Qui il tetto è di 3 minuti al giorno (0,05 ore), per vederlo con poche chiamate.
  const capped = await startWorker({ bindings: { LEADERBOARD_DAILY_CAP_HOURS: '0.05' } });
  try {
    const anna = await capped.account('tutto.il.giorno');
    const call = (t) => capped.call('PUT', '/v1/me/presence', { track: track(1), playing: true }, anna.token, at(t));
    const read = async (t) => (await capped.call('GET', '/v1/me/stats', null, anna.token, at(t))).body;
    await call(T0);
    for (let i = 1; i <= 4; i++) await call(T0 + i * 60 * S);
    let s = await read(T0 + 5 * 60 * S);
    assert.equal(s.total_seconds, 240);
    assert.deepEqual([s.season.seconds, s.season.counted_seconds], [240, 180], 'oltre i 3 minuti il giorno non conta più');
    const reached = (await capped.db.prepare('SELECT reached_at FROM listen_seasons WHERE user_id = ?1').bind(anna.id).first()).reached_at;
    assert.equal(reached, T0 + 3 * 60 * S, 'reached_at è quando i secondi contati hanno smesso di crescere');
    await call(T0 + 5 * 60 * S);
    assert.equal((await read(T0 + 6 * 60 * S)).season.counted_seconds, 180);
    await capped.call('PUT', '/v1/me/presence', { track: track(1), playing: false }, anna.token, at(T0 + 6 * 60 * S));

    // Un accredito a cavallo del tetto conta solo per la parte che ci sta.
    const bruno = await capped.account('a.cavallo');
    const callB = (t) => capped.call('PUT', '/v1/me/presence', { track: track(1), playing: true }, bruno.token, at(t));
    await callB(T0);
    await callB(T0 + 80 * S);
    await callB(T0 + 160 * S);
    await callB(T0 + 240 * S);
    const b = (await capped.call('GET', '/v1/me/stats', null, bruno.token, at(T0 + 241 * S))).body;
    assert.deepEqual([b.season.seconds, b.season.counted_seconds], [240, 180]);

    // Il giorno dopo il tetto riparte.
    const tomorrow = T0 + 86_400 * S;
    await call(tomorrow);
    await call(tomorrow + 60 * S);
    s = await read(tomorrow + 61 * S);
    assert.deepEqual([s.season.seconds, s.season.counted_seconds], [420, 240], 'ieri 360 veri e 180 contati, oggi 60 e 60');
    assert.equal(s.total_seconds, 420);
  } finally {
    await capped.dispose();
  }
});

test('serie di giorni: di fila con almeno 10 minuti; un giorno saltato la azzera, il record resta', async () => {
  const anna = await w.account('costante');
  const DAY = 86_400 * S;
  // Ascolta `minutes` minuti a partire da `start`, con una chiamata al minuto.
  const listen = async (start, minutes) => {
    for (let i = 0; i <= minutes; i++) await beat(anna, start + i * 60 * S);
    await beat(anna, start + minutes * 60 * S + S, false);
  };
  const streak = async (t) => {
    const s = await stats(anna, t);
    return [s.streak_days, s.best_streak_days];
  };

  await listen(T0, 9);
  assert.deepEqual(await streak(T0 + 3600 * S), [0, 0], '9 minuti non bastano');
  await listen(T0 + 3600 * S, 1);
  assert.deepEqual(await streak(T0 + 2 * 3600 * S), [1, 1], 'arrivata a 10 minuti nel giorno: uno');
  await listen(T0 + 3 * 3600 * S, 15);
  assert.deepEqual(await streak(T0 + 4 * 3600 * S), [1, 1], 'lo stesso giorno non conta due volte');

  await listen(T0 + DAY, 10);
  await listen(T0 + 2 * DAY, 10);
  assert.deepEqual(await streak(T0 + 2 * DAY + 3600 * S), [3, 3]);
  // Il giorno dopo, prima di aver ascoltato, la serie è ancora viva.
  assert.deepEqual(await streak(T0 + 3 * DAY), [3, 3]);
  // Salta un giorno intero: la serie è rotta, il record resta.
  assert.deepEqual(await streak(T0 + 4 * DAY), [0, 3]);
  await listen(T0 + 4 * DAY, 10);
  assert.deepEqual(await streak(T0 + 4 * DAY + 3600 * S), [1, 3], 'riparte da uno');
  assert.deepEqual((await w.call('GET', '/v1/me', null, anna.token)).body.user.badges, [], 'nessun traguardo ancora');
});

test('traguardi dei giorni di fila: 7, 30 e 100, una volta ciascuno', async () => {
  const anna = await w.account('instancabile');
  const DAY = 86_400 * S;
  const badgeIds = async () => (await w.call('GET', '/v1/me', null, anna.token)).body.user.badges.map((b) => b.id);
  // Porta la serie a `days` giorni fino a ieri, poi fa arrivare oggi a 10 minuti con due chiamate.
  const reach = async (days, today) => {
    await w.db
      .prepare('UPDATE user_stats SET streak_days = ?2, best_streak_days = ?2, streak_day = ?3, playing = 0 WHERE user_id = ?1')
      .bind(anna.id, days - 1, dayOf(today - DAY))
      .run();
    await w.db.prepare('INSERT OR REPLACE INTO listen_days (user_id, day, seconds) VALUES (?1, ?2, 570)').bind(anna.id, dayOf(today)).run();
    await beat(anna, today);
    await beat(anna, today + 30 * S);
    await beat(anna, today + 31 * S, false);
  };
  await beat(anna, T0);
  await reach(6, T0 + DAY);
  assert.deepEqual(await badgeIds(), [], 'sei giorni: niente');
  await reach(7, T0 + 2 * DAY);
  assert.deepEqual(await badgeIds(), ['streak_7']);
  await reach(30, T0 + 3 * DAY);
  assert.deepEqual(await badgeIds(), ['streak_30', 'streak_7']);
  await reach(100, T0 + 4 * DAY);
  assert.deepEqual(await badgeIds(), ['streak_100', 'streak_30', 'streak_7']);
  await reach(101, T0 + 5 * DAY);
  const notes = (await w.call('GET', '/v1/notifications', null, anna.token)).body.items.filter((n) => n.kind === 'badge');
  assert.deepEqual(notes.map((n) => n.data.badge_id).sort(), ['streak_100', 'streak_30', 'streak_7'], 'una notifica per traguardo, non per giorno');
  assert.equal((await stats(anna, T0 + 5 * DAY + 60 * S)).best_streak_days, 101);
});

test('traguardi dei minuti: 1.000, 10.000 e 100.000, quando il totale passa la soglia', async () => {
  const anna = await w.account('maratoneta');
  const badgeIds = async () => (await w.call('GET', '/v1/me', null, anna.token)).body.user.badges.map((b) => b.id);
  // Porta il totale a 20 secondi dalla soglia, poi ascolta 30 secondi.
  const cross = async (minutes, t) => {
    await beat(anna, t, false);
    await w.db.prepare('UPDATE user_stats SET total_seconds = ?2 WHERE user_id = ?1').bind(anna.id, minutes * 60 - 20).run();
    await beat(anna, t + S);
    assert.deepEqual((await badgeIds()).filter((id) => id === `minutes_${minutes / 1000}k`), [], 'a 20 secondi dalla soglia non ancora');
    await beat(anna, t + 31 * S);
  };
  await cross(1_000, T0);
  assert.deepEqual(await badgeIds(), ['minutes_1k']);
  await cross(10_000, T0 + 100 * S);
  assert.deepEqual(await badgeIds(), ['minutes_10k', 'minutes_1k']);
  await cross(100_000, T0 + 200 * S);
  assert.deepEqual(await badgeIds(), ['minutes_100k', 'minutes_10k', 'minutes_1k']);
  await beat(anna, T0 + 260 * S);
  const notes = (await w.call('GET', '/v1/notifications', null, anna.token)).body.items.filter((n) => n.kind === 'badge');
  assert.equal(notes.length, 3);
  assert.equal(await total(anna), 100_000 * 60 - 20 + 30 + 29);
});

test('statistiche pubbliche: ore totali e posizione, solo per chi sta in classifica; 404 fra bloccati', async () => {
  const anna = await w.account('in.vista');
  const bruno = await w.account('guarda.numeri');
  await beat(anna, T0);
  await beat(anna, T0 + 60 * S);
  await w.db.prepare('UPDATE user_stats SET total_seconds = ?2 WHERE user_id = ?1').bind(anna.id, 3 * 3600 + 1800).run();
  const seen = await w.call('GET', '/v1/users/in.vista/stats', null, bruno.token, at(T0 + 61 * S));
  assert.equal(seen.status, 200);
  assert.deepEqual(Object.keys(seen.body).sort(), ['season', 'total_hours']);
  assert.equal(seen.body.total_hours, 3, 'ore intere');
  assert.equal(seen.body.season.id, '2031-03');
  assert.ok(Number.isInteger(seen.body.season.rank));

  // Fuori dalla classifica: nessun numero per gli altri, i propri sì.
  await w.call('PATCH', '/v1/me', { privacy: { leaderboard: false } }, anna.token);
  assert.deepEqual((await w.call('GET', '/v1/users/in.vista/stats', null, bruno.token, at(T0 + 61 * S))).body, { total_hours: null, season: { id: '2031-03', rank: null } });
  const own = await stats(anna, T0 + 61 * S);
  assert.equal(own.total_seconds, 3 * 3600 + 1800);
  assert.equal(own.season.seconds, 60);
  assert.equal(own.season.rank, null, 'senza posizione, ma i numeri suoi ci sono');

  await w.call('POST', '/v1/blocks', { user_id: bruno.id }, anna.token);
  assert.equal((await w.call('GET', '/v1/users/in.vista/stats', null, bruno.token)).status, 404);
  assert.equal((await w.call('GET', '/v1/users/nessuno.qui/stats', null, bruno.token)).status, 404);
  assert.equal((await w.call('GET', '/v1/me/stats', null, null)).status, 401);
});
