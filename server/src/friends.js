// Amicizie e blocchi. L'amicizia è reciproca: uno chiede, l'altro accetta. Un blocco toglie l'amicizia e nasconde
// tutto nei due versi; chi è bloccato riceve le stesse risposte che avrebbe se l'altro non esistesse.

import { fail, json, noContent, notFound, readJson, checkUuid } from './http.js';
import { normalizeHandle, HANDLE_RE } from './handles.js';
import { compactUser, compactFrom, U_COLUMNS, blockedBetween, areFriends } from './users.js';
import { notify, unnotify } from './notifications.js';
import { LIVE_COLUMNS, liveOf } from './live.js';
import { blockStatements } from './follows.js';

export const MAX_FRIENDS = 1000;
const MAX_PENDING = 200;
const MAX_BLOCKS = 1000;

// L'elenco degli amici porta anche lo stato scritto e la nota veloce di ognuno (src/live.js).
const friendJson = (row, now) => ({ ...compactFrom(row), since: row.created_at, ...liveOf(row, now) });
const requestJson = (row) => ({ id: row.id, user: compactFrom(row), created_at: row.created_at });

export async function listFriends(c) {
  const [friends, incoming, outgoing] = await c.db.batch([
    c.db
      .prepare(`SELECT f.created_at, ${U_COLUMNS}, ${LIVE_COLUMNS} FROM friends f JOIN users u ON u.id = f.friend_id WHERE f.user_id = ?1 ORDER BY u.name_key, u.handle`)
      .bind(c.me.id),
    c.db
      .prepare(`SELECT r.id, r.created_at, ${U_COLUMNS} FROM friend_requests r JOIN users u ON u.id = r.from_id WHERE r.to_id = ?1 ORDER BY r.created_at DESC`)
      .bind(c.me.id),
    c.db
      .prepare(`SELECT r.id, r.created_at, ${U_COLUMNS} FROM friend_requests r JOIN users u ON u.id = r.to_id WHERE r.from_id = ?1 ORDER BY r.created_at DESC`)
      .bind(c.me.id),
  ]);
  return json({
    friends: friends.results.map((row) => friendJson(row, c.now)),
    incoming: incoming.results.map(requestJson),
    outgoing: outgoing.results.map(requestJson),
  });
}

async function friendCount(db, userId) {
  return (await db.prepare('SELECT count(*) AS n FROM friends WHERE user_id = ?1').bind(userId).first()).n;
}

// Le istruzioni che fanno diventare amici `a` e `b` e chiudono la richiesta `requestId` (di `a` verso `b`).
function befriend(db, a, b, requestId, now) {
  return [
    db.prepare('INSERT OR IGNORE INTO friends (user_id, friend_id, created_at) VALUES (?1, ?2, ?3)').bind(a, b, now),
    db.prepare('INSERT OR IGNORE INTO friends (user_id, friend_id, created_at) VALUES (?1, ?2, ?3)').bind(b, a, now),
    db.prepare('DELETE FROM friend_requests WHERE (from_id = ?1 AND to_id = ?2) OR (from_id = ?2 AND to_id = ?1)').bind(a, b),
    unnotify(db, 'friend_request', requestId),
    // A chi aveva chiesto arriva la notizia che è stato accettato.
    notify(db, a, 'friend_accepted', b, null, {}, now),
  ];
}

async function ensureSpace(db, userIds) {
  for (const id of userIds) {
    if ((await friendCount(db, id)) >= MAX_FRIENDS) fail(409, 'friends_full', `Limit reached: at most ${MAX_FRIENDS} friends per account.`);
  }
}

