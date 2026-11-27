// Pezzi comuni a tutte le rotte: errori, risposte JSON, lettura del corpo, controlli dei campi, cursori.
// I messaggi sono in inglese e possono cambiare: i client si regolano sul codice (`error`), mai sul testo.

import { hit, waitFor, allowed } from './limits.js';

export const MAX_BODY = 256 * 1024;
// Le due rotte che ricevono fino a 500 istantanee insieme (import della libreria, brani in una playlist).
export const MAX_BULK_BODY = 1536 * 1024;
export const HOUR_MS = 3_600_000;
export const DAY_MS = 86_400_000;

export const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
export const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
export const COLOR_RE = /^#[0-9a-fA-F]{6}$/;
// Caratteri di controllo: mai nei nomi; nei testi lunghi passa solo l'a capo.
const CONTROL_RE = /[\u0000-\u001f\u007f]/;
const CONTROL_BUT_NEWLINE_RE = /[\u0000-\u0009\u000b-\u001f\u007f]/;

export class HttpError extends Error {
  constructor(status, code, message, extra = null) {
    super(message);
    this.status = status;
    this.code = code;
    this.extra = extra; // campi in più nel corpo dell'errore (per esempio l'email da verificare)
    this.retryAfter = null; // secondi, per l'intestazione Retry-After dei 429
  }
}

export const fail = (status, code, message, extra = null) => {
  throw new HttpError(status, code, message, extra);
};

export const invalid = (field, message) => fail(400, `invalid_${field}`, message);

export function json(data, status = 200, headers = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', ...headers },
  });
}

export const noContent = () => new Response(null, { status: 204 });

export function notFound(message = 'Not found.') {
  fail(404, 'not_found', message);
}

export function methodNotAllowed() {
  fail(405, 'method_not_allowed', 'Method not allowed.');
}

export function forbidden(message = 'You are not allowed to do this.') {
  fail(403, 'forbidden', message);
}

export function tooManyRequests(ms = 0) {
  const minutes = Math.ceil(ms / 60000);
  const hours = Math.ceil(ms / HOUR_MS);
  const when = ms <= 0 ? 'shortly' : minutes < 90 ? `in ${minutes} ${minutes === 1 ? 'minute' : 'minutes'}` : `in ${hours} hours`;
  const err = new HttpError(429, 'rate_limited', `Too many requests: try again ${when}.`);
  err.retryAfter = Math.max(60, Math.ceil(ms / 1000));
  throw err;
}

// Limitatore dei Worker: 429 se la chiave ha finito le richieste del minuto.
export async function rateLimit(binding, key) {
  if (!(await allowed(binding, key))) tooManyRequests();
}

// Finestra fissa su D1: conta un uso della chiave, oppure 429 con il tempo che manca.
export async function countOrFail(db, key, limit, windowMs, now) {
  if (await hit(db, key, limit, windowMs, now)) return;
  tooManyRequests(await waitFor(db, key, now));
}

export function only(method, expected, handler) {
  if (method !== expected) methodNotAllowed();
  return handler();
}

// ---------- Corpo delle richieste ----------

export function tooLarge() {
  fail(413, 'too_large', 'The request body is too large.');
}

export async function readBytes(request, max) {
  const declared = request.headers.get('content-length');
  if (declared !== null && Number(declared) > max) tooLarge();
  if (!request.body) return new Uint8Array(0);

  // Si legge a pezzi anche quando la lunghezza è dichiarata: chi dichiara poco e manda tanto si ferma al limite.
  const reader = request.body.getReader();
  const chunks = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > max) {
      await reader.cancel();
      tooLarge();
    }
    chunks.push(value);
  }
  const out = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) {
    out.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return out;
}

export async function readJson(request, max = MAX_BODY) {
  const text = new TextDecoder().decode(await readBytes(request, max));
  if (text.trim() === '') return {};
  let value;
  try {
    value = JSON.parse(text);
  } catch {
    fail(400, 'bad_json', 'The request body is not valid JSON.');
  }
  if (!value || typeof value !== 'object' || Array.isArray(value)) {
    fail(400, 'bad_json', 'The request body must be a JSON object.');
  }
  return value;
}

// ---------- Controlli dei campi ----------

// Caratteri veri (un'emoji vale uno), non unità UTF-16.
export function charLength(s) {
  let n = 0;
  for (const _ of s) n++;
  return n;
}

