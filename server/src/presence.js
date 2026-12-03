// Cosa sta ascoltando ognuno, per gli amici. La privacy si applica qui, sul server: con la condivisione spenta o
// durante una sessione privata non si salva nulla, e l'elenco esce solo per gli amici.

import { json, noContent, readJson, invalid, checkBool, checkText } from './http.js';
import { checkSnapshot } from './tracks.js';
import { U_COLUMNS, compactFrom, sharesListening } from './users.js';
import { creditListening } from './stats.js';
import { presenceFreshMs, presenceSeconds, cadence } from './cadence.js';
import { listNotifications } from './notifications.js';
import { PRESENCE_KEEP_MS, LIVE_COLUMNS, liveOf } from './live.js';
import { receivedReactions, reactionCutoff } from './reactions.js';
import { pulseListeners } from './session.js';

// Oltre un intervallo di presenza (più un minuto) senza aggiornamenti non è più «sta ascoltando» ma «ultimo
// ascolto»: presenceFreshMs in src/cadence.js.
// L'ultimo ascolto resta visibile una settimana, poi la riga si cancella (pulizie di ogni ora): src/live.js.
export { PRESENCE_KEEP_MS };
const CONTEXT_KINDS = ['playlist', 'album', 'artist', 'jam', 'library'];
// Sotto questa distanza una chiamata identica alla precedente non scrive niente (vedi putPresence).
const MIN_GAP_MS = 4000;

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
  // Ogni risposta ripete ogni quanto chiamare: anche l'app che non è mai davanti (e non fa il controllo periodico)
  // sa quando il server ha cambiato i tempi.
  const answer = (shared) => json({ shared, presence_seconds: presenceSeconds(c.env) });

  // Una chiamata uguale a quella di prima (stesso brano, stesso stato) a meno di 4 secondi di distanza non cambia
  // niente: si risponde senza scrivere. L'app non lo fa mai (aspetta 5 secondi fra due chiamate); un client che
  // martella consumerebbe le scritture del database di tutti.
  const before = await c.db
    .prepare(
      `SELECT s.last_at, s.playing, json_extract(p.track, '$.key') AS track_key
       FROM user_stats s LEFT JOIN presence p ON p.user_id = s.user_id WHERE s.user_id = ?1`,
    )
    .bind(c.me.id)
    .first();
  const key = JSON.parse(track)?.key ?? null;
  const shares = sharesListening(c.me, now);
  // Uguale vuol dire: lo stesso brano già salvato, oppure niente da salvare (condivisione spenta) e niente salvato.
  const same = before?.track_key != null ? before.track_key === key : !shares;
  if (before && now - before.last_at >= 0 && now - before.last_at < MIN_GAP_MS && before.playing === (playing ? 1 : 0) && same) {
    return answer(shares);
  }

  // Il tempo di ascolto si conta comunque, anche se qui sotto non si salva niente di quello che suona.
  await creditListening(c, playing);

  // Condivisione spenta o sessione privata: non si salva niente, e quello che c'era va via.
  if (!shares) {
    await c.db.prepare('DELETE FROM presence WHERE user_id = ?1').bind(c.me.id).run();
    return answer(false);
  }
  await c.db
    .prepare(
      `INSERT INTO presence (user_id, track, position_ms, playing, context, updated_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
       ON CONFLICT (user_id) DO UPDATE SET track = ?2, position_ms = ?3, playing = ?4, context = ?5, updated_at = ?6`,
    )
    .bind(c.me.id, track, position, playing ? 1 : 0, context ? JSON.stringify(context) : null, now)
    .run();
  return answer(true);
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
      `SELECT p.track, p.position_ms, p.playing, p.context, p.updated_at, u.song_reactions, ${U_COLUMNS}, ${LIVE_COLUMNS},
         (SELECT r.emoji FROM song_reactions r WHERE r.reactor_id = ?1 AND r.target_id = u.id
            AND r.track_key = json_extract(p.track, '$.key') AND r.created_at > ?4) AS my_reaction
       FROM friends f JOIN users u ON u.id = f.friend_id JOIN presence p ON p.user_id = u.id
       WHERE f.user_id = ?1 AND u.share_listening = 'friends' AND (u.private_until IS NULL OR u.private_until <= ?2)
         AND p.updated_at > ?3
       ORDER BY p.updated_at DESC`,
    )
    .bind(c.me.id, now, now - PRESENCE_KEEP_MS, reactionCutoff(now))
    .all();
  return json({
    items: results.map((row) => ({
      user: compactFrom(row),
      track: JSON.parse(row.track),
      playing: Boolean(row.playing) && now - row.updated_at <= presenceFreshMs(c.env),
      position_ms: row.position_ms,
      context: row.context ? JSON.parse(row.context) : null,
      updated_at: row.updated_at,
      ...liveOf(row, now),
      // La mia reazione a questo brano (src/reactions.js) e se la persona le accetta.
      my_reaction: row.my_reaction ?? null,
      can_react: (row.song_reactions ?? 'friends') !== 'off',
    })),
  });
}

// GET /v1/me/pulse: il controllo periodico dell'app in una richiesta sola. Le notifiche (con gli inviti alle jam) e
// gli amici in ascolto, come GET /v1/notifications e GET /v1/me/activity, le reazioni arrivate al brano che sto
// ascoltando (src/reactions.js), chi sta seguendo la mia sessione (src/session.js), più i tempi da usare (src/cadence.js).
// Prima erano due chiamate ogni 20 e 60 secondi; ora è una ogni PULSE_SECONDS, e solo con la finestra davanti.
export async function pulse(c) {
  const [notifications, activity, reactions, listeners] = await Promise.all([
    listNotifications(c),
    friendsActivity(c),
    receivedReactions(c),
    pulseListeners(c),
  ]);
  return json({ notifications: await notifications.json(), activity: await activity.json(), reactions, listeners, ...cadence(c.env) });
}
