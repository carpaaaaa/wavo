// I badge. Qui c'è solo il catalogo (id, tipo, ordine, se si può avere più volte): nomi e descrizioni non stanno
// sul server, i client li traducono dall'id. Un badge non si toglie mai da solo, con una sola eccezione: member,
// che dura finché dura l'abbonamento.
//
// kind:
//   manual     li danno e li tolgono solo gli amministratori (POST e DELETE /v1/admin/badges)
//   support    chi sostiene il progetto: supporter (almeno una donazione, per sempre) e member (abbonamento attivo,
//              con il livello in `tier`). Arrivano dal webhook dei pagamenti o da un amministratore
//   early      ai primi account che confermano l'email
//   season     alla chiusura di una stagione, con stagione e posizione: uno per stagione, per sempre
//   milestone  da soli, una volta, quando il fatto succede (minuti ascoltati, giorni di fila, ...)
// order: dal più raro; i client li mostrano in quest'ordine.

import { invalid } from './http.js';
import { notify } from './notifications.js';
import { SEASON_RE } from './clock.js';

export const BADGES = [
  { id: 'founder', kind: 'manual', order: 10, repeatable: false },
  { id: 'founder_friend', kind: 'manual', order: 20, repeatable: false },
  { id: 'contributor', kind: 'manual', order: 30, repeatable: false },
  { id: 'member', kind: 'support', order: 34, repeatable: false }, // con tier 1, 2 o 3; va via quando l'abbonamento finisce
  { id: 'supporter', kind: 'support', order: 36, repeatable: false },
  { id: 'early_supporter', kind: 'early', order: 40, repeatable: false },
  { id: 'season_champion', kind: 'season', order: 50, repeatable: true }, // posizione 1
  { id: 'season_podium', kind: 'season', order: 60, repeatable: true }, // posizioni 2 e 3
  { id: 'season_top10', kind: 'season', order: 70, repeatable: true }, // posizioni da 4 a 10
  { id: 'minutes_100k', kind: 'milestone', order: 80, repeatable: false },
  { id: 'minutes_10k', kind: 'milestone', order: 90, repeatable: false },
  { id: 'minutes_1k', kind: 'milestone', order: 100, repeatable: false },
  { id: 'streak_100', kind: 'milestone', order: 110, repeatable: false },
  { id: 'streak_30', kind: 'milestone', order: 120, repeatable: false },
  { id: 'streak_7', kind: 'milestone', order: 130, repeatable: false },
  { id: 'curator_1k', kind: 'milestone', order: 134, repeatable: false }, // una sua playlist pubblica è arrivata a 1.000 persone che la seguono
  { id: 'curator_100', kind: 'milestone', order: 137, repeatable: false }, // ... a 100
  { id: 'curator', kind: 'milestone', order: 140, repeatable: false }, // ... a 10
  { id: 'host', kind: 'milestone', order: 150, repeatable: false }, // ha ospitato 10 stanze con almeno 3 persone
  { id: 'mover', kind: 'milestone', order: 160, repeatable: false }, // ha importato una libreria
];

const BY_ID = new Map(BADGES.map((badge) => [badge.id, badge]));
export const badgeInfo = (id) => BY_ID.get(id) ?? null;

// Soglie dei badge automatici.
export const MINUTES_BADGES = [['minutes_1k', 1_000], ['minutes_10k', 10_000], ['minutes_100k', 100_000]];
export const STREAK_BADGES = [['streak_7', 7], ['streak_30', 30], ['streak_100', 100]];
export const CURATOR_FOLLOWERS = 10;
// Il curatore cresce di livello come i minuti e i giorni di fila: 10, 100 e 1.000 persone che seguono una sua playlist.
export const CURATOR_BADGES = [['curator', 10], ['curator_100', 100], ['curator_1k', 1_000]];
export const HOST_ROOMS = 10;
export const HOST_ROOM_PEOPLE = 3;
export const MAX_FEATURED = 6;
const DEFAULT_EARLY_SUPPORTERS = 100;

/** Quanti account ricevono early_supporter: la variabile EARLY_SUPPORTERS, di base 100. */
export function earlySupporters(env) {
  const n = Number(env?.EARLY_SUPPORTERS);
  return env?.EARLY_SUPPORTERS != null && env.EARLY_SUPPORTERS !== '' && Number.isInteger(n) && n >= 0 ? n : DEFAULT_EARLY_SUPPORTERS;
}

function badgeJson(row) {
  const out = { id: row.badge_id };
  if (row.season) {
    out.season = row.season;
    out.rank = row.rank;
  }
  if (row.badge_id === 'member') out.tier = row.tier ?? 1;
  out.awarded_at = row.awarded_at;
  return out;
}

/**
 * I badge di un account come escono nel profilo: nell'ordine del catalogo, poi dal più recente.
 * Un member disdetto vale fino alla fine del periodo pagato: passata quella non si mostra più.
 */
export async function loadBadges(db, userId, now = Date.now()) {
  const { results } = await db
    .prepare('SELECT badge_id, season, rank, tier, awarded_at FROM user_badges WHERE user_id = ?1 AND (expires_at IS NULL OR expires_at > ?2)')
    .bind(userId, now)
    .all();
  return results
    .filter((row) => BY_ID.has(row.badge_id))
    .sort((a, b) => BY_ID.get(a.badge_id).order - BY_ID.get(b.badge_id).order || b.awarded_at - a.awarded_at || (a.season < b.season ? 1 : -1))
    .map(badgeJson);
}

