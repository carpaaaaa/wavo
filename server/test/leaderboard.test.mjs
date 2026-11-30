// Classifica e stagioni. Una stagione è un mese (UTC); vale il tempo contato; a parità sta davanti chi c'è arrivato
// prima. Non c'è un cron: una stagione finita si chiude alla prima richiesta dopo la fine del mese, una volta sola.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, track, at, PASSWORD } from './worker.mjs';

const HOUR = 3600;
// Un Worker per test: ogni test ha le sue stagioni.
const workers = [];
async function start(options) {
  const w = await startWorker(options);
  workers.push(w);
  return w;
}
after(async () => { for (const w of workers) await w.dispose(); });

const MARCH = Date.UTC(2031, 2, 15, 12, 0, 0);
const APRIL = Date.UTC(2031, 3, 1, 0, 0, 5);
const MAY = Date.UTC(2031, 4, 1, 0, 0, 5);

// Scrive direttamente i secondi di una stagione (come se li avesse accreditati il server durante il mese).
const seed = (w, who, season, seconds, reachedAt = 1000) => w.db
  .prepare('INSERT OR REPLACE INTO listen_seasons (season, user_id, seconds, counted_seconds, reached_at) VALUES (?1, ?2, ?3, ?3, ?4)')
  .bind(season, who.id, seconds, reachedAt)
  .run();
const board = async (w, who, t, query = '') => (await w.call('GET', `/v1/leaderboard${query}`, null, who.token, at(t))).body;
const handles = (b) => b.entries.map((e) => e.user.handle);
const badgesOf = async (w, who) => (await w.call('GET', '/v1/me', null, who.token)).body.user.badges;
const people = async (w, names) => {
  const out = {};
  for (const name of names) out[name] = await w.account(name, { display_name: name.toUpperCase() });
  return out;
};

test('classifica in corso: per secondi contati, a parità chi c’è arrivato prima', async () => {
  const w = await start();
  const p = await people(w, ['uno', 'due', 'tre', 'quattro', 'zero']);
  await seed(w, p.uno, '2031-03', 5 * HOUR);
  await seed(w, p.due, '2031-03', 3 * HOUR, 2000);
  await seed(w, p.tre, '2031-03', 3 * HOUR, 1500);
  await seed(w, p.quattro, '2031-03', 1 * HOUR);
  await seed(w, p.zero, '2031-03', 0);

  const b = await board(w, p.quattro, MARCH);
  assert.deepEqual(Object.keys(b).sort(), ['entries', 'me', 'season']);
  assert.deepEqual(b.season, { id: '2031-03', starts_at: Date.UTC(2031, 2, 1), ends_at: Date.UTC(2031, 3, 1), final: false });
  assert.deepEqual(handles(b), ['uno', 'tre', 'due', 'quattro'], 'tre e due hanno gli stessi secondi: prima chi c’è arrivato prima; chi ha zero non c’è');
  assert.deepEqual(b.entries.map((e) => e.rank), [1, 2, 3, 4]);
  assert.deepEqual(b.entries[0], {
    rank: 1,
    user: { id: p.uno.id, handle: 'uno', display_name: 'UNO', avatar: null, accent: null },
    seconds: 5 * HOUR,
    look: { avatar_ring: null, name_effect: 'none', theme: null, plate: null, banner: null, member: false },
  });
  assert.deepEqual(b.me, { rank: 4, seconds: HOUR });
  assert.equal((await board(w, p.zero, MARCH)).me, null, 'senza secondi non ha una posizione');
  assert.deepEqual(await board(w, p.uno, MARCH, '?season=current&scope=global'), await board(w, p.uno, MARCH), 'i valori di base');

  // Il limite, e i parametri sbagliati.
  assert.deepEqual(handles(await board(w, p.uno, MARCH, '?limit=2')), ['uno', 'tre']);
  for (const query of ['?season=2031-13', '?season=marzo', '?season=2031-04', '?scope=mondo', '?limit=0']) {
    assert.equal((await w.call('GET', `/v1/leaderboard${query}`, null, p.uno.token, at(MARCH))).status, 400, query);
  }
  assert.equal((await w.call('GET', '/v1/leaderboard', null, null)).status, 401);
});

