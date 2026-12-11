// Classifica e stagioni. Una stagione è un mese di calendario (UTC). Vale il tempo ascoltato che conta
// (counted_seconds, al massimo 12 ore al giorno); a parità sta davanti chi c'è arrivato prima.
// La stagione in corso si legge dal vivo; quelle passate dal risultato fermato alla chiusura.
// Non c'è un cron: una stagione finita si chiude alla prima richiesta che passa di qui dopo la fine del mese.

import { json, invalid, pageLimit, decodeCursor, page } from './http.js';
import { seasonOf, seasonBounds, SEASON_RE } from './clock.js';
import { U_COLUMNS, compactFrom, compactUser, blockedSql, mediaJson } from './users.js';
import { rankIn } from './stats.js';
import { hasPerks, visiblePlate, visibleRingStyle } from './perks.js';
import { visibleRing } from './decorations.js';

const MAX_ENTRIES = 100;
// Per un badge di stagione servono almeno 60 minuti contati.
export const SEASON_BADGE_MIN_SECONDS = 60 * 60;

// ---------- Chiusura ----------

/**
 * Chiude ogni stagione passata non ancora chiusa. Per ognuna, in una sola transazione: ferma la classifica (i primi
 * 100 fra chi partecipa in quel momento), dà i badge alle posizioni da 1 a 10 con almeno 60 minuti, li avvisa.
 * Ogni istruzione è fatta per non ripetersi: la riga in `seasons` nasce una volta sola (chi arriva secondo non la
 * riscrive) e i badge e le notifiche si leggono da quella riga, non si ricalcolano. Due richieste insieme fanno
 * lo stesso lavoro due volte con un effetto solo.
 */
export async function closePastSeasons(db, current) {
  // Le stagioni che hanno almeno una riga, una ricerca per stagione (non una lettura di tutte le righe).
  const { results } = await db
    .prepare(
      `WITH RECURSIVE s(season) AS (
         SELECT min(season) FROM listen_seasons
         UNION ALL
         SELECT (SELECT min(season) FROM listen_seasons WHERE season > s.season) FROM s WHERE s.season IS NOT NULL
       )
       SELECT season FROM s WHERE season IS NOT NULL AND season < ?1 AND season NOT IN (SELECT id FROM seasons) ORDER BY season`,
    )
    .bind(current)
    .all();
  for (const { season } of results) await closeSeason(db, season);
}

async function closeSeason(db, season) {
  const now = Date.now();
  await db.batch([
    db
      .prepare(
        `INSERT OR IGNORE INTO seasons (id, closed_at, results)
         SELECT ?1, ?2, coalesce((
           SELECT json_group_array(json_object('rank', rn, 'user_id', user_id, 'seconds', counted_seconds)) FROM (
             SELECT ls.user_id, ls.counted_seconds,
                    row_number() OVER (ORDER BY ls.counted_seconds DESC, ls.reached_at, ls.user_id) AS rn
             FROM listen_seasons ls JOIN users u ON u.id = ls.user_id
             WHERE ls.season = ?1 AND u.leaderboard = 1 AND ls.counted_seconds > 0
             ORDER BY rn LIMIT ${MAX_ENTRIES})), '[]')`,
      )
      .bind(season, now),
    // I badge di stagione nascono solo qui, mai durante il mese: 1 campione, 2 e 3 podio, da 4 a 10 fra i primi dieci.
    db
      .prepare(
        `INSERT OR IGNORE INTO user_badges (user_id, badge_id, season, rank, awarded_at)
         SELECT json_extract(j.value, '$.user_id'),
                CASE WHEN json_extract(j.value, '$.rank') = 1 THEN 'season_champion'
                     WHEN json_extract(j.value, '$.rank') <= 3 THEN 'season_podium' ELSE 'season_top10' END,
                s.id, json_extract(j.value, '$.rank'), s.closed_at
         FROM seasons s, json_each(s.results) j
         WHERE s.id = ?1 AND json_extract(j.value, '$.rank') <= 10 AND json_extract(j.value, '$.seconds') >= ?2`,
      )
      .bind(season, SEASON_BADGE_MIN_SECONDS),
    // L'id della notifica viene dal badge: chi arriva secondo non ne crea un'altra.
    db
      .prepare(
        `INSERT OR IGNORE INTO notifications (id, user_id, kind, from_id, ref, data, created_at)
         SELECT 'badge:' || b.season || ':' || b.badge_id || ':' || b.user_id, b.user_id, 'badge', NULL, b.badge_id,
                json_object('badge_id', b.badge_id, 'season', b.season, 'rank', b.rank), b.awarded_at
         FROM user_badges b WHERE b.season = ?1 AND b.badge_id IN ('season_champion', 'season_podium', 'season_top10')`,
      )
      .bind(season),
  ]);
}