export async function requestFriend(c) {
  const body = await readJson(c.request);
  const handle = normalizeHandle(body.handle);
  const missing = () => notFound('No one has this handle.');
  if (!handle || !HANDLE_RE.test(handle)) missing();
  const target = await c.db.prepare('SELECT * FROM users WHERE handle = ?1 AND email_verified = 1').bind(handle).first();
  if (!target) missing();
  if (target.id === c.me.id) fail(400, 'self_request', 'You cannot add yourself.');
  if (await blockedBetween(c.db, c.me.id, target.id)) missing();
  if (await areFriends(c.db, c.me.id, target.id)) fail(409, 'already_friends', 'You are already friends.');
  const now = Date.now();

  // Chi chiede a qualcuno che gli aveva già chiesto accetta subito: lo volevano tutti e due.
  const theirs = await c.db.prepare('SELECT id FROM friend_requests WHERE from_id = ?1 AND to_id = ?2').bind(target.id, c.me.id).first();
  if (theirs) {
    await ensureSpace(c.db, [c.me.id, target.id]);
    await c.db.batch(befriend(c.db, target.id, c.me.id, theirs.id, now));
    return json({ status: 'friends', friend: { ...compactUser(target), since: now } });
  }

  const mine = await c.db.prepare('SELECT id, created_at FROM friend_requests WHERE from_id = ?1 AND to_id = ?2').bind(c.me.id, target.id).first();
  if (mine) return json({ status: 'pending', request: { id: mine.id, user: compactUser(target), created_at: mine.created_at } });

  // L'impostazione di chi riceve: nessuno, solo amici di amici, o tutti.
  const closed = () => fail(403, 'requests_closed', 'This person is not accepting friend requests.');
  if (target.friend_requests === 'nobody') closed();
  if (target.friend_requests === 'friends_of_friends') {
    const mutual = await c.db
      .prepare('SELECT 1 AS x FROM friends a JOIN friends b ON b.user_id = a.friend_id WHERE a.user_id = ?1 AND b.friend_id = ?2 LIMIT 1')
      .bind(c.me.id, target.id)
      .first();
    if (!mutual) closed();
  }
  const pending = await c.db.prepare('SELECT count(*) AS n FROM friend_requests WHERE from_id = ?1').bind(c.me.id).first();
  if (pending.n >= MAX_PENDING) fail(409, 'requests_full', `Limit reached: at most ${MAX_PENDING} pending requests.`);
  await ensureSpace(c.db, [c.me.id]);

  const id = crypto.randomUUID();
  await c.db.batch([
    c.db.prepare('INSERT INTO friend_requests (id, from_id, to_id, created_at) VALUES (?1, ?2, ?3, ?4)').bind(id, c.me.id, target.id, now),
    notify(c.db, target.id, 'friend_request', c.me.id, id, { request_id: id }, now),
  ]);
  return json({ status: 'pending', request: { id, user: compactUser(target), created_at: now } }, 201);
}

export async function acceptRequest(c, rawId) {
  const id = String(rawId || '').toLowerCase();
  const request = await c.db
    .prepare(`SELECT r.id, r.from_id, ${U_COLUMNS} FROM friend_requests r JOIN users u ON u.id = r.from_id WHERE r.id = ?1 AND r.to_id = ?2`)
    .bind(id, c.me.id)
    .first();
  if (!request) notFound('Request not found.');
  await ensureSpace(c.db, [c.me.id, request.from_id]);
  const now = Date.now();
  await c.db.batch(befriend(c.db, request.from_id, c.me.id, request.id, now));
  return json({ friend: { ...compactFrom(request), since: now } });
}

// Rifiutare (chi l'ha ricevuta) e ritirare (chi l'ha mandata): la richiesta sparisce, senza notifiche.
async function dropRequest(c, rawId, column) {
  const id = String(rawId || '').toLowerCase();
  const [deleted] = await c.db.batch([
    c.db.prepare(`DELETE FROM friend_requests WHERE id = ?1 AND ${column} = ?2`).bind(id, c.me.id),
    c.db.prepare(`DELETE FROM notifications WHERE ref = ?1 AND kind = 'friend_request' AND (user_id = ?2 OR from_id = ?2)`).bind(id, c.me.id),
  ]);
  if (deleted.meta.changes === 0) notFound('Request not found.');
  return noContent();
}

export const declineRequest = (c, id) => dropRequest(c, id, 'to_id');
export const withdrawRequest = (c, id) => dropRequest(c, id, 'from_id');

// Le istruzioni che tolgono a ognuno dei due il posto di collaboratore nelle playlist dell'altro: si collabora
// solo fra amici.
function uncollaborate(db, a, b) {
  return db
    .prepare(
      `DELETE FROM playlist_collaborators
       WHERE (user_id = ?1 AND playlist_id IN (SELECT id FROM playlists WHERE owner_id = ?2))
          OR (user_id = ?2 AND playlist_id IN (SELECT id FROM playlists WHERE owner_id = ?1))`,
    )
    .bind(a, b);
}