export const byteLength = (s) => new TextEncoder().encode(s).byteLength;

// Testo ripulito degli spazi ai bordi, fra `min` e `max` caratteri. `multiline`: l'a capo è ammesso.
export function checkText(v, field, min, max, { multiline = false } = {}) {
  if (typeof v !== 'string') invalid(field, `${field} must be text.`);
  const s = v.trim();
  if ((multiline ? CONTROL_BUT_NEWLINE_RE : CONTROL_RE).test(s)) invalid(field, `${field} contains characters that are not allowed.`);
  const n = charLength(s);
  if (n > max) invalid(field, `${field} is longer than ${max} characters.`);
  if (n < min) invalid(field, min === 1 ? `${field} cannot be empty.` : `${field} must be at least ${min} characters.`);
  return s;
}

export function checkBool(v, field) {
  if (typeof v !== 'boolean') invalid(field, `${field} must be true or false.`);
  return v;
}

export function checkChoice(v, field, choices) {
  if (typeof v !== 'string' || !choices.includes(v)) invalid(field, `${field} must be one of: ${choices.join(', ')}.`);
  return v;
}

// Colore #RRGGBB, o null per toglierlo.
export function optColor(v, field) {
  if (v == null) return null;
  if (typeof v !== 'string' || !COLOR_RE.test(v)) invalid(field, `${field} must be a color like #RRGGBB.`);
  return v.toUpperCase();
}

// Tempo in millisecondi dall'epoch Unix. Chi codifica le date con le frazioni le vede arrotondate.
export function checkTime(v, field) {
  const n = Number.isFinite(v) ? Math.round(v) : NaN;
  if (!Number.isSafeInteger(n) || n < 0 || n > 8.64e15) invalid(field, `${field} must be a time in milliseconds since the Unix epoch.`);
  return n;
}

export function checkUuid(v, field) {
  const s = typeof v === 'string' ? v.toLowerCase() : '';
  if (!UUID_RE.test(s)) invalid(field, `${field} must be an id.`);
  return s;
}

// Nome del dispositivo di una sessione: testo facoltativo fino a 100 caratteri; vuoto = null.
export function optDevice(v) {
  if (v == null) return null;
  return checkText(v, 'device', 0, 100) || null;
}

// ---------- Pagine ----------
// Il cursore è opaco per i client: qui è l'ultima chiave d'ordine della pagina, in JSON e base64url.

export function encodeCursor(values) {
  return btoa(JSON.stringify(values)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

// Restituisce l'elenco salvato nel cursore, o null se la richiesta non ne ha uno. `length`: quanti valori deve avere.
export function decodeCursor(url, length) {
  const raw = url.searchParams.get('cursor');
  if (raw == null || raw === '') return null;
  try {
    const s = raw.replace(/-/g, '+').replace(/_/g, '/');
    const values = JSON.parse(atob(s + '='.repeat((4 - (s.length % 4)) % 4)));
    if (Array.isArray(values) && values.length === length && values.every((x) => typeof x === 'string' || Number.isFinite(x))) return values;
  } catch {}
  invalid('cursor', 'cursor is not valid.');
}

export function pageLimit(url, fallback, max) {
  const raw = url.searchParams.get('limit');
  if (raw == null || raw === '') return fallback;
  const n = Number(raw);
  if (!Number.isInteger(n) || n < 1) invalid('limit', `limit must be a whole number between 1 and ${max}.`);
  return Math.min(n, max);
}

// Parametro `since` (millisecondi) delle liste che si aggiornano: null se manca.
export function sinceParam(url) {
  const raw = url.searchParams.get('since');
  if (raw == null || raw === '') return null;
  const n = Number(raw);
  if (!Number.isFinite(n) || n < 0) invalid('since', 'since must be a time in milliseconds since the Unix epoch.');
  return Math.floor(n);
}

// Una pagina: si chiede una riga in più del limite per sapere se ce n'è un'altra.
export function page(rows, limit, keyOf) {
  const more = rows.length > limit;
  const items = more ? rows.slice(0, limit) : rows;
  return { items, next_cursor: more ? encodeCursor(keyOf(items[items.length - 1])) : null };
}

export function isUniqueError(err, column) {
  const msg = String(err?.message || err);
  return msg.includes('UNIQUE') && msg.includes(column);
}
