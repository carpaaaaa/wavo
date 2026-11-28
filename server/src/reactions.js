// Reazioni al brano che qualcuno sta ascoltando. Una persona può reagire (con uno degli otto segni qui sotto) al brano
// che un amico ha in questo momento sulla riga di ascolto (src/presence.js), o, se la persona lo permette, anche chi
// la segue. Una reazione per chi reagisce, per persona e per brano: si cambia o si toglie. Vive 24 ore.
//
// Costo: una reazione nuova scrive la riga e la notifica (una sola per persona e brano, «Ben e altri 2 hanno reagito»,
// che ne tiene il conto); cambiarla o toglierla riscrive solo quelle; le righe vecchie le toglie la pulizia di ogni ora.
// Niente di tutto questo parte da un controllo periodico: i numeri ricevuti viaggiano dentro `GET /v1/me/pulse`.

import { fail, json, noContent, notFound, readJson, checkChoice, rateLimit, HOUR_MS } from './http.js';
import { normalizeHandle, HANDLE_RE } from './handles.js';
import { checkKey } from './tracks.js';
import { PRESENCE_KEEP_MS } from './presence.js';

// Ogni id ha un disegno piatto sul client; per chi non ne ha uno, il segno Unicode sta nella documentazione.
export const REACTIONS = ['love', 'fire', 'bolt', 'clap', 'headphones', 'repeat', 'drop'];
// Chi può reagire a quello che ascolto: gli amici, anche chi mi segue, o nessuno.
export const REACTION_POLICIES = ['friends', 'followers', 'off'];
export const REACTION_TTL_MS = 24 * HOUR_MS;
// Quante persone possono reagire allo stesso brano della stessa persona: tiene piccola ogni lettura.
export const MAX_REACTORS = 250;

export const reactionCutoff = (now) => now - REACTION_TTL_MS;

// Il conto della notifica, rifatto sulle righe che ci sono: ?2 la persona, ?3 il brano, ?6 l'età minima.
const TALLY = `json_object(
  'track_key', ?3, 'title', ?4, 'artist', ?5,
  'count', (SELECT count(*) FROM song_reactions r WHERE r.target_id = ?2 AND r.track_key = ?3 AND r.created_at > ?6),
  'emojis', json((SELECT json_group_object(e, n) FROM
    (SELECT r.emoji AS e, count(*) AS n FROM song_reactions r WHERE r.target_id = ?2 AND r.track_key = ?3 AND r.created_at > ?6 GROUP BY r.emoji))))`;

function brief(trackJson) {
  let track = {};
  try {
    track = JSON.parse(trackJson) ?? {};
  } catch {}
  const clip = (text) => (typeof text === 'string' ? text.slice(0, 120) : '');
  return { title: clip(track.title), artist: clip(track.artists?.[0]?.name) };
}

// La persona a cui si reagisce, se chi chiede può farlo adesso: ha quel brano sulla riga di ascolto, lo condivide, e
// chi chiede è un amico (o chi la segue, se la persona lo permette). In ogni altro caso 404, sempre lo stesso: non si
// deve poter capire cosa ascolta qualcuno provando i brani.
async function reactable(c, rawHandle, key, now) {
  const handle = normalizeHandle(rawHandle);
  if (!handle || !HANDLE_RE.test(handle)) notFound();
  const row = await c.db
    .prepare(
      `SELECT u.id, u.song_reactions, p.track,
         (SELECT r.emoji FROM song_reactions r WHERE r.target_id = u.id AND r.track_key = ?3 AND r.reactor_id = ?2 AND r.created_at > ?5) AS mine,
         (SELECT count(*) FROM song_reactions r WHERE r.target_id = u.id AND r.track_key = ?3 AND r.created_at > ?5) AS total,
         EXISTS (SELECT 1 FROM friends f WHERE f.user_id = ?2 AND f.friend_id = u.id) AS is_friend,
         EXISTS (SELECT 1 FROM follows fo WHERE fo.follower_id = ?2 AND fo.followee_id = u.id) AS is_follower
       FROM users u JOIN presence p ON p.user_id = u.id
       WHERE u.handle = ?1 AND u.email_verified = 1 AND u.id != ?2
         AND u.share_listening = 'friends' AND (u.private_until IS NULL OR u.private_until <= ?4)
         AND json_extract(p.track, '$.key') = ?3 AND p.updated_at > ?6`,
    )
    .bind(handle, c.me.id, key, now, reactionCutoff(now), now - PRESENCE_KEEP_MS)
    .first();
  if (!row) notFound();
  const policy = row.song_reactions ?? 'friends';
  const allowed = policy !== 'off' && (row.is_friend || (policy === 'followers' && row.is_follower));
  if (!allowed) notFound();
  return row;
}