test('al massimo i primi 100; chi è più giù trova comunque la sua posizione', async () => {
  const w = await start();
  const me = await w.account('centocinque');
  // 104 account davanti, scritti a mano.
  await w.db
    .prepare(
      `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 104)
       INSERT INTO users (id, email, email_verified, password_hash, handle, display_name, name_key, created_at, updated_at)
       SELECT 'finto-' || i, 'finto' || i || '@example.com', 1, 'x', 'finto' || i, 'Finto ' || i, 'finto ' || i, 1, 1 FROM n`,
    )
    .run();
  await w.db.prepare(`INSERT INTO listen_seasons (season, user_id, seconds, counted_seconds, reached_at) SELECT '2031-03', id, 100000 - rowid, 100000 - rowid, 1 FROM users WHERE id LIKE 'finto-%'`).run();
  await seed(w, me, '2031-03', 10);
  const b = await board(w, me, MARCH, '?limit=100');
  assert.equal(b.entries.length, 100);
  assert.equal(b.entries.at(-1).rank, 100);
  assert.deepEqual(b.me, { rank: 105, seconds: 10 });
  assert.equal((await board(w, me, MARCH, '?limit=500')).entries.length, 100, 'mai più di 100');
  assert.equal((await board(w, me, MARCH)).entries.length, 50, 'di base 50');
  assert.equal((await w.call('GET', '/v1/me/stats', null, me.token, at(MARCH))).body.season.rank, 105);
});

test('fra amici: solo io e i miei amici, con le posizioni fra noi', async () => {
  const w = await start();
  const p = await people(w, ['iostessa', 'amica', 'amico', 'estranea', 'fortissima']);
  await w.befriend(p.iostessa, p.amica);
  await w.befriend(p.iostessa, p.amico);
  await seed(w, p.fortissima, '2031-03', 9 * HOUR);
  await seed(w, p.estranea, '2031-03', 8 * HOUR);
  await seed(w, p.amica, '2031-03', 4 * HOUR);
  await seed(w, p.iostessa, '2031-03', 2 * HOUR);
  await seed(w, p.amico, '2031-03', 1 * HOUR);

  const b = await board(w, p.iostessa, MARCH, '?scope=friends');
  assert.deepEqual(handles(b), ['amica', 'iostessa', 'amico']);
  assert.deepEqual(b.entries.map((e) => e.rank), [1, 2, 3], 'posizioni fra amici, non quelle di tutti');
  assert.deepEqual(b.me, { rank: 2, seconds: 2 * HOUR });
  assert.deepEqual(b.season.id, '2031-03');
  assert.deepEqual((await board(w, p.iostessa, MARCH)).me, { rank: 4, seconds: 2 * HOUR }, 'fra tutti è quarta');
  // Chi non ha amici vede solo se stessa.
  assert.deepEqual(handles(await board(w, p.estranea, MARCH, '?scope=friends')), ['estranea']);
});

test('chi è bloccato non si vede (nei due versi), e chi ha spento la classifica non c’è per nessuno', async () => {
  const w = await start();
  const p = await people(w, ['prima', 'seconda', 'terza', 'nascosta']);
  await seed(w, p.prima, '2031-03', 4 * HOUR);
  await seed(w, p.seconda, '2031-03', 3 * HOUR);
  await seed(w, p.terza, '2031-03', 2 * HOUR);
  await seed(w, p.nascosta, '2031-03', 9 * HOUR);
  await w.call('PATCH', '/v1/me', { privacy: { leaderboard: false } }, p.nascosta.token);
  await w.call('POST', '/v1/blocks', { user_id: p.seconda.id }, p.terza.token);

  assert.deepEqual(handles(await board(w, p.prima, MARCH)), ['prima', 'seconda', 'terza'], 'chi ha spento la classifica non c’è, nemmeno da prima');
  const forTerza = await board(w, p.terza, MARCH);
  assert.deepEqual(handles(forTerza), ['prima', 'terza'], 'chi ha bloccato non vede la bloccata');
  assert.deepEqual(forTerza.entries.map((e) => e.rank), [1, 3], 'la posizione resta quella vera');
  assert.deepEqual(forTerza.me, { rank: 3, seconds: 2 * HOUR });
  assert.deepEqual(handles(await board(w, p.seconda, MARCH)), ['prima', 'seconda'], 'e la bloccata non vede chi l’ha bloccata');

  // Chi è fuori dalla classifica non ha una posizione, ma i suoi numeri sì.
  const hidden = await board(w, p.nascosta, MARCH);
  assert.equal(hidden.me, null);
  assert.deepEqual(handles(hidden), ['prima', 'seconda', 'terza']);
  const stats = (await w.call('GET', '/v1/me/stats', null, p.nascosta.token, at(MARCH))).body;
  assert.deepEqual(stats.season, { id: '2031-03', seconds: 9 * HOUR, counted_seconds: 9 * HOUR, rank: null });
  assert.deepEqual(handles(await board(w, p.nascosta, MARCH, '?scope=friends')), [], 'nemmeno fra amici');
  // Riaccesa, torna dov'era.
  await w.call('PATCH', '/v1/me', { privacy: { leaderboard: true } }, p.nascosta.token);
  assert.equal((await board(w, p.prima, MARCH)).entries[0].user.handle, 'nascosta');
});

