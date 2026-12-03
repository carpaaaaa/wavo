// Ascoltare con qualcuno: seguire la sua sessione (cosa suona e a che punto) senza entrare in una stanza e senza poter
// aggiungere niente. È diverso dalla jam (src/jams.js), dove chi ospita invita e sceglie se gli altri aggiungono brani.
//
// Chi può seguire la mia sessione lo scelgo io (privacy.listen_along): tutti, amici e chi mi segue, solo amici o
// nessuno. Serve comunque che io condivida quello che ascolto (share_listening = friends, nessuna sessione privata):
// la sessione è la riga di presence, che senza condivisione non esiste.
//
// Chi ascolta chiede la sessione ogni 10-15 secondi (GET /v1/users/:handle/session); ogni richiesta lo tiene nella
// lista di chi mi sta ascoltando, che io vedo dentro GET /v1/me/pulse e in GET /v1/me/listeners. Chi non chiede più
// da LISTENER_FRESH_MS esce dalla lista da solo. Costo: una lettura a richiesta, una scrittura al massimo ogni
// LISTENER_WRITE_GAP_MS per ascoltatore.

import { json, noContent, notFound } from './http.js';
import { normalizeHandle, HANDLE_RE } from './handles.js';
import { U_COLUMNS, compactFrom, compactUser, blockedSql, sharesListening } from './users.js';
import { presenceFreshMs } from './cadence.js';

export const LISTEN_POLICIES = ['everyone', 'friends_followers', 'friends', 'off'];
// Un ascoltatore che non chiede la sessione da tanto non è più in ascolto (l'app chiede ogni 10-15 secondi).
export const LISTENER_FRESH_MS = 45_000;
// Sotto questa distanza dall'ultima scrittura non si riscrive la riga: basta che resti dentro LISTENER_FRESH_MS.
export const LISTENER_WRITE_GAP_MS = 20_000;
// Quante persone in ascolto si elencano (il numero vero viaggia a parte).
export const MAX_LISTENERS_SHOWN = 50;
const PULSE_LISTENERS = 12;

/** Se chi guarda può seguire la sessione, secondo la scelta di chi ascolta. Il blocco si controlla prima, a parte. */
export function allowsListening(policy, isFriend, isFollower) {
  switch (policy ?? 'friends') {
    case 'everyone':
      return true;
    case 'friends_followers':
      return isFriend || isFollower;
    case 'friends':
      return isFriend;
    default:
      return false;
  }
}

// Dove è arrivato il brano adesso: la posizione salvata più il tempo passato, se suonava (mai oltre la durata).
function positionNow(row, now, playing) {
  if (!playing) return row.position_ms;
  let at = row.position_ms + Math.max(0, now - row.updated_at);
  let duration = null;
  try {
    duration = JSON.parse(row.track)?.duration_ms ?? null;
  } catch {}
  if (Number.isFinite(duration) && duration > 0) at = Math.min(at, duration);
  return at;
}

function sessionJson(row, now, freshMs) {
  const playing = Boolean(row.playing) && now - row.updated_at <= freshMs;
  return {
    track: JSON.parse(row.track),
    playing,
    position_ms: positionNow(row, now, playing),
    context: row.context ? JSON.parse(row.context) : null,
    updated_at: row.updated_at,
  };
}

// La persona da ascoltare, se chi chiede può farlo adesso. In ogni altro caso 404, sempre lo stesso: non esiste, c'è
// un blocco, non lo permette, non condivide, non sta ascoltando. Non si deve poter capire quale dei casi.
async function listenable(c, rawHandle) {
  const handle = normalizeHandle(rawHandle);
  if (!handle || !HANDLE_RE.test(handle)) notFound();
  const now = c.now;
  const row = await c.db
    .prepare(
      `SELECT u.id, u.handle, u.display_name, u.avatar, u.accent, u.listen_along,
         p.track, p.position_ms, p.playing, p.context, p.updated_at,
         EXISTS (SELECT 1 FROM friends f WHERE f.user_id = ?2 AND f.friend_id = u.id) AS is_friend,
         EXISTS (SELECT 1 FROM follows fo WHERE fo.follower_id = ?2 AND fo.followee_id = u.id) AS is_follower,
         (SELECT l.seen_at FROM listeners l WHERE l.host_id = u.id AND l.listener_id = ?2) AS my_seen,
         (SELECT count(*) FROM listeners l WHERE l.host_id = u.id AND l.seen_at > ?4) AS listening,
         ${blockedSql('?2', 'u.id')} AS blocked
       FROM users u JOIN presence p ON p.user_id = u.id
       WHERE u.handle = ?1 AND u.email_verified = 1 AND u.id != ?2
         AND u.share_listening = 'friends' AND (u.private_until IS NULL OR u.private_until <= ?3)
         AND p.updated_at > ?5`,
    )
    .bind(handle, c.me.id, now, now - LISTENER_FRESH_MS, now - presenceFreshMs(c.env))
    .first();
  if (!row || row.blocked) notFound();
  if (!allowsListening(row.listen_along, Boolean(row.is_friend), Boolean(row.is_follower))) notFound();
  return row;
}

