// Crittografia: token casuali, hash, password PBKDF2, codici a 6 cifre. Solo Web Crypto.

const BASE32 = 'abcdefghijklmnopqrstuvwxyz234567';
// Codici delle stanze: 31 caratteri senza quelli che si confondono (0 e O, 1, I e L).
const ROOM_ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
const encoder = new TextEncoder();

export const SESSION_RE = /^ses_[a-z2-7]{40}$/;
export const TICKET_RE = /^tkt_[a-z2-7]{32}$/;
export const MEDIA_KEY_RE = /^[a-z2-7]{32}$/;
export const ROOM_CODE_RE = /^[A-HJKMNP-Z2-9]{6}$/;

// Iterazioni PBKDF2-SHA256 per le password nuove. Sul piano gratuito un Worker ha 10 ms di CPU per richiesta:
// 20.000 è il numero che resta comodo insieme al resto dell'accesso. Il formato salvato contiene le iterazioni,
// quindi alzarle (variabile PBKDF2_ITERATIONS) non invalida le password esistenti: si rifanno al primo accesso.
export const PBKDF2_ITERATIONS = 20_000;
// Web Crypto nei Worker rifiuta più di 100.000 iterazioni.
const MAX_PBKDF2_ITERATIONS = 100_000;

// Mai meno di 20.000: la variabile serve ad alzarle, non ad abbassarle.
export function passwordIterations(env) {
  const n = Number(env?.PBKDF2_ITERATIONS);
  if (!Number.isInteger(n) || n < PBKDF2_ITERATIONS) return PBKDF2_ITERATIONS;
  return Math.min(n, MAX_PBKDF2_ITERATIONS);
}

// 256 è multiplo di 32: `b & 31` è uniforme.
export function randomBase32(length) {
  const bytes = crypto.getRandomValues(new Uint8Array(length));
  let out = '';
  for (const b of bytes) out += BASE32[b & 31];
  return out;
}

export const newSessionToken = () => `ses_${randomBase32(40)}`;
export const newTicket = () => `tkt_${randomBase32(32)}`;
export const newMediaKey = () => randomBase32(32);
// Id degli elementi di playlist e code: opachi, corti, casuali.
export const newItemId = () => randomBase32(20);

// 6 cifre uniformi: i valori oltre l'ultimo multiplo di un milione si scartano.
export function newCode() {
  const box = new Uint32Array(1);
  do crypto.getRandomValues(box); while (box[0] >= 4_294_000_000);
  return String(box[0] % 1_000_000).padStart(6, '0');
}

// 248 è multiplo di 31: i byte più alti si scartano, così ogni carattere è uniforme.
export function newRoomCode() {
  let out = '';
  while (out.length < 6) {
    for (const b of crypto.getRandomValues(new Uint8Array(12))) {
      if (b < 248 && out.length < 6) out += ROOM_ALPHABET[b % 31];
    }
  }
  return out;
}

const HEX = Array.from({ length: 256 }, (_, i) => i.toString(16).padStart(2, '0'));

export async function sha256Hex(text) {
  let out = '';
  for (const b of new Uint8Array(await crypto.subtle.digest('SHA-256', encoder.encode(text)))) out += HEX[b];
  return out;
}

function b64encode(bytes) {
  let s = '';
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s);
}

function b64decode(text) {
  const s = atob(text);
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
  return out;
}

// Confronto a tempo costante: quello dei Worker se c'è, altrimenti (Node, nei test) byte per byte senza uscire prima.
function timingSafeEqual(a, b) {
  if (a.byteLength !== b.byteLength) return false;
  if (typeof crypto.subtle.timingSafeEqual === 'function') return crypto.subtle.timingSafeEqual(a, b);
  let diff = 0;
  for (let i = 0; i < a.byteLength; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}

// ---------- Password ----------

async function pbkdf2(password, salt, iterations) {
  const key = await crypto.subtle.importKey('raw', encoder.encode(password), 'PBKDF2', false, ['deriveBits']);
  const bits = await crypto.subtle.deriveBits({ name: 'PBKDF2', hash: 'SHA-256', salt, iterations }, key, 256);
  return new Uint8Array(bits);
}

// Formato: pbkdf2$<iterazioni>$<sale b64>$<hash b64>
export async function hashPassword(password, iterations = PBKDF2_ITERATIONS) {
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const hash = await pbkdf2(password, salt, iterations);
  return `pbkdf2$${iterations}$${b64encode(salt)}$${b64encode(hash)}`;
}

export async function verifyPassword(password, stored) {
  const [scheme, iter, salt, hash] = String(stored || '').split('$');
  const iterations = Number(iter);
  if (scheme !== 'pbkdf2' || !Number.isInteger(iterations) || iterations < 1 || !salt || !hash) return false;
  try {
    return timingSafeEqual(await pbkdf2(password, b64decode(salt), iterations), b64decode(hash));
  } catch {
    return false;
  }
}

// Vero se l'hash salvato è più debole di quello che si farebbe oggi: dopo un accesso riuscito si rifà
// con la password appena verificata.
export function needsRehash(stored, iterations) {
  const [scheme, iter] = String(stored || '').split('$');
  return scheme !== 'pbkdf2' || !(Number(iter) >= iterations);
}