// PUT /v1/users/:handle/reactions/:track_key  { emoji }
export async function putReaction(c, rawHandle, rawKey) {
  await rateLimit(c.env.RL_SOCIAL, c.me.id);
  const body = await readJson(c.request);
  const emoji = checkChoice(body.emoji, 'emoji', REACTIONS);
  const key = checkKey(rawKey, 'track_key');
  const now = c.now;
  const row = await reactable(c, rawHandle, key, now);
  if (row.mine === emoji) return json({ emoji });
  const cutoff = reactionCutoff(now);
  const { title, artist } = brief(row.track);
  if (row.mine) {
    // Cambiare segno: la riga e il conto della notifica, senza riportarla fra le nuove.
    await c.db.batch([
      c.db.prepare('UPDATE song_reactions SET emoji = ?4, created_at = ?5 WHERE target_id = ?1 AND track_key = ?2 AND reactor_id = ?3').bind(row.id, key, c.me.id, emoji, now),
      c.db.prepare(`UPDATE notifications SET data = ${TALLY} WHERE user_id = ?2 AND kind = 'song_reaction' AND ref = ?3`).bind(null, row.id, key, title, artist, cutoff),
    ]);
    return json({ emoji });
  }
  if (row.total >= MAX_REACTORS) fail(409, 'reactions_full', 'This song already has all the reactions it can hold.');
  await c.db.batch([
    c.db
      .prepare('INSERT INTO song_reactions (target_id, track_key, reactor_id, emoji, created_at) VALUES (?1, ?2, ?3, ?4, ?5) ON CONFLICT (target_id, track_key, reactor_id) DO UPDATE SET emoji = ?4, created_at = ?5')
      .bind(row.id, key, c.me.id, emoji, now),
    // Una notifica per persona e brano: chi reagisce dopo la aggiorna, la riporta fra quelle da leggere e ne diventa il mittente.
    c.db
      .prepare(
        `INSERT INTO notifications (id, user_id, kind, from_id, ref, data, created_at)
         VALUES (?1, ?2, 'song_reaction', ?7, ?3, ${TALLY}, ?8)
         ON CONFLICT (user_id, ref) WHERE kind = 'song_reaction' DO UPDATE SET
           from_id = excluded.from_id, created_at = excluded.created_at, read_at = NULL, data = excluded.data`,
      )
      .bind(crypto.randomUUID(), row.id, key, title, artist, cutoff, c.me.id, now),
  ]);
  return json({ emoji });
}

// DELETE /v1/users/:handle/reactions/:track_key: toglie la mia reazione. Non c'è: 204 senza scrivere.
export async function deleteReaction(c, rawHandle, rawKey) {
  await rateLimit(c.env.RL_SOCIAL, c.me.id);
  const handle = normalizeHandle(rawHandle);
  if (!handle || !HANDLE_RE.test(handle)) notFound();
  const key = checkKey(rawKey, 'track_key');
  const now = c.now;
  const mine = await c.db
    .prepare(
      `SELECT u.id, json_extract(p.track, '$.title') AS title, json_extract(p.track, '$.artists[0].name') AS artist
       FROM users u JOIN song_reactions r ON r.target_id = u.id AND r.track_key = ?3 AND r.reactor_id = ?2
       LEFT JOIN presence p ON p.user_id = u.id
       WHERE u.handle = ?1`,
    )
    .bind(handle, c.me.id, key)
    .first();
  if (!mine) return noContent();
  await c.db.batch([
    c.db.prepare('DELETE FROM song_reactions WHERE target_id = ?1 AND track_key = ?2 AND reactor_id = ?3').bind(mine.id, key, c.me.id),
    // La notifica ricontata sulle reazioni rimaste; l'ultimo che ha reagito è l'ultimo che c'è ancora; senza reazioni sparisce.
    c.db
      .prepare(
        `UPDATE notifications SET data = ${TALLY},
           from_id = (SELECT r.reactor_id FROM song_reactions r WHERE r.target_id = ?2 AND r.track_key = ?3 ORDER BY r.created_at DESC LIMIT 1)
         WHERE user_id = ?2 AND kind = 'song_reaction' AND ref = ?3`,
      )
      .bind(null, mine.id, key, String(mine.title ?? '').slice(0, 120), String(mine.artist ?? '').slice(0, 120), reactionCutoff(now)),
    c.db
      .prepare(`DELETE FROM notifications WHERE user_id = ?1 AND kind = 'song_reaction' AND ref = ?2 AND (json_extract(data, '$.count') <= 0 OR from_id IS NULL)`)
      .bind(mine.id, key),
  ]);
  return noContent();
}

/**
 * Le reazioni arrivate al brano che sto ascoltando adesso, per `GET /v1/me/pulse`: la chiave del brano e quante
 * per segno. Una sola lettura, e nessuna scrittura. Senza riga di ascolto (condivisione spenta, niente in corso): null.
 */
export async function receivedReactions(c) {
  const { results } = await c.db
    .prepare(
      `SELECT json_extract(p.track, '$.key') AS track_key, r.emoji AS emoji, count(r.reactor_id) AS n
       FROM presence p LEFT JOIN song_reactions r
         ON r.target_id = p.user_id AND r.track_key = json_extract(p.track, '$.key') AND r.created_at > ?2
       WHERE p.user_id = ?1 GROUP BY r.emoji`,
    )
    .bind(c.me.id, reactionCutoff(c.now))
    .all();
  if (!results.length) return null;
  const counts = {};
  let total = 0;
  for (const row of results) {
    if (!row.emoji) continue;
    counts[row.emoji] = row.n;
    total += row.n;
  }
  return { track_key: results[0].track_key, counts, total };
}

/** L'istruzione di pulizia: le reazioni più vecchie di 24 ore (maintenance.js). */
export const REACTION_CLEANUP = 'DELETE FROM song_reactions WHERE created_at < ?1';
