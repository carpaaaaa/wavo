// Cosa sta ascoltando ognuno, per gli amici. La privacy si applica qui, sul server: con la condivisione spenta o
// durante una sessione privata non si salva nulla, e l'elenco esce solo per gli amici.

import { json, noContent, readJson, invalid, checkBool, checkText } from './http.js';
import { checkSnapshot } from './tracks.js';
import { U_COLUMNS, compactFrom, sharesListening } from './users.js';
import { creditListening } from './stats.js';

// Oltre i 2 minuti senza aggiornamenti non è più «sta ascoltando» ma «ultimo ascolto».
export const PRESENCE_FRESH_MS = 2 * 60 * 1000;
// L'ultimo ascolto resta visibile una settimana, poi la riga si cancella (pulizie di ogni ora).
export const PRESENCE_KEEP_MS = 7 * 86_400_000;
const CONTEXT_KINDS = ['playlist', 'album', 'artist', 'jam', 'library'];

function checkContext(raw) {
  if (raw == null) return null;
  if (typeof raw !== 'object' || Array.isArray(raw) || !CONTEXT_KINDS.includes(raw.kind)) {
    invalid('context', `context must be an object with a kind: ${CONTEXT_KINDS.join(', ')}.`);
  }
  const context = { kind: raw.kind };
  if (raw.id != null) context.id = checkText(raw.id, 'context', 1, 200);
  if (raw.name != null) context.name = checkText(raw.name, 'context', 0, 200);
  return context;
}

export async function putPresence(c) {
  const body = await readJson(c.request);
  const track = checkSnapshot(body.track, 'track');
  const position = body.position_ms == null ? 0 : Math.round(Number(body.position_ms));
  if (!Number.isSafeInteger(position) || position < 0) invalid('position_ms', 'position_ms must be a number of milliseconds.');
  const playing = body.playing == null ? true : checkBool(body.playing, 'playing');
  const context = checkContext(body.context);
  const now = c.now;
  // Il tempo di ascolto si conta comunque, anche se qui sotto non si salva niente di quello che suona.
  await creditListening(c, playing);

  // Condivisione spenta o sessione privata: non si salva niente, e quello che c'era va via.
  if (!sharesListening(c.me, now)) {
    await c.db.prepare('DELETE FROM presence WHERE user_id = ?1').bind(c.me.id).run();
    return json({ shared: false });
  }
  await c.db
    .prepare(
      `INSERT INTO presence (user_id, track, position_ms, playing, context, updated_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
       ON CONFLICT (user_id) DO UPDATE SET track = ?2, position_ms = ?3, playing = ?4, context = ?5, updated_at = ?6`,
    )
    .bind(c.me.id, track, position, playing ? 1 : 0, context ? JSON.stringify(context) : null, now)
    .run();
  return json({ shared: true });
}

// Smette di condividere adesso. Vale anche per l'orologio dell'ascolto: si conta il tempo fino a qui, poi si ferma.
export async function deletePresence(c) {
  await creditListening(c, false);
  await c.db.prepare('DELETE FROM presence WHERE user_id = ?1').bind(c.me.id).run();
  return noContent();
}

// Per ogni amico che condivide: cosa ascolta o cosa ha ascoltato per ultimo. Solo amici: chi non lo è (o è
// bloccato, quindi non più amico) qui non compare mai. Si ricontrolla anche l'impostazione dell'amico, non solo
// l'esistenza della riga: una sessione privata partita con una scadenza la nasconde finché dura.
export async function friendsActivity(c) {
  const now = c.now;
  const { results } = await c.db
    .prepare(
      `SELECT p.track, p.position_ms, p.playing, p.context, p.updated_at, ${U_COLUMNS}
       FROM friends f JOIN users u ON u.id = f.friend_id JOIN presence p ON p.user_id = u.id
       WHERE f.user_id = ?1 AND u.share_listening = 'friends' AND (u.private_until IS NULL OR u.private_until <= ?2)
         AND p.updated_at > ?3
       ORDER BY p.updated_at DESC`,
    )
    .bind(c.me.id, now, now - PRESENCE_KEEP_MS)
    .all();
  return json({
    items: results.map((row) => ({
      user: compactFrom(row),
      track: JSON.parse(row.track),
      playing: Boolean(row.playing) && now - row.updated_at <= PRESENCE_FRESH_MS,
      position_ms: row.position_ms,
      context: row.context ? JSON.parse(row.context) : null,
      updated_at: row.updated_at,
    })),
  });
}
