// Istantanee: il server non ha un catalogo. Un brano (o un album, o un artista) è un piccolo oggetto che il client
// manda e riceve indietro uguale. Qui si controlla solo quello che serve al server: la chiave, il titolo di un
// brano, la durata (la usano le stanze per passare al brano dopo) e il peso, al massimo 2 kB.

import { fail, invalid, byteLength } from './http.js';

export const MAX_SNAPSHOT_BYTES = 2048;
export const MAX_KEY_LENGTH = 200;
export const KINDS = ['track', 'album', 'artist'];

export function checkKey(key, field = 'key') {
  if (typeof key !== 'string' || !key || key.length > MAX_KEY_LENGTH || /[\u0000-\u001f\u007f]/.test(key)) {
    invalid(field, `${field} must be a text of 1 to ${MAX_KEY_LENGTH} characters.`);
  }
  return key;
}

/** Controlla un'istantanea e la restituisce già in JSON, com'è arrivata. `kind`: track, album, artist o anthem. */
export function checkSnapshot(value, kind = 'track') {
  if (!value || typeof value !== 'object' || Array.isArray(value)) invalid(kind, `The ${kind} snapshot must be an object.`);
  if (typeof value.key !== 'string' || !value.key || value.key.length > MAX_KEY_LENGTH || /[\u0000-\u001f\u007f]/.test(value.key)) {
    invalid(kind, `The ${kind} snapshot needs a key of 1 to ${MAX_KEY_LENGTH} characters.`);
  }
  // Anche la canzone del profilo (anthem) è un brano.
  if (kind === 'track' || kind === 'anthem') {
    if (typeof value.title !== 'string' || !value.title.trim()) invalid(kind, 'A track snapshot needs a title.');
    if (value.duration_ms != null && !(Number.isFinite(value.duration_ms) && value.duration_ms >= 0)) {
      invalid(kind, 'duration_ms must be a number of milliseconds.');
    }
  }
  const text = JSON.stringify(value);
  if (byteLength(text) > MAX_SNAPSHOT_BYTES) fail(400, 'snapshot_too_large', `A snapshot is at most ${MAX_SNAPSHOT_BYTES} bytes of JSON.`);
  return text;
}

// D1 accetta parametri fino a 2.000.000 di byte: 500.000 caratteri sono al massimo 1,5 MB in UTF-8.
const CHUNK_CHARS = 500_000;

/** Divide un elenco di righe in pezzi che stanno ognuno in un parametro di D1, già in JSON. */
export function jsonChunks(rows) {
  const chunks = [];
  let current = [];
  let size = 0;
  for (const row of rows) {
    const text = JSON.stringify(row);
    if (current.length && size + text.length > CHUNK_CHARS) {
      chunks.push(`[${current.join(',')}]`);
      current = [];
      size = 0;
    }
    current.push(text);
    size += text.length + 1;
  }
  if (current.length) chunks.push(`[${current.join(',')}]`);
  return chunks;
}
