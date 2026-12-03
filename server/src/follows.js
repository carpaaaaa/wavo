// Seguire una persona senza essere amici: a senso unico, come su Instagram. Chi segue vede del profilo solo quello
// che il profilo mostra a tutti; quello che ascolta resta degli amici (src/presence.js), salvo la reazione ai brani
// che la persona apre ai follower (src/reactions.js).
//
// I numeri stanno su users (followers_count, following_count) e si muovono nello stesso batch della riga in follows:
// un conto sulle righe a ogni visita al profilo costerebbe quanto i follower. Ogni istruzione che cambia un numero
// è protetta da EXISTS/NOT EXISTS sulla riga, così una richiesta ripetuta o due insieme non lo falsano.

import { fail, json, noContent, notFound, readJson, checkChoice, checkBool, countOrFail, rateLimit, decodeCursor, pageLimit, page, DAY_MS } from './http.js';
import { normalizeHandle, HANDLE_RE } from './handles.js';
import { compactFrom, U_COLUMNS, blockedSql } from './users.js';
import { REACTION_POLICIES } from './reactions.js';
import { LISTEN_POLICIES, sessionBlockStatements, sessionWipeStatements } from './session.js';

export const MAX_FOLLOWING = 1000;
// Nuovi «segui» per account al giorno: chi segue e smette in giro costa scritture a tutti.
export const DAILY_FOLLOWS = 200;
export const FOLLOW_POLICIES = ['everyone', 'nobody'];

// ---------- Impostazioni di riservatezza (PATCH /v1/me, privacy) ----------

/** Le impostazioni di questo modulo e delle reazioni, lette da `raw` (privacy del PATCH). Una chiave in più non c'è. */
export function socialPrivacy(raw) {
  const out = {};
  if ('follow_policy' in raw) out.follow_policy = checkChoice(raw.follow_policy, 'follow_policy', FOLLOW_POLICIES);
  if ('show_follow_counts' in raw) out.show_follow_counts = checkBool(raw.show_follow_counts, 'show_follow_counts') ? 1 : 0;
  if ('song_reactions' in raw) out.song_reactions = checkChoice(raw.song_reactions, 'song_reactions', REACTION_POLICIES);
  // Chi può seguire la mia sessione (src/session.js).
  if ('listen_along' in raw) out.listen_along = checkChoice(raw.listen_along, 'listen_along', LISTEN_POLICIES);
  return out;
}

/** I numeri sul mio profilo, per `counts` di GET /v1/me. */
export const socialCounts = (u) => ({ followers: u.followers_count ?? 0, following: u.following_count ?? 0 });

/**
 * Quello che il profilo pubblico aggiunge: i numeri (nulli se la persona li nasconde, a parte a lei) e cosa sono
 * l'uno per l'altro. `u` è la riga di visibleUser (src/profile.js), con i_follow e follows_me.
 */
export function followView(u, viewerId) {
  const self = u.id === viewerId;
  const shown = self || Boolean(u.show_follow_counts ?? 1);
  return {
    followers: shown ? (u.followers_count ?? 0) : null,
    following: shown ? (u.following_count ?? 0) : null,
    follow: {
      following: Boolean(u.i_follow),
      follows_you: Boolean(u.follows_me),
      can_follow: !self && (u.follow_policy ?? 'everyone') === 'everyone',
    },
  };
}

// ---------- Segui e smetti ----------

// La persona a cui ci si riferisce: 404 se non esiste, non è verificata o c'è un blocco (in un verso o nell'altro).
async function target(c, rawHandle) {
  const handle = normalizeHandle(rawHandle);
  if (!handle || !HANDLE_RE.test(handle)) notFound('No one has this handle.');
  const row = await c.db
    .prepare(
      `SELECT u.id, u.follow_policy, u.show_follow_counts, ${blockedSql('?2', 'u.id')} AS blocked
       FROM users u WHERE u.handle = ?1 AND u.email_verified = 1`,
    )
    .bind(handle, c.me.id)
    .first();
  if (!row || row.blocked) notFound('No one has this handle.');
  return row;
}

const exists = '(SELECT 1 FROM follows WHERE follower_id = ?1 AND followee_id = ?2)';