// GET /v1/users/:handle/session: cosa suona chi ascolto e a che punto, e quante persone lo stanno ascoltando (io
// compreso). Mi tiene nella sua lista di chi ascolta; seguire qualcun altro mi toglie da quella di prima.
export async function getSession(c, rawHandle) {
  const row = await listenable(c, rawHandle);
  const now = c.now;
  const fresh = row.my_seen != null && row.my_seen > now - LISTENER_FRESH_MS;
  let listening = row.listening;
  if (!fresh || now - row.my_seen >= LISTENER_WRITE_GAP_MS) {
    await c.db.batch([
      // si ascolta una persona alla volta
      c.db.prepare('DELETE FROM listeners WHERE listener_id = ?1 AND host_id != ?2').bind(c.me.id, row.id),
      c.db
        .prepare(
          `INSERT INTO listeners (host_id, listener_id, started_at, seen_at) VALUES (?1, ?2, ?3, ?3)
           ON CONFLICT (host_id, listener_id) DO UPDATE SET
             started_at = CASE WHEN listeners.seen_at <= ?4 THEN ?3 ELSE listeners.started_at END, seen_at = ?3`,
        )
        .bind(row.id, c.me.id, now, now - LISTENER_FRESH_MS),
    ]);
    if (!fresh) listening += 1;
  }
  return json({
    host: compactUser(row),
    ...sessionJson(row, now, presenceFreshMs(c.env)),
    listeners: listening,
  });
}

// DELETE /v1/users/:handle/session: smetto di ascoltare. Esco dalla sua lista subito. 204 anche se non c'ero.
export async function leaveSession(c, rawHandle) {
  const handle = normalizeHandle(rawHandle);
  if (handle && HANDLE_RE.test(handle)) {
    await c.db
      .prepare('DELETE FROM listeners WHERE listener_id = ?1 AND host_id = (SELECT id FROM users WHERE handle = ?2)')
      .bind(c.me.id, handle)
      .run();
  }
  return noContent();
}

// Chi mi sta ascoltando adesso, dal primo arrivato: persone (fino a `max`) e il numero vero. Solo se condivido ancora:
// con la condivisione spenta o una sessione privata la mia sessione non c'è, e nessuno la sta seguendo.
async function myListeners(c, max) {
  if (!sharesListening(c.me, c.now)) return { count: 0, people: [] };
  const { results } = await c.db
    .prepare(
      `SELECT l.started_at, ${U_COLUMNS}, count(*) OVER () AS total
       FROM listeners l JOIN users u ON u.id = l.listener_id
       WHERE l.host_id = ?1 AND l.seen_at > ?2
       ORDER BY l.started_at, u.id LIMIT ?3`,
    )
    .bind(c.me.id, c.now - LISTENER_FRESH_MS, max)
    .all();
  return {
    count: results[0]?.total ?? 0,
    people: results.map((row) => ({ user: compactFrom(row), since: row.started_at })),
  };
}

// GET /v1/me/listeners: { count, items: [{ user, since }] }.
export async function listListeners(c) {
  const { count, people } = await myListeners(c, MAX_LISTENERS_SHOWN);
  return json({ count, items: people });
}

/** Per GET /v1/me/pulse: { count, people } con le prime persone. */
export const pulseListeners = (c) => myListeners(c, PULSE_LISTENERS);

/**
 * Per il profilo visto da un altro (GET /v1/users/:handle): `can_listen_along` se chi guarda può seguire la sessione
 * adesso, e `now_playing` anche a chi non è amico quando la persona ha aperto l'ascolto a lui. `u` è la riga di
 * visibleUser (src/profile.js), `live` quello che liveFields ha già letto per gli amici.
 */
export async function listenAlongFields(c, u, relation, live) {
  if (relation === 'self') return { can_listen_along: false };
  const allowed = sharesListening(u, c.now) && allowsListening(u.listen_along, Boolean(u.is_friend), Boolean(u.i_follow));
  if (!allowed) return { can_listen_along: false };
  if (relation === 'friend') return { can_listen_along: Boolean(live.now_playing?.playing) };
  const row = await c.db
    .prepare('SELECT track, position_ms, playing, context, updated_at FROM presence WHERE user_id = ?1 AND updated_at > ?2')
    .bind(u.id, c.now - presenceFreshMs(c.env))
    .first();
  if (!row) return { can_listen_along: false };
  const session = sessionJson(row, c.now, presenceFreshMs(c.env));
  return {
    can_listen_along: session.playing,
    now_playing: { track: session.track, playing: session.playing, position_ms: row.position_ms, context: session.context, updated_at: row.updated_at },
  };
}

/** Le istruzioni per un blocco fra `a` e `b` (src/friends.js): nessuno dei due resta ad ascoltare l'altro. */
export const sessionBlockStatements = (db, a, b) => [
  db.prepare('DELETE FROM listeners WHERE (host_id = ?1 AND listener_id = ?2) OR (host_id = ?2 AND listener_id = ?1)').bind(a, b),
];

/** Le istruzioni per un account eliminato (src/accounts.js). */
export const sessionWipeStatements = (db, id) => [db.prepare('DELETE FROM listeners WHERE host_id = ?1 OR listener_id = ?1').bind(id)];

/** L'istruzione di pulizia (src/maintenance.js): le righe di chi non ascolta più. */
export const LISTENER_CLEANUP = 'DELETE FROM listeners WHERE seen_at < ?1';