export async function removeFriend(c, rawId) {
  const other = String(rawId || '').toLowerCase();
  const [removed] = await c.db.batch([
    c.db.prepare('DELETE FROM friends WHERE (user_id = ?1 AND friend_id = ?2) OR (user_id = ?2 AND friend_id = ?1)').bind(c.me.id, other),
    uncollaborate(c.db, c.me.id, other),
    c.db
      // anche l'avviso di un Year in music condiviso (src/recaps.js): chi non è più amico non deve saperne niente
      .prepare(`DELETE FROM notifications WHERE kind IN ('playlist_invite', 'recap_shared') AND ((user_id = ?1 AND from_id = ?2) OR (user_id = ?2 AND from_id = ?1))`)
      .bind(c.me.id, other),
  ]);
  if (removed.meta.changes === 0) notFound('This person is not among your friends.');
  return noContent();
}

// ---------- Blocchi ----------

export async function listBlocks(c) {
  const { results } = await c.db
    .prepare(`SELECT b.created_at, ${U_COLUMNS} FROM blocks b JOIN users u ON u.id = b.blocked_id WHERE b.user_id = ?1 ORDER BY b.created_at DESC`)
    .bind(c.me.id)
    .all();
  return json({ items: results.map((row) => ({ user: compactFrom(row), created_at: row.created_at })) });
}

export async function addBlock(c) {
  const body = await readJson(c.request);
  const other = checkUuid(body.user_id, 'user_id');
  if (other === c.me.id) fail(400, 'self_block', 'You cannot block yourself.');
  const target = await c.db.prepare('SELECT id FROM users WHERE id = ?1 AND email_verified = 1').bind(other).first();
  if (!target) notFound('User not found.');
  const count = await c.db.prepare('SELECT count(*) AS n FROM blocks WHERE user_id = ?1').bind(c.me.id).first();
  if (count.n >= MAX_BLOCKS) fail(409, 'blocks_full', `Limit reached: at most ${MAX_BLOCKS} blocked accounts.`);
  const me = c.me.id;
  const ownedBy = (param) => `(SELECT id FROM playlists WHERE owner_id = ${param})`;
  await c.db.batch([
    c.db.prepare('INSERT OR IGNORE INTO blocks (user_id, blocked_id, created_at) VALUES (?1, ?2, ?3)').bind(me, other, Date.now()),
    // Via l'amicizia, le richieste in sospeso, le notifiche fra i due, le collaborazioni e le playlist seguite.
    c.db.prepare('DELETE FROM friends WHERE (user_id = ?1 AND friend_id = ?2) OR (user_id = ?2 AND friend_id = ?1)').bind(me, other),
    c.db.prepare('DELETE FROM friend_requests WHERE (from_id = ?1 AND to_id = ?2) OR (from_id = ?2 AND to_id = ?1)').bind(me, other),
    c.db.prepare('DELETE FROM notifications WHERE (user_id = ?1 AND from_id = ?2) OR (user_id = ?2 AND from_id = ?1)').bind(me, other),
    uncollaborate(c.db, me, other),
    c.db
      .prepare(
        `DELETE FROM playlist_follows
         WHERE (user_id = ?1 AND playlist_id IN ${ownedBy('?2')}) OR (user_id = ?2 AND playlist_id IN ${ownedBy('?1')})`,
      )
      .bind(me, other),
    c.db
      .prepare('UPDATE playlists SET followers = (SELECT count(*) FROM playlist_follows pf WHERE pf.playlist_id = playlists.id) WHERE owner_id IN (?1, ?2)')
      .bind(me, other),
    // E chi seguiva chi, con i numeri, e le reazioni fra i due (src/follows.js).
    ...blockStatements(c.db, me, other),
  ]);
  return noContent();
}

export async function removeBlock(c, rawId) {
  await c.db.prepare('DELETE FROM blocks WHERE user_id = ?1 AND blocked_id = ?2').bind(c.me.id, String(rawId || '').toLowerCase()).run();
  return noContent();
}