// PUT /v1/users/:handle/follow. Già seguita: 204 senza scrivere niente.
export async function follow(c, rawHandle) {
  await rateLimit(c.env.RL_SOCIAL, c.me.id);
  const t = await target(c, rawHandle);
  if (t.id === c.me.id) fail(400, 'self_follow', 'You cannot follow yourself.');
  const already = await c.db.prepare(`SELECT 1 AS x FROM follows WHERE follower_id = ?1 AND followee_id = ?2`).bind(c.me.id, t.id).first();
  if (already) return noContent();
  if ((t.follow_policy ?? 'everyone') !== 'everyone') fail(403, 'follows_closed', 'This person is not accepting followers.');
  if ((c.me.following_count ?? 0) >= MAX_FOLLOWING) fail(409, 'following_full', `Limit reached: you can follow at most ${MAX_FOLLOWING} people.`);
  const now = c.now;
  await countOrFail(c.db, `follows:${c.me.id}`, DAILY_FOLLOWS, DAY_MS, now);
  await c.db.batch([
    c.db.prepare(`UPDATE users SET followers_count = followers_count + 1 WHERE id = ?2 AND NOT EXISTS ${exists}`).bind(c.me.id, t.id),
    c.db.prepare(`UPDATE users SET following_count = following_count + 1 WHERE id = ?1 AND NOT EXISTS ${exists}`).bind(c.me.id, t.id),
    // Una sola notifica da leggere per persona: chi segue mentre quella aspetta ne aumenta il conto e passa in primo piano.
    c.db
      .prepare(
        `INSERT INTO notifications (id, user_id, kind, from_id, ref, data, created_at)
         SELECT ?3, ?2, 'follow', ?1, NULL, json_object('count', 1, 'since', ?4), ?4
         WHERE NOT EXISTS ${exists}
         ON CONFLICT (user_id) WHERE kind = 'follow' AND read_at IS NULL DO UPDATE SET
           from_id = excluded.from_id,
           created_at = excluded.created_at,
           data = json_set(notifications.data, '$.count', json_extract(notifications.data, '$.count') + 1)`,
      )
      .bind(c.me.id, t.id, crypto.randomUUID(), now),
    c.db.prepare('INSERT OR IGNORE INTO follows (follower_id, followee_id, created_at) VALUES (?1, ?2, ?3)').bind(c.me.id, t.id, now),
  ]);
  return noContent();
}

/**
 * Le istruzioni che tolgono il «segui» di `followerId` verso `followeeId`, nate a `since`: i due numeri, la parte
 * che quel «segui» aveva nella notifica ancora da leggere (se il «segui» è arrivato dopo l'inizio di quella
 * notifica ne fa parte: il conto scende, e chi risulta ultimo è l'ultimo che c'è ancora; se non resta nessuno la
 * notifica sparisce) e la riga. Chi segue e smette prima che si legga non lascia traccia.
 */
export function unfollowStatements(db, followerId, followeeId, since) {
  return [
    db.prepare(`UPDATE users SET followers_count = max(followers_count - 1, 0) WHERE id = ?2 AND EXISTS ${exists}`).bind(followerId, followeeId),
    db.prepare(`UPDATE users SET following_count = max(following_count - 1, 0) WHERE id = ?1 AND EXISTS ${exists}`).bind(followerId, followeeId),
    db
      .prepare(
        `UPDATE notifications SET
           data = json_set(data, '$.count', json_extract(data, '$.count') - 1),
           from_id = (SELECT f.follower_id FROM follows f
                      WHERE f.followee_id = ?2 AND f.follower_id != ?1 AND f.created_at >= json_extract(notifications.data, '$.since')
                      ORDER BY f.created_at DESC LIMIT 1)
         WHERE user_id = ?2 AND kind = 'follow' AND read_at IS NULL AND json_extract(data, '$.since') <= ?3 AND EXISTS ${exists}`,
      )
      .bind(followerId, followeeId, since),
    db
      .prepare(
        `DELETE FROM notifications WHERE user_id = ?1 AND kind = 'follow' AND read_at IS NULL
           AND (json_extract(data, '$.count') <= 0 OR from_id IS NULL)`,
      )
      .bind(followeeId),
    db.prepare('DELETE FROM follows WHERE follower_id = ?1 AND followee_id = ?2').bind(followerId, followeeId),
  ];
}

async function drop(c, followerId, followeeId) {
  const row = await c.db.prepare('SELECT created_at FROM follows WHERE follower_id = ?1 AND followee_id = ?2').bind(followerId, followeeId).first();
  if (!row) return;
  await c.db.batch(unfollowStatements(c.db, followerId, followeeId, row.created_at));
}

// DELETE /v1/users/:handle/follow
export async function unfollow(c, rawHandle) {
  await rateLimit(c.env.RL_SOCIAL, c.me.id);
  const t = await target(c, rawHandle);
  await drop(c, c.me.id, t.id);
  return noContent();
}

// DELETE /v1/me/followers/:user_id: toglie uno dai miei follower, senza avvisarlo.
export async function removeFollower(c, rawId) {
  await rateLimit(c.env.RL_SOCIAL, c.me.id);
  await drop(c, String(rawId || '').toLowerCase(), c.me.id);
  return noContent();
}

// ---------- Elenchi ----------