// ---------- Lettura ----------

// L'aspetto di chi sta in classifica, come sul suo profilo: la foto con l'anello e la decorazione, il nome col suo
// carattere e il suo effetto. Solo per chi ha i bonus dei membri (src/perks.js: member non scaduto, founder o founder_friend) i temi
// dell'anello e del bordo e il banner, che nella classifica fa da sfondo alla sua scheda. Le regole sono quelle del
// profilo (src/users.js) con le stesse funzioni, sui badge di oggi: li legge la stessa riga, con una sottoquery, così
// cento voci restano una richiesta sola. Solo indirizzi: le immagini le scarica chi le mostra.
// `now`: il parametro della richiesta con l'istante (per i member disdetti che scadono).
const lookColumns = (now) =>
  `u.avatar_ring AS l_ring, u.name_effect AS l_effect, u.theme AS l_theme, u.plate AS l_plate, u.banner AS l_banner,
   (SELECT json_group_array(json_object('id', b.badge_id, 'tier', b.tier)) FROM user_badges b
    WHERE b.user_id = u.id AND (b.expires_at IS NULL OR b.expires_at > ${now})) AS l_badges`;

const parsed = (text) => {
  try {
    return text ? JSON.parse(text) : null;
  } catch {
    return null;
  }
};

function lookOf(row) {
  const badges = parsed(row.l_badges) ?? [];
  const perks = hasPerks(badges);
  return {
    avatar_ring: visibleRingStyle(visibleRing(parsed(row.l_ring), badges), perks) ?? null,
    name_effect: row.l_effect || 'none',
    theme: parsed(row.l_theme),
    plate: visiblePlate(parsed(row.l_plate), perks),
    banner: perks ? mediaJson(row.l_banner) : null,
    member: perks,
  };
}

const seasonJson = (id, current) => ({ id, ...seasonBounds(id), final: id < current });

// Le righe fermate di una stagione chiusa, con i profili di oggi. Chi ha eliminato l'account non c'è più; chi è
// bloccato da chi guarda (o lo ha bloccato) non si vede. Le posizioni restano quelle della chiusura.
async function frozenEntries(db, viewerId, results, now) {
  let rows = [];
  try {
    rows = JSON.parse(results || '[]');
  } catch {}
  if (!rows.length) return [];
  const { results: users } = await db
    .prepare(
      `SELECT u.id, u.handle, u.display_name, u.avatar, u.accent, ${lookColumns('?3')} FROM users u
       WHERE u.id IN (SELECT value FROM json_each(?1)) AND NOT ${blockedSql('?2', 'u.id')}`,
    )
    .bind(JSON.stringify(rows.map((row) => row.user_id)), viewerId, now)
    .all();
  const byId = new Map(users.map((u) => [u.id, u]));
  return rows
    .filter((row) => byId.has(row.user_id))
    .sort((a, b) => a.rank - b.rank)
    .map((row) => ({ rank: row.rank, user: compactUser(byId.get(row.user_id)), seconds: row.seconds, look: lookOf(byId.get(row.user_id)) }));
}

