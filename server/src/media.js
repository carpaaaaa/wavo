// Immagini: foto del profilo, banner, sfondo del profilo e copertine delle playlist. Stanno in R2 sotto una chiave casuale e si leggono
// da GET /v1/media/<chiave>, in cache per un anno: una chiave non cambia mai contenuto, un'immagine nuova ha una
// chiave nuova. Il tipo si riconosce dai primi byte, non da quello che dichiara chi la manda.

import * as auth from './auth.js';
import { fail, notFound, readBytes } from './http.js';

export const MAX_AVATAR_BYTES = 4 * 1024 * 1024;
export const MAX_BANNER_BYTES = 8 * 1024 * 1024;
export const MAX_BACKGROUND_BYTES = 8 * 1024 * 1024;
export const MAX_COVER_BYTES = 4 * 1024 * 1024;
// Spazio per account fra tutte le sue immagini: le copertine di tante playlist altrimenti non avrebbero un tetto.
export const MEDIA_ALLOWANCE_BYTES = 64 * 1024 * 1024;

const PNG = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const starts = (bytes, sig, at = 0) => bytes.length >= at + sig.length && sig.every((b, i) => bytes[at + i] === b);
const ascii = (text) => [...text].map((ch) => ch.charCodeAt(0));

// Salta una fila di sottoblocchi di un GIF (lunghezza, dati, ..., zero) e restituisce dove finisce.
function skipSubBlocks(b, i) {
  while (i < b.length) {
    const size = b[i++];
    if (size === 0) break;
    i += size;
  }
  return i;
}

// Un GIF è animato se ha più di un'immagine: si contano i blocchi immagine, fermandosi al secondo.
function gifAnimated(b) {
  let i = 13;
  if (b[10] & 0x80) i += 3 * (1 << ((b[10] & 7) + 1));
  let frames = 0;
  while (i < b.length) {
    const block = b[i++];
    if (block === 0x21) {
      i = skipSubBlocks(b, i + 1);
    } else if (block === 0x2c) {
      if (++frames > 1) return true;
      const packed = b[i + 8];
      i += 9;
      if (packed & 0x80) i += 3 * (1 << ((packed & 7) + 1));
      i = skipSubBlocks(b, i + 1);
    } else {
      break;
    }
  }
  return false;
}

// Un PNG è animato (APNG) se prima dei dati dell'immagine ha un blocco acTL con più di un fotogramma.
function apngAnimated(b) {
  let i = PNG.length;
  for (let chunks = 0; chunks < 64 && i + 12 <= b.length; chunks++) {
    const length = ((b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3]) >>> 0;
    const type = String.fromCharCode(b[i + 4], b[i + 5], b[i + 6], b[i + 7]);
    if (type === 'IDAT' || type === 'IEND') return false;
    if (type === 'acTL') return length >= 8 && i + 16 <= b.length && (((b[i + 8] << 24) | (b[i + 9] << 16) | (b[i + 10] << 8) | b[i + 11]) >>> 0) > 1;
    i += 12 + length;
  }
  return false;
}

/** { type, animated } dai primi byte, o null se non è PNG, JPEG, WebP o GIF. */
export function sniffImage(bytes) {
  if (starts(bytes, PNG) && bytes.length > PNG.length) return { type: 'image/png', animated: apngAnimated(bytes) };
  if (starts(bytes, [0xff, 0xd8, 0xff]) && bytes.length > 3) return { type: 'image/jpeg', animated: false };
  if ((starts(bytes, ascii('GIF89a')) || starts(bytes, ascii('GIF87a'))) && bytes.length >= 14) {
    return { type: 'image/gif', animated: gifAnimated(bytes) };
  }
  if (starts(bytes, ascii('RIFF')) && starts(bytes, ascii('WEBP'), 8) && bytes.length > 16) {
    // WebP esteso: il bit 2 delle opzioni dice se è un'animazione.
    return { type: 'image/webp', animated: starts(bytes, ascii('VP8X'), 12) && Boolean(bytes[20] & 0x02) };
  }
  return null;
}

