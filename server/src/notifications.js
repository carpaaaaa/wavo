// Notifiche: richieste di amicizia, richieste accettate, inviti a una stanza, inviti a una playlist.
// Una notifica legata a qualcosa (ref) sparisce con quella cosa: una richiesta ritirata non lascia traccia.

import { json, noContent, readJson, checkTime, decodeCursor, pageLimit, sinceParam, page } from './http.js';
import { U_COLUMNS, compactFrom } from './users.js';

/** L'istruzione che crea una notifica per `userId`. `ref`: a cosa è legata; `data`: i dettagli per il client. */
export function notify(db, userId, kind, fromId, ref, data, now) {
  return db
    .prepare('INSERT INTO notifications (id, user_id, kind, from_id, ref, data, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)')
    .bind(crypto.randomUUID(), userId, kind, fromId, ref, JSON.stringify(data ?? {}), now);
}

/** L'istruzione che toglie le notifiche di un tipo legate a `ref`. */
export function unnotify(db, kind, ref) {
  return db.prepare('DELETE FROM notifications WHERE ref = ?1 AND kind = ?2').bind(ref, kind);
}

function notificationJson(row) {
  let data = {};
  try {
    data = JSON.parse(row.data);
  } catch {}
  return { id: row.id, kind: row.kind, from: compactFrom(row), data, created_at: row.created_at, read: row.read_at != null };
}

// Le più recenti per prime. `since`: solo quelle nate dopo quell'istante (per chiedere «cosa c'è di nuovo»).
export async function listNotifications(c) {
  const limit = pageLimit(c.url, 50, 100);
  const cursor = decodeCursor(c.url, 2);
  const since = sinceParam(c.url);
  const [rows, unread] = await c.db.batch([
    c.db
      .prepare(
        `SELECT n.id, n.kind, n.data, n.created_at, n.read_at, ${U_COLUMNS}
         FROM notifications n LEFT JOIN users u ON u.id = n.from_id
         WHERE n.user_id = ?1 AND n.created_at > ?2
           AND (?3 IS NULL OR n.created_at < ?3 OR (n.created_at = ?3 AND n.id > ?4))
         ORDER BY n.created_at DESC, n.id LIMIT ?5`,
      )
      .bind(c.me.id, since ?? -1, cursor?.[0] ?? null, cursor?.[1] ?? null, limit + 1),
    c.db.prepare('SELECT count(*) AS n FROM notifications WHERE user_id = ?1 AND read_at IS NULL').bind(c.me.id),
  ]);
  const { items, next_cursor } = page(rows.results, limit, (row) => [row.created_at, row.id]);
  return json({ items: items.map(notificationJson), next_cursor, unread: unread.results[0]?.n ?? 0 });
}

// Segna come lette tutte quelle fino a `up_to` (di base: fino a ora).
export async function readNotifications(c) {
  const body = await readJson(c.request);
  const now = Date.now();
  const upTo = body.up_to == null ? now : checkTime(body.up_to, 'up_to');
  await c.db
    .prepare('UPDATE notifications SET read_at = ?3 WHERE user_id = ?1 AND created_at <= ?2 AND read_at IS NULL')
    .bind(c.me.id, upTo, now)
    .run();
  return noContent();
}