// GET /v1/leaderboard?season=current|YYYY-MM&scope=global|friends&limit=
export async function getLeaderboard(c) {
  const current = seasonOf(c.now);
  const requested = c.url.searchParams.get('season') || 'current';
  const season = requested === 'current' ? current : requested;
  if (!SEASON_RE.test(season) || season > current) invalid('season', 'season must be "current" or a past month like 2026-11.');
  const scope = c.url.searchParams.get('scope') || 'global';
  if (scope !== 'global' && scope !== 'friends') invalid('scope', 'scope must be global or friends.');
  const limit = pageLimit(c.url, 50, MAX_ENTRIES);
  const me = c.me.id;
  const order = 'ORDER BY ls.counted_seconds DESC, ls.reached_at, ls.user_id';
  let entries;
  let mine = null;

  if (scope === 'friends') {
    // Fra me e i miei amici, in qualunque stagione: le righe di una stagione finita non cambiano più.
    const { results } = await c.db
      .prepare(
        `SELECT ls.counted_seconds AS seconds, ${U_COLUMNS}, ${lookColumns('?3')} FROM listen_seasons ls JOIN users u ON u.id = ls.user_id
         WHERE ls.season = ?1 AND u.leaderboard = 1 AND ls.counted_seconds > 0
           AND (ls.user_id = ?2 OR ls.user_id IN (SELECT friend_id FROM friends WHERE user_id = ?2))
         ${order} LIMIT ${MAX_ENTRIES}`,
      )
      .bind(season, me, c.now)
      .all();
    entries = results.map((row, i) => ({ rank: i + 1, user: compactFrom(row), seconds: row.seconds, look: lookOf(row) }));
    const own = entries.find((entry) => entry.user.id === me);
    if (own) mine = { rank: own.rank, seconds: own.seconds };
  } else if (season < current) {
    const row = await c.db.prepare('SELECT results FROM seasons WHERE id = ?1').bind(season).first();
    entries = await frozenEntries(c.db, me, row?.results, c.now);
    const own = entries.find((entry) => entry.user.id === me);
    if (own) mine = { rank: own.rank, seconds: own.seconds };
  } else {
    // I primi 100 dal vivo. La posizione si conta prima di nascondere chi è bloccato: resta quella vera.
    const { results } = await c.db
      .prepare(
        `SELECT ls.counted_seconds AS seconds, ${blockedSql('?2', 'u.id')} AS hidden, ${U_COLUMNS}, ${lookColumns('?3')}
         FROM listen_seasons ls JOIN users u ON u.id = ls.user_id
         WHERE ls.season = ?1 AND u.leaderboard = 1 AND ls.counted_seconds > 0
         ${order} LIMIT ${MAX_ENTRIES}`,
      )
      .bind(season, me, c.now)
      .all();
    entries = results
      .map((row, i) => (row.hidden ? null : { rank: i + 1, user: compactFrom(row), seconds: row.seconds, look: lookOf(row) }))
      .filter(Boolean);
    const own = entries.find((entry) => entry.user.id === me);
    if (own) {
      mine = { rank: own.rank, seconds: own.seconds };
    } else {
      // Fuori dai primi 100: la posizione si conta a parte.
      const rank = await rankIn(c.db, season, me);
      if (rank) {
        const row = await c.db.prepare('SELECT counted_seconds FROM listen_seasons WHERE season = ?1 AND user_id = ?2').bind(season, me).first();
        mine = { rank, seconds: row.counted_seconds };
      }
    }
  }
  return json({ season: seasonJson(season, current), entries: entries.slice(0, limit), me: mine });
}

// GET /v1/seasons: le stagioni chiuse, dalla più recente, ognuna col campione e i primi dieci.
export async function listSeasons(c) {
  const current = seasonOf(c.now);
  const limit = pageLimit(c.url, 12, 24);
  const cursor = decodeCursor(c.url, 1);
  const { results } = await c.db
    .prepare('SELECT id, closed_at, results FROM seasons WHERE (?1 IS NULL OR id < ?1) ORDER BY id DESC LIMIT ?2')
    .bind(cursor?.[0] ?? null, limit + 1)
    .all();
  const { items, next_cursor } = page(results, limit, (row) => [row.id]);
  const out = [];
  for (const row of items) {
    const top = (await frozenEntries(c.db, c.me.id, row.results, c.now)).filter((entry) => entry.rank <= 10);
    out.push({ ...seasonJson(row.id, current), closed_at: row.closed_at, champion: top.find((entry) => entry.rank === 1) ?? null, top });
  }
  return json({ items: out, next_cursor });
}