/** Quello che serve alle viste del profilo: i badge e quelli messi in evidenza (fra quelli che ha ancora). */
export async function profileExtras(db, u, now = Date.now()) {
  const badges = await loadBadges(db, u.id, now);
  return { badges, featured: featuredOf(u, badges) };
}

/**
 * Dà (o aggiorna) il badge member col suo livello. `expires`: null finché l'abbonamento è attivo, un istante se è
 * stato disdetto ma il periodo pagato non è finito. La notifica parte solo la prima volta.
 */
export async function setMember(db, userId, tier, expires, now) {
  const existing = await db.prepare(`SELECT 1 AS x FROM user_badges WHERE user_id = ?1 AND badge_id = 'member' AND season = ''`).bind(userId).first();
  await db
    .prepare(
      `INSERT INTO user_badges (user_id, badge_id, season, rank, tier, expires_at, awarded_at) VALUES (?1, 'member', '', NULL, ?2, ?3, ?4)
       ON CONFLICT (user_id, badge_id, season) DO UPDATE SET tier = ?2, expires_at = ?3`,
    )
    .bind(userId, tier, expires, now)
    .run();
  if (!existing) await notify(db, userId, 'badge', null, 'member', { badge_id: 'member', tier }, now).run();
}

/** L'abbonamento è finito: il badge member va via (supporter resta). */
export async function removeMember(db, userId) {
  await db.batch([
    db.prepare(`DELETE FROM user_badges WHERE user_id = ?1 AND badge_id = 'member'`).bind(userId),
    db.prepare(`DELETE FROM notifications WHERE user_id = ?1 AND kind = 'badge' AND ref = 'member'`).bind(userId),
  ]);
}

/**
 * Dà un badge (non di stagione) una volta sola, con la notifica. True se è nuovo, false se l'aveva già.
 * La notifica nasce solo quando la riga nasce: ricontrollare una soglia già passata non avvisa due volte.
 */
export async function award(db, userId, badgeId, now) {
  const row = await db
    .prepare(`INSERT OR IGNORE INTO user_badges (user_id, badge_id, season, rank, awarded_at) VALUES (?1, ?2, '', NULL, ?3) RETURNING badge_id`)
    .bind(userId, badgeId, now)
    .first();
  if (!row) return false;
  await notify(db, userId, 'badge', null, badgeId, { badge_id: badgeId }, now).run();
  return true;
}

/**
 * Le istruzioni che, dentro al batch della verifica dell'email, contano l'account fra i verificati e gli danno
 * early_supporter se è fra i primi `limit`. Tutto nella stessa transazione: il centesimo lo riceve, il
 * centounesimo no, anche con verifiche in parallelo.
 */
export function earlySupporterStatements(db, userId, limit, now) {
  const among = `(SELECT value FROM counters WHERE key = 'verified_accounts') <= ?3`;
  return [
    db.prepare(`INSERT INTO counters (key, value) VALUES ('verified_accounts', 1) ON CONFLICT (key) DO UPDATE SET value = value + 1`),
    db
      .prepare(`INSERT OR IGNORE INTO user_badges (user_id, badge_id, season, rank, awarded_at) SELECT ?1, 'early_supporter', '', NULL, ?2 WHERE ${among}`)
      .bind(userId, now, limit),
    db
      .prepare(
        `INSERT INTO notifications (id, user_id, kind, from_id, ref, data, created_at)
         SELECT ?4, ?1, 'badge', NULL, 'early_supporter', '{"badge_id":"early_supporter"}', ?2 WHERE ${among}`,
      )
      .bind(userId, now, limit, crypto.randomUUID()),
  ];
}

/**
 * Controlla `featured_badges` di un PATCH: fino a 6 { id, season? } fra i badge che la persona ha davvero.
 * `owned`: quelli di loadBadges. Restituisce l'elenco ripulito.
 */
export function checkFeatured(raw, owned) {
  const fail = (message) => invalid('featured_badges', message);
  if (!Array.isArray(raw) || raw.length > MAX_FEATURED) fail(`featured_badges must be a list of at most ${MAX_FEATURED} badges.`);
  const has = new Set(owned.map((badge) => `${badge.id}\n${badge.season ?? ''}`));
  const seen = new Set();
  return raw.map((entry) => {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry) || typeof entry.id !== 'string') fail('Every featured badge must be an object like { "id": "..." }.');
    const season = entry.season ?? '';
    if (typeof season !== 'string' || (season !== '' && !SEASON_RE.test(season))) fail('A featured badge season must look like 2026-11.');
    const key = `${entry.id}\n${season}`;
    if (!has.has(key)) fail('You can only feature badges you own.');
    if (seen.has(key)) fail('The same badge is listed twice.');
    seen.add(key);
    return season ? { id: entry.id, season } : { id: entry.id };
  });
}

/** I badge in evidenza salvati, senza quelli che la persona non ha più. */
export function featuredOf(u, owned) {
  let list = [];
  try {
    list = JSON.parse(u.featured_badges || '[]');
  } catch {}
  const has = new Set(owned.map((badge) => `${badge.id}\n${badge.season ?? ''}`));
  return list.filter((entry) => has.has(`${entry.id}\n${entry.season ?? ''}`));
}
