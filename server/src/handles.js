// Gli @handle: unici in tutto il servizio, minuscoli, separati dal nome libero del profilo.
// L'identità che non cambia è l'id dell'utente: amicizie, playlist e link sopravvivono a un cambio di handle.

import NAME, { appName } from './brand.js';
import { fail, DAY_MS } from './http.js';

// Da 3 a 24 caratteri fra a-z, 0-9, _ e punto; niente punto all'inizio, alla fine o due di fila.
export const HANDLE_RE = /^(?!\.)(?!.*\.\.)(?!.*\.$)[a-z0-9_.]{1,24}$/;
// Un handle lasciato resta del vecchio proprietario per 14 giorni; al massimo 2 cambi ogni 14 giorni.
export const HANDLE_HOLD_MS = 14 * DAY_MS;
export const HANDLE_CHANGES = 2;
// Un account mai verificato tiene email e handle per 24 ore, poi chi li chiede lo sostituisce.
export const UNVERIFIED_HOLD_MS = DAY_MS;

// Parole che nessuno può prendere: ruoli che farebbero credere a un account ufficiale, nomi delle rotte e di
// pagine che un sito potrebbe avere, valori che nel codice significano «niente». Il nome del prodotto si aggiunge
// da src/brand.js (quello di base e quello della variabile APP_NAME).
const RESERVED = new Set([
  'admin', 'administrator', 'support', 'help', 'official', 'staff', 'system', 'root', 'api', 'www', 'mail', 'email',
  'about', 'settings', 'me', 'null', 'undefined', 'everyone', 'here', 'all', 'none', 'nobody', 'anonymous', 'unknown',
  'deleted', 'user', 'users', 'account', 'accounts', 'profile', 'moderator', 'mod', 'mods', 'team', 'owner', 'security',
  'abuse', 'legal', 'privacy', 'terms', 'contact', 'info', 'news', 'press', 'blog', 'status', 'app', 'apps', 'web',
  'home', 'explore', 'search', 'login', 'logout', 'signin', 'signup', 'signout', 'register', 'verify', 'auth', 'oauth',
  'password', 'handle', 'handles', 'friends', 'friend', 'blocks', 'library', 'playlist', 'playlists', 'jam', 'jams',
  'room', 'rooms', 'notifications', 'media', 'health', 'download', 'downloads', 'store', 'dev', 'test', 'bot', 'true',
  'false', 'nan', 'self', 'you', 'v1',
]);

// Solo i caratteri che un handle può avere: «Mio Nome» diventa «mionome».
const asHandle = (text) => String(text).toLowerCase().replace(/[^a-z0-9_.]/g, '');

/** Come si scrive un handle: senza spazi ai bordi, senza @ davanti, minuscolo. Null se non è un testo. */
export function normalizeHandle(raw) {
  if (typeof raw !== 'string') return null;
  return raw.trim().replace(/^@/, '').toLowerCase();
}

/** 'invalid' o 'reserved' se l'handle non si può avere per com'è scritto, altrimenti null. */
export function handleProblem(env, handle) {
  if (typeof handle !== 'string' || !HANDLE_RE.test(handle)) return 'invalid';
  if (RESERVED.has(handle) || handle === asHandle(NAME) || handle === asHandle(appName(env))) return 'reserved';
  return null;
}

/**
 * Vero se l'handle è di qualcun altro: di un account verificato, di uno non verificato da meno di 24 ore, o
 * lasciato da meno di 14 giorni da un altro utente. `userId`: chi lo chiede (null alla registrazione).
 */
export async function handleTaken(db, handle, userId, now) {
  const row = await db
    .prepare(
      `SELECT
         (SELECT 1 FROM users u WHERE u.handle = ?1 AND u.id IS NOT ?2 AND (u.email_verified = 1 OR u.created_at > ?3)) AS used,
         (SELECT 1 FROM handle_holds h WHERE h.handle = ?1 AND h.user_id IS NOT ?2 AND h.until > ?4) AS held`,
    )
    .bind(handle, userId, now - UNVERIFIED_HOLD_MS, now)
    .first();
  return Boolean(row?.used || row?.held);
}

/** Controlla un handle scritto da un client e lo restituisce normalizzato, oppure 400. */
export function checkHandle(env, raw) {
  const handle = normalizeHandle(raw);
  const problem = handleProblem(env, handle);
  if (problem === 'invalid') {
    fail(400, 'invalid_handle', 'A handle is 1 to 24 characters: a-z, 0-9, _ and period, with no period at the start, at the end or twice in a row.');
  }
  if (problem === 'reserved') fail(400, 'handle_reserved', 'This handle is reserved.');
  return handle;
}

export const handleTakenError = () => fail(409, 'handle_taken', 'This handle is already taken.');