/**
 * Legge l'immagine dal corpo della richiesta, la controlla e la mette in R2 al posto di `oldKey` (se c'è).
 * `kind`: avatar, banner, background o cover. `ownerId`: l'account a cui conta lo spazio. `set(image)`: l'istruzione D1 che
 * scrive la nuova immagine { key, type, animated } dove serve. Restituisce { key, type, animated }.
 */
export async function storeImage(c, { kind, ownerId, max, oldKey, set, cacheControl = 'public, max-age=31536000, immutable' }) {
  const bytes = await readBytes(c.request, max);
  const found = sniffImage(bytes);
  if (!found) fail(400, 'invalid_image', 'The image must be a PNG, JPEG, WebP or GIF.');

  const used = await c.db
    .prepare('SELECT coalesce(sum(size), 0) AS n FROM media WHERE user_id = ?1 AND key IS NOT ?2')
    .bind(ownerId, oldKey ?? null)
    .first();
  if (used.n + bytes.byteLength > MEDIA_ALLOWANCE_BYTES) {
    fail(403, 'media_full', `Image allowance reached: at most ${MEDIA_ALLOWANCE_BYTES / (1024 * 1024)} MB per account.`);
  }

  const image = { key: auth.newMediaKey(), ...found };
  // La cache per un anno vale anche quando l'immagine si scarica direttamente da R2 (MEDIA_PUBLIC_URL). Chi deve poter
  // sparire presto (l'anteprima di una scheda condivisa) ne chiede una più corta.
  await c.env.MEDIA.put(image.key, bytes, { httpMetadata: { contentType: image.type, cacheControl } });
  try {
    await c.db.batch([
      c.db
        .prepare('INSERT INTO media (key, user_id, kind, type, size, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6)')
        .bind(image.key, ownerId, kind, image.type, bytes.byteLength, Date.now()),
      set(image),
      c.db.prepare('DELETE FROM media WHERE key = ?1').bind(oldKey ?? ''),
    ]);
  } catch (err) {
    // La riga non c'è: l'oggetto appena scritto non deve restare orfano.
    await c.env.MEDIA.delete(image.key).catch(() => {});
    throw err;
  }
  if (oldKey) await c.env.MEDIA.delete(oldKey);
  return image;
}

/** Toglie un'immagine: `clear` è l'istruzione D1 che la stacca da dove era usata. */
export async function removeImage(c, key, clear) {
  await c.db.batch([clear, c.db.prepare('DELETE FROM media WHERE key = ?1').bind(key ?? '')]);
  if (key) await c.env.MEDIA.delete(key);
}

/** Cancella da R2 tutte le chiavi date (a gruppi: R2 ne accetta 1000 per chiamata). */
export async function deleteObjects(env, keys) {
  for (let i = 0; i < keys.length; i += 1000) await env.MEDIA.delete(keys.slice(i, i + 1000));
}

// GET /v1/media/<chiave>: pubblica, senza accesso. Chi ha la chiave vede l'immagine; le chiavi non si indovinano.
export async function getMedia(c, key) {
  if (!auth.MEDIA_KEY_RE.test(key)) notFound();
  const object = await c.env.MEDIA.get(key);
  if (!object) notFound();
  const headers = {
    'content-type': object.httpMetadata?.contentType || 'application/octet-stream',
    // quella scritta con l'immagine: un anno per foto e copertine, meno per chi deve poter sparire (src/recaps.js)
    'cache-control': object.httpMetadata?.cacheControl || 'public, max-age=31536000, immutable',
    etag: object.httpEtag,
    'x-content-type-options': 'nosniff',
  };
  if (c.request.headers.get('if-none-match') === object.httpEtag) return new Response(null, { status: 304, headers });
  return new Response(object.body, { headers });
}
