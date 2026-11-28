// Il profilo vivo: cosa sta ascoltando un amico (con la stanza che ospita, se ne ospita una), e lo stato scritto e la
// nota veloce degli amici dentro gli elenchi. Niente rotte né scritture qui: solo letture, dentro quelle che già
// esistono (GET /v1/users/:handle, GET /v1/friends, GET /v1/friends/activity).

import { sharesListening, statusOf } from './users.js';
import { noteOf } from './note.js';
import { presenceFreshMs } from './cadence.js';

// L'ultimo ascolto resta visibile una settimana, poi la riga si cancella (pulizie di ogni ora). Sta qui, e non in
// presence.js, perché presence.js importa questo file: così non c'è un giro di importazioni.
export const PRESENCE_KEEP_MS = 7 * 86_400_000;

/**
 * `now_playing` e `jam` di un profilo, solo per chi lo guarda da amico. Con `share_listening` spento o una sessione
 * privata in corso (si legge dalla riga già in mano: niente richieste al database) non c'è né l'uno né l'altra:
 * l'ospite che si nasconde non mostra nemmeno il codice della sua stanza.
 *
 * - `now_playing`: `{ track, playing, position_ms, context, updated_at }`, come una voce di /v1/friends/activity senza
 *   l'utente. Il client calcola da solo dove è arrivato (posizione più il tempo passato) senza richiamare il server.
 *   Vale quanto l'attività: non più vecchio di 7 giorni, e `playing` vero solo se l'ultimo aggiornamento è recente.
 * - `jam`: `{ code }` della stanza che l'amico ospita adesso e in cui c'è qualcuno, o null (indici jams_host e la chiave di jam_members).
 */
export async function liveFields(c, u, relation) {
  const none = { now_playing: null, jam: null };
  if (relation !== 'friend' || !sharesListening(u, c.now)) return none;
  // Le due letture in un colpo solo: un solo viaggio verso il database.
  const [presence, jam] = await c.db.batch([
    c.db
      .prepare('SELECT track, position_ms, playing, context, updated_at FROM presence WHERE user_id = ?1 AND updated_at > ?2')
      .bind(u.id, c.now - PRESENCE_KEEP_MS),
    // Solo una stanza dove c'è qualcuno: una rimasta vuota (chi ospitava è uscito) chiude da sola entro 5 minuti e non si propone.
    c.db
      .prepare('SELECT j.code FROM jams j WHERE j.host_id = ?1 AND EXISTS (SELECT 1 FROM jam_members m WHERE m.code = j.code) LIMIT 1')
      .bind(u.id),
  ]);
  const row = presence.results[0];
  return {
    now_playing: row
      ? {
          track: JSON.parse(row.track),
          playing: Boolean(row.playing) && c.now - row.updated_at <= presenceFreshMs(c.env),
          position_ms: row.position_ms,
          context: row.context ? JSON.parse(row.context) : null,
          updated_at: row.updated_at,
        }
      : null,
    jam: jam.results[0] ? { code: jam.results[0].code } : null,
  };
}

/** Le colonne in più da leggere negli elenchi di amici (con il prefisso u_, come U_COLUMNS). */
export const LIVE_COLUMNS = 'u.status AS u_status, u.note AS u_note';

/** Stato scritto e nota veloce di una riga letta con LIVE_COLUMNS: scaduti valgono null. */
export function liveOf(row, now) {
  return {
    status: statusOf({ status: row.u_status }, now),
    note: noteOf({ note: row.u_note }, now),
  };
}