test('chiusura della stagione: badge alle posizioni da 1 a 10, con stagione e posizione, e il risultato resta fermo', async () => {
  const w = await start();
  const names = Array.from({ length: 12 }, (_, i) => `pos${String(i + 1).padStart(2, '0')}`);
  const p = await people(w, names);
  for (const [i, name] of names.entries()) await seed(w, p[name], '2031-03', (20 - i) * HOUR);
  const first = p.pos01;

  // Durante il mese nessun badge di stagione, e nessuna stagione chiusa.
  await board(w, first, MARCH);
  assert.deepEqual(await badgesOf(w, first), []);
  assert.deepEqual((await w.call('GET', '/v1/seasons', null, first.token, at(MARCH))).body.items, []);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM seasons').first()).n, 0);

  // Prima richiesta dopo la fine del mese: la stagione si chiude.
  const april = await board(w, first, APRIL);
  assert.equal(april.season.id, '2031-04');
  assert.deepEqual(april.entries, [], 'la stagione nuova parte vuota');
  const closed = await w.db.prepare('SELECT * FROM seasons').all();
  assert.equal(closed.results.length, 1);
  assert.equal(closed.results[0].id, '2031-03');
  assert.equal(JSON.parse(closed.results[0].results).length, 12);

  const expected = (rank) => (rank === 1 ? 'season_champion' : rank <= 3 ? 'season_podium' : 'season_top10');
  for (const [i, name] of names.entries()) {
    const rank = i + 1;
    const list = await badgesOf(w, p[name]);
    if (rank > 10) {
      assert.deepEqual(list, [], `posizione ${rank}: niente`);
      continue;
    }
    assert.equal(list.length, 1);
    assert.deepEqual(Object.keys(list[0]).sort(), ['awarded_at', 'id', 'rank', 'season']);
    assert.deepEqual([list[0].id, list[0].season, list[0].rank], [expected(rank), '2031-03', rank], name);
    const notes = (await w.call('GET', '/v1/notifications', null, p[name].token)).body.items;
    assert.equal(notes.length, 1);
    assert.equal(notes[0].kind, 'badge');
    assert.deepEqual(notes[0].data, { badge_id: expected(rank), season: '2031-03', rank });
  }

  // La stagione passata si legge ferma: anche se i secondi cambiano dopo, il risultato è quello della chiusura.
  await seed(w, p.pos12, '2031-03', 99 * HOUR);
  const past = await board(w, p.pos12, APRIL, '?season=2031-03&limit=100');
  assert.equal(past.season.final, true);
  assert.deepEqual(handles(past), names);
  assert.deepEqual(past.me, { rank: 12, seconds: 9 * HOUR });
  assert.equal(past.entries[0].seconds, 20 * HOUR);

  // L'elenco delle stagioni: la più recente per prima, col campione e i primi dieci.
  const seasons = (await w.call('GET', '/v1/seasons', null, first.token, at(APRIL))).body;
  assert.equal(seasons.items.length, 1);
  const s = seasons.items[0];
  assert.deepEqual(Object.keys(s).sort(), ['champion', 'closed_at', 'ends_at', 'final', 'id', 'starts_at', 'top']);
  assert.equal(s.id, '2031-03');
  assert.equal(s.final, true);
  assert.equal(s.champion.user.handle, 'pos01');
  assert.deepEqual(s.top.map((e) => e.user.handle), names.slice(0, 10));
  assert.deepEqual(s.top.map((e) => e.rank), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
});

test('chiusura una volta sola, anche con tante richieste insieme da rotte diverse', async () => {
  const w = await start();
  const names = Array.from({ length: 5 }, (_, i) => `gara${i + 1}`);
  const p = await people(w, names);
  for (const [i, name] of names.entries()) await seed(w, p[name], '2031-03', (10 - i) * HOUR);

  // Il mese è appena finito: venti richieste arrivano insieme su tutte le rotte che chiudono le stagioni.
  const routes = ['/v1/leaderboard', '/v1/me/stats', '/v1/me', '/v1/seasons', '/v1/users/gara1', '/v1/users/gara2/stats', '/v1/leaderboard?scope=friends'];
  const calls = Array.from({ length: 20 }, (_, i) => w.call('GET', routes[i % routes.length], null, p[names[i % 5]].token, at(APRIL)));
  calls.push(w.call('PUT', '/v1/me/presence', { track: track(1) }, p.gara3.token, at(APRIL)));
  const answers = await Promise.all(calls);
  assert.ok(answers.every((r) => r.status === 200), answers.map((r) => r.status).join(','));

  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM seasons').first()).n, 1);
  const badges = (await w.db.prepare("SELECT user_id, badge_id, season, rank FROM user_badges WHERE season != '' ORDER BY rank").all()).results;
  assert.deepEqual(badges.map((b) => [b.badge_id, b.season, b.rank]), [
    ['season_champion', '2031-03', 1], ['season_podium', '2031-03', 2], ['season_podium', '2031-03', 3], ['season_top10', '2031-03', 4], ['season_top10', '2031-03', 5],
  ], 'meno di dieci in gara: i badge vanno a chi c’è');
  assert.deepEqual(badges.map((b) => b.user_id), names.map((n) => p[n].id));
  assert.equal((await w.db.prepare("SELECT count(*) AS n FROM notifications WHERE kind = 'badge'").first()).n, 5, 'una notifica a testa, non una per richiesta');

  // Altre richieste, anche molto dopo, non la richiudono e non ridanno niente.
  const closedAt = (await w.db.prepare('SELECT closed_at FROM seasons').first()).closed_at;
  await board(w, p.gara1, APRIL + 60_000);
  await board(w, p.gara1, APRIL + 86_400_000);
  assert.equal((await w.db.prepare('SELECT closed_at FROM seasons').first()).closed_at, closedAt);
  assert.equal((await w.db.prepare("SELECT count(*) AS n FROM user_badges WHERE season != ''").first()).n, 5);
  assert.equal((await w.db.prepare("SELECT count(*) AS n FROM notifications WHERE kind = 'badge'").first()).n, 5);
});

test('per un badge di stagione servono almeno 60 minuti contati, e bisogna stare in classifica', async () => {
  const w = await start();
  const p = await people(w, ['tanto', 'giusto', 'poco', 'pochissimo', 'fuori']);
  await seed(w, p.fuori, '2031-03', 50 * HOUR);
  await seed(w, p.tanto, '2031-03', 5 * HOUR);
  await seed(w, p.giusto, '2031-03', HOUR);
  await seed(w, p.poco, '2031-03', HOUR - 1);
  await seed(w, p.pochissimo, '2031-03', 60);
  await w.call('PATCH', '/v1/me', { privacy: { leaderboard: false } }, p.fuori.token);

  await board(w, p.tanto, APRIL);
  assert.deepEqual((await badgesOf(w, p.tanto)).map((b) => [b.id, b.rank]), [['season_champion', 1]]);
  assert.deepEqual((await badgesOf(w, p.giusto)).map((b) => [b.id, b.rank]), [['season_podium', 2]], '60 minuti esatti bastano');
  assert.deepEqual(await badgesOf(w, p.poco), [], 'terza, ma con 59 minuti e 59 secondi: niente badge');
  assert.deepEqual(await badgesOf(w, p.pochissimo), []);
  assert.deepEqual(await badgesOf(w, p.fuori), [], 'chi ha spento la classifica non riceve badge di stagione, nemmeno col tempo più alto');

  // Nel risultato fermato ci sono tutti quelli in classifica (anche sotto i 60 minuti), non chi ne è fuori.
  const past = await board(w, p.poco, APRIL, '?season=2031-03');
  assert.deepEqual(handles(past), ['tanto', 'giusto', 'poco', 'pochissimo']);
  assert.deepEqual(past.me, { rank: 3, seconds: HOUR - 1 });
  // Riaccendere la classifica dopo la chiusura non cambia il risultato né dà un badge.
  await w.call('PATCH', '/v1/me', { privacy: { leaderboard: true } }, p.fuori.token);
  await board(w, p.fuori, APRIL + 60_000);
  assert.deepEqual(await badgesOf(w, p.fuori), []);
  assert.deepEqual(handles(await board(w, p.fuori, APRIL + 60_000, '?season=2031-03')), ['tanto', 'giusto', 'poco', 'pochissimo']);
});

test('un secondo mese dà un secondo badge alla stessa persona; due mesi senza richieste si chiudono tutti e due', async () => {
  const w = await start();
  const p = await people(w, ['campionessa', 'sfidante']);
  await seed(w, p.campionessa, '2031-03', 10 * HOUR);
  await seed(w, p.sfidante, '2031-03', 5 * HOUR);
  await seed(w, p.campionessa, '2031-04', 2 * HOUR);
  await seed(w, p.sfidante, '2031-04', 8 * HOUR);

  // Nessuno passa per tutto aprile: a maggio si chiudono marzo e aprile insieme, ognuno col suo risultato.
  await board(w, p.campionessa, MAY);
  assert.deepEqual((await w.db.prepare('SELECT id FROM seasons ORDER BY id').all()).results.map((r) => r.id), ['2031-03', '2031-04']);
  assert.deepEqual((await badgesOf(w, p.campionessa)).map((b) => [b.id, b.season, b.rank]), [
    ['season_champion', '2031-03', 1], ['season_podium', '2031-04', 2],
  ]);
  assert.deepEqual((await badgesOf(w, p.sfidante)).map((b) => [b.id, b.season, b.rank]), [
    ['season_champion', '2031-04', 1], ['season_podium', '2031-03', 2],
  ]);

  // Un altro mese vinto: un secondo season_champion accanto al primo, tutti e due per sempre.
  await seed(w, p.campionessa, '2031-05', 3 * HOUR);
  await board(w, p.campionessa, Date.UTC(2031, 5, 1, 0, 0, 1));
  assert.deepEqual((await badgesOf(w, p.campionessa)).map((b) => [b.id, b.season]), [
    ['season_champion', '2031-05'], ['season_champion', '2031-03'], ['season_podium', '2031-04'],
  ], 'nell’ordine del catalogo, poi dal più recente');

  const seasons = (await w.call('GET', '/v1/seasons', null, p.sfidante.token, at(Date.UTC(2031, 5, 2)))).body;
  assert.deepEqual(seasons.items.map((s) => [s.id, s.champion.user.handle]), [['2031-05', 'campionessa'], ['2031-04', 'sfidante'], ['2031-03', 'campionessa']]);
  const paged = (await w.call('GET', '/v1/seasons?limit=2', null, p.sfidante.token, at(Date.UTC(2031, 5, 2)))).body;
  assert.equal(paged.items.length, 2);
  const rest = (await w.call('GET', `/v1/seasons?limit=2&cursor=${paged.next_cursor}`, null, p.sfidante.token, at(Date.UTC(2031, 5, 2)))).body;
  assert.deepEqual(rest.items.map((s) => s.id), ['2031-03']);
  assert.equal(rest.next_cursor, null);
});

test('la stagione si chiude anche partendo dall’ascolto vero, e il tempo dopo mezzanotte va al mese nuovo', async () => {
  const w = await start();
  const anna = await w.account('a.cavallo');
  const beat = (t) => w.call('PUT', '/v1/me/presence', { track: track(1), playing: true }, anna.token, at(t));
  const end = Date.UTC(2031, 3, 1);
  await beat(end - 90_000);
  await beat(end - 30_000);
  // Questa chiamata arriva nel mese nuovo: chiude marzo e accredita i suoi 60 secondi ad aprile.
  await beat(end + 30_000);
  const rows = (await w.db.prepare('SELECT season, seconds FROM listen_seasons WHERE user_id = ?1 ORDER BY season').bind(anna.id).all()).results;
  assert.deepEqual(rows, [{ season: '2031-03', seconds: 60 }, { season: '2031-04', seconds: 60 }]);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM seasons').first()).n, 1);
  assert.deepEqual(await badgesOf(w, anna), [], 'prima con un minuto: sotto i 60 minuti, niente badge');
  const past = await board(w, anna, end + 60_000, '?season=2031-03');
  assert.deepEqual(past.me, { rank: 1, seconds: 60 });
});

test('chi elimina l’account sparisce dalle classifiche, anche da quelle già chiuse, e dalle statistiche', async () => {
  const w = await start();
  const p = await people(w, ['resta', 'se.ne.va', 'terza']);
  await seed(w, p['se.ne.va'], '2031-03', 9 * HOUR);
  await seed(w, p.resta, '2031-03', 5 * HOUR);
  await seed(w, p.terza, '2031-03', 2 * HOUR);
  await seed(w, p['se.ne.va'], '2031-04', 4 * HOUR);
  await seed(w, p.resta, '2031-04', 1 * HOUR);
  await w.call('PUT', '/v1/me/presence', { track: track(1) }, p['se.ne.va'].token, at(APRIL));
  await w.call('PUT', '/v1/me/presence', { track: track(1) }, p['se.ne.va'].token, at(APRIL + 60_000));
  assert.deepEqual(handles(await board(w, p.resta, APRIL + 61_000, '?season=2031-03')), ['se.ne.va', 'resta', 'terza']);
  assert.equal((await badgesOf(w, p['se.ne.va']))[0].id, 'season_champion');
  const gone = p['se.ne.va'].id;

  assert.equal((await w.call('DELETE', '/v1/me', { password: PASSWORD }, p['se.ne.va'].token)).status, 204);
  for (const table of ['user_stats', 'listen_days', 'listen_seasons', 'user_badges']) {
    assert.equal((await w.db.prepare(`SELECT count(*) AS n FROM ${table} WHERE user_id = ?1`).bind(gone).first()).n, 0, table);
  }
  assert.ok(!(await w.db.prepare('SELECT results FROM seasons WHERE id = ?1').bind('2031-03').first()).results.includes(gone), 'nemmeno nel risultato fermato');

  // Classifica in corso e passata: non c'è più. Nella passata gli altri tengono la posizione che avevano.
  assert.deepEqual(handles(await board(w, p.resta, APRIL + 62_000)), ['resta']);
  const past = await board(w, p.resta, APRIL + 62_000, '?season=2031-03');
  assert.deepEqual(past.entries.map((e) => [e.rank, e.user.handle]), [[2, 'resta'], [3, 'terza']]);
  const seasons = (await w.call('GET', '/v1/seasons', null, p.resta.token, at(APRIL + 62_000))).body.items;
  assert.equal(seasons[0].champion, null, 'il campione non c’è più: il posto resta vuoto, il badge agli altri non cambia');
  assert.deepEqual(seasons[0].top.map((e) => e.user.handle), ['resta', 'terza']);
  assert.deepEqual((await badgesOf(w, p.resta)).map((b) => [b.id, b.rank]), [['season_podium', 2]]);
});

// ---------- L'aspetto delle voci ----------

// Un badge dato a mano. `expires`: l'istante in cui un member disdetto finisce.
const giveBadge = (w, who, id, { tier = null, expires = null } = {}) => w.db
  .prepare(`INSERT INTO user_badges (user_id, badge_id, season, rank, tier, expires_at, awarded_at) VALUES (?1, ?2, '', NULL, ?3, ?4, 1)`)
  .bind(who.id, id, id === 'member' ? (tier ?? 1) : tier, expires)
  .run();
// Le scelte del profilo scritte direttamente, come se fossero state salvate quando il diritto c'era.
const dress = (w, who, { ring = null, effect = null, theme = null, plate = null, banner = null } = {}) => w.db
  .prepare('UPDATE users SET avatar_ring = ?2, name_effect = ?3, theme = ?4, plate = ?5, banner = ?6 WHERE id = ?1')
  .bind(who.id, ring && JSON.stringify(ring), effect, theme && JSON.stringify(theme), plate && JSON.stringify(plate), banner && JSON.stringify(banner))
  .run();
const lookOf = (b, handle) => b.entries.find((e) => e.user.handle === handle)?.look;
const banner = (key, animated = false) => ({ key, type: animated ? 'image/gif' : 'image/jpeg', animated });

test('aspetto delle voci: anello, decorazione e nome come sul profilo; temi, bordo e banner solo per member e founder', async () => {
  const w = await start();
  const p = await people(w, ['semplice', 'decorata', 'membra', 'fondatore', 'scaduta', 'sostenitrice', 'livello1', 'livello3']);
  const names = Object.keys(p);
  for (const [i, name] of names.entries()) await seed(w, p[name], '2031-03', (20 - i) * HOUR);

  // Chi non è membro: la decorazione libera, l'effetto e il carattere del nome si vedono; il banner salvato no.
  await dress(w, p.decorata, {
    ring: { color: '#3355AA', style: 'solid', decoration: 'stitch' }, effect: 'gradient',
    theme: { colors: ['#112233', '#445566'], angle: 90, font: 'serif' }, banner: banner('b/decorata'),
  });
  // Member (livello 1) e founder: tutto, banner compreso (anche animato, com'è sul profilo).
  await giveBadge(w, p.membra, 'member', { tier: 1 });
  await dress(w, p.membra, { ring: { color: '#AA3355', style: 'neon', decoration: 'gems' }, effect: 'shimmer', plate: { style: 'neon' }, banner: banner('b/membra', true) });
  await giveBadge(w, p.fondatore, 'founder');
  await dress(w, p.fondatore, { ring: { color: '#55AA33', style: 'shadow', decoration: 'seal' }, plate: { style: 'gold' }, banner: banner('b/fondatore') });
  // Member disdetto, finito prima di marzo: l'anello Neon torna una linea, la decorazione dei membri sparisce, niente bordo né banner.
  await giveBadge(w, p.scaduta, 'member', { expires: MARCH - 60_000 });
  await dress(w, p.scaduta, { ring: { color: '#123456', style: 'neon', decoration: 'gems' }, plate: { style: 'gold' }, banner: banner('b/scaduta') });
  // supporter da solo: apre i gioielli ma non i temi dei membri; dither (il nome di prima) si legge come neon e poi solid.
  await giveBadge(w, p.sostenitrice, 'supporter');
  await dress(w, p.sostenitrice, { ring: { color: '#654321', style: 'dither', decoration: 'gems' }, plate: { style: 'shadow' }, banner: banner('b/sostenitrice') });
  // orbit vuole member dal livello 2.
  await giveBadge(w, p.livello1, 'member', { tier: 1 });
  await dress(w, p.livello1, { ring: { color: '#111111', style: 'gold', decoration: 'orbit' } });
  await giveBadge(w, p.livello3, 'member', { tier: 3 });
  await dress(w, p.livello3, { ring: { color: '#222222', style: 'dither', decoration: 'orbit' } });

  const b = await board(w, p.semplice, MARCH);
  assert.deepEqual(lookOf(b, 'semplice'), { avatar_ring: null, name_effect: 'none', theme: null, plate: null, banner: null, member: false });
  assert.deepEqual(lookOf(b, 'decorata'), {
    avatar_ring: { color: '#3355AA', style: 'solid', decoration: 'stitch' }, name_effect: 'gradient',
    theme: { colors: ['#112233', '#445566'], angle: 90, font: 'serif' }, plate: null, banner: null, member: false,
  });
  assert.deepEqual(lookOf(b, 'membra'), {
    avatar_ring: { color: '#AA3355', style: 'neon', decoration: 'gems' }, name_effect: 'shimmer', theme: null,
    plate: { style: 'neon' }, banner: { url: '/v1/media/b/membra', type: 'image/gif', animated: true }, member: true,
  });
  assert.deepEqual(lookOf(b, 'fondatore'), {
    avatar_ring: { color: '#55AA33', style: 'shadow', decoration: 'seal' }, name_effect: 'none', theme: null,
    plate: { style: 'gold' }, banner: { url: '/v1/media/b/fondatore', type: 'image/jpeg', animated: false }, member: true,
  });
  assert.deepEqual(lookOf(b, 'scaduta'), { avatar_ring: { color: '#123456', style: 'solid' }, name_effect: 'none', theme: null, plate: null, banner: null, member: false });
  assert.deepEqual(lookOf(b, 'sostenitrice'), {
    avatar_ring: { color: '#654321', style: 'solid', decoration: 'gems' }, name_effect: 'none', theme: null, plate: null, banner: null, member: false,
  });
  assert.deepEqual(lookOf(b, 'livello1').avatar_ring, { color: '#111111', style: 'gold' }, 'orbit vuole il livello 2');
  assert.deepEqual(lookOf(b, 'livello3').avatar_ring, { color: '#222222', style: 'neon', decoration: 'orbit' });
  assert.deepEqual(b.entries.map((e) => Object.keys(e).sort().join()), names.map(() => 'look,rank,seconds,user'), 'la persona resta quella compatta di sempre');

  // Le stesse regole del profilo: anello, bordo, effetto e tinte sono quelli che vede chi apre il profilo, allo stesso istante.
  for (const name of names) {
    const profile = (await w.call('GET', `/v1/users/${name}`, null, p.semplice.token, at(MARCH))).body.user;
    const look = lookOf(b, name);
    assert.deepEqual(look.avatar_ring, profile.avatar_ring ?? null, `${name}: anello`);
    assert.deepEqual(look.plate, profile.plate, `${name}: bordo`);
    assert.deepEqual(look.name_effect, profile.name_effect, `${name}: effetto del nome`);
    assert.deepEqual(look.theme, profile.theme, `${name}: tinte e carattere`);
    if (look.member) assert.deepEqual(look.banner, profile.banner, `${name}: il banner del profilo`);
  }

  // Fra amici lo stesso aspetto.
  await w.befriend(p.semplice, p.membra);
  await w.befriend(p.semplice, p.scaduta);
  const friends = await board(w, p.semplice, MARCH, '?scope=friends');
  assert.deepEqual(handles(friends), ['semplice', 'membra', 'scaduta']);
  assert.deepEqual(lookOf(friends, 'membra'), lookOf(b, 'membra'));
  assert.deepEqual(lookOf(friends, 'scaduta'), lookOf(b, 'scaduta'));
});

test('aspetto di una stagione chiusa: col profilo e i badge di oggi, anche nell’elenco delle stagioni', async () => {
  const w = await start();
  const p = await people(w, ['campionessa', 'secondo']);
  await seed(w, p.campionessa, '2031-03', 9 * HOUR);
  await seed(w, p.secondo, '2031-03', 5 * HOUR);
  await giveBadge(w, p.campionessa, 'member', { tier: 2 });
  await dress(w, p.campionessa, { ring: { color: '#AA0000', style: 'gold', decoration: 'orbit' }, plate: { style: 'shadow' }, banner: banner('b/campionessa') });

  const past = async (t) => board(w, p.secondo, t, '?season=2031-03');
  const april = await past(APRIL);
  assert.equal(april.season.final, true);
  assert.deepEqual(lookOf(april, 'campionessa'), {
    avatar_ring: { color: '#AA0000', style: 'gold', decoration: 'orbit' }, name_effect: 'none', theme: null,
    plate: { style: 'shadow' }, banner: { url: '/v1/media/b/campionessa', type: 'image/jpeg', animated: false }, member: true,
  });
  // Il badge di stagione arrivato alla chiusura apre l'alloro: la decorazione scelta oggi si vede.
  await dress(w, p.secondo, { ring: { color: '#00AA00', style: 'none', decoration: 'laurel' } });
  assert.deepEqual(lookOf(await past(APRIL), 'secondo').avatar_ring, { color: '#00AA00', style: 'none', decoration: 'laurel' });

  // L'abbonamento finisce a fine aprile: a maggio la stagione di marzo resta ferma, ma l'aspetto è quello di oggi.
  await w.db.prepare(`UPDATE user_badges SET expires_at = ?2 WHERE user_id = ?1 AND badge_id = 'member'`).bind(p.campionessa.id, MAY - 60_000).run();
  const may = await past(MAY);
  assert.deepEqual(handles(may), ['campionessa', 'secondo'], 'le posizioni restano quelle della chiusura');
  assert.deepEqual(lookOf(may, 'campionessa'), { avatar_ring: { color: '#AA0000', style: 'solid' }, name_effect: 'none', theme: null, plate: null, banner: null, member: false });

  const seasons = (await w.call('GET', '/v1/seasons', null, p.secondo.token, at(MAY))).body.items;
  const march = seasons.find((s) => s.id === '2031-03');
  assert.deepEqual(march.champion.look, lookOf(may, 'campionessa'));
  assert.deepEqual(march.top.map((e) => e.look.avatar_ring), [{ color: '#AA0000', style: 'solid' }, { color: '#00AA00', style: 'none', decoration: 'laurel' }]);
});
