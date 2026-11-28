// La nota veloce: poche parole sopra la foto, come le note di Instagram. La vedono solo gli amici (e chi la scrive).
// Dura 24 ore da quando si scrive e poi sparisce da sola: non si cancella niente, semplicemente non si mostra più.
// La scadenza la mette sempre il server, mai il client: una nota non si può far durare di più.

import { checkText, invalid } from './http.js';

export const NOTE_MAX_CHARS = 60;
export const NOTE_TTL_MS = 24 * 3600 * 1000;

const parse = (text) => {
  try {
    return text ? JSON.parse(text) : null;
  } catch {
    return null;
  }
};

/**
 * Il valore da salvare nella colonna `note` per un `note` arrivato in PATCH /v1/me.
 * `null`, un testo vuoto o `{ text: "" }` la tolgono. Altrimenti `{ text }` (o il testo e basta): fino a 60 caratteri,
 * su una riga sola. Un `expires_at` mandato dal client si ignora.
 */
export function checkNote(raw, now) {
  if (raw == null) return null;
  let text = raw;
  if (typeof raw === 'object' && !Array.isArray(raw)) text = raw.text ?? '';
  else if (typeof raw !== 'string') invalid('note', 'note must be an object like { "text": "..." } or null.');
  text = checkText(text, 'note', 0, NOTE_MAX_CHARS);
  if (!text) return null;
  return JSON.stringify({ text, expires_at: now + NOTE_TTL_MS, created_at: now });
}

/** La nota com'è nelle risposte, o null se non c'è o è scaduta. */
export function noteOf(row, now) {
  const note = parse(row.note);
  if (!note || typeof note.text !== 'string' || !note.text) return null;
  if (note.expires_at != null && note.expires_at <= now) return null;
  return { text: note.text, expires_at: note.expires_at ?? null, created_at: note.created_at ?? null };
}