// Chi mi segue (followers) o chi segue la persona (following), dal più recente. Chi ha nascosto i numeri non mostra
// nemmeno le liste, a parte a se stesso. I bloccati non compaiono.
async function list(c, rawHandle, direction) {
  const t = await target(c, rawHandle);
  const limit = pageLimit(c.url, 50, 100);
  const cursor = decodeCursor(c.url, 2);
  if (t.id !== c.me.id && !(t.show_follow_counts ?? 1)) return json({ items: [], next_cursor: null });
  const followers = direction === 'followers';
  const { results } = await c.db
    .prepare(
      `SELECT f.created_at, ${U_COLUMNS},
         EXISTS (SELECT 1 FROM follows mine WHERE mine.follower_id = ?2 AND mine.followee_id = u.id) AS i_follow
       FROM follows f JOIN users u ON u.id = ${followers ? 'f.follower_id' : 'f.followee_id'}
       WHERE ${followers ? 'f.followee_id' : 'f.follower_id'} = ?1 AND NOT ${blockedSql('?2', 'u.id')}
         AND (?3 IS NULL OR f.created_at < ?3 OR (f.created_at = ?3 AND u.id > ?4))
       ORDER BY f.created_at DESC, u.id LIMIT ?5`,
    )
    .bind(t.id, c.me.id, cursor?.[0] ?? null, cursor?.[1] ?? null, limit + 1)
    .all();
  const { items, next_cursor } = page(results, limit, (row) => [row.created_at, row.u_id]);
  return json({ items: items.map((row) => ({ ...compactFrom(row), since: row.created_at, following: Boolean(row.i_follow) })), next_cursor });
}

export const listFollowers = (c, handle) => list(c, handle, 'followers');
export const listFollowing = (c, handle) => list(c, handle, 'following');

// ---------- Blocchi e account eliminati ----------

/** Le istruzioni per `addBlock` (src/friends.js): i «segui» fra le due persone, in tutti e due i versi, e i numeri. */
export function blockStatements(db, a, b) {
  const both = '(follower_id = ?1 AND followee_id = ?2) OR (follower_id = ?2 AND followee_id = ?1)';
  return [
    db.prepare(`UPDATE users SET followers_count = max(followers_count - 1, 0) WHERE id = ?2 AND EXISTS (SELECT 1 FROM follows WHERE follower_id = ?1 AND followee_id = ?2)`).bind(a, b),
    db.prepare(`UPDATE users SET followers_count = max(followers_count - 1, 0) WHERE id = ?1 AND EXISTS (SELECT 1 FROM follows WHERE follower_id = ?2 AND followee_id = ?1)`).bind(a, b),
    db.prepare(`UPDATE users SET following_count = max(following_count - 1, 0) WHERE id = ?1 AND EXISTS (SELECT 1 FROM follows WHERE follower_id = ?1 AND followee_id = ?2)`).bind(a, b),
    db.prepare(`UPDATE users SET following_count = max(following_count - 1, 0) WHERE id = ?2 AND EXISTS (SELECT 1 FROM follows WHERE follower_id = ?2 AND followee_id = ?1)`).bind(a, b),
    db.prepare(`DELETE FROM follows WHERE ${both}`).bind(a, b),
    db.prepare(`DELETE FROM song_reactions WHERE (reactor_id = ?1 AND target_id = ?2) OR (reactor_id = ?2 AND target_id = ?1)`).bind(a, b),
    ...sessionBlockStatements(db, a, b),
  ];
}

/** Le istruzioni per `wipeAccount` (src/accounts.js): tutto quello che questo modulo, le reazioni e il registro delle playlist sanno dell'account. */
export function wipeStatements(db, id) {
  return [
    db.prepare('UPDATE users SET followers_count = max(followers_count - 1, 0) WHERE id IN (SELECT followee_id FROM follows WHERE follower_id = ?1)').bind(id),
    db.prepare('UPDATE users SET following_count = max(following_count - 1, 0) WHERE id IN (SELECT follower_id FROM follows WHERE followee_id = ?1)').bind(id),
    db.prepare('DELETE FROM follows WHERE follower_id = ?1 OR followee_id = ?1').bind(id),
    db.prepare('DELETE FROM song_reactions WHERE reactor_id = ?1 OR target_id = ?1').bind(id),
    ...sessionWipeStatements(db, id),
    // Il registro delle sue playlist va via con loro (prima che si cancellino); nelle altre il suo nome si toglie.
    db.prepare('DELETE FROM playlist_activity WHERE playlist_id IN (SELECT id FROM playlists WHERE owner_id = ?1)').bind(id),
    db.prepare('DELETE FROM playlist_activity WHERE subject_id = ?1').bind(id),
    db.prepare('UPDATE playlist_activity SET actor_id = NULL WHERE actor_id = ?1').bind(id),
    db.prepare('DELETE FROM rate_limits WHERE key = ?1').bind(`follows:${id}`),
  ];
}
