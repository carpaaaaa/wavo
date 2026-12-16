// Brani in evidenza: canzoni caricate su Wavo (audio e copertina in R2) che le app mettono in cima a «Popular right
// now». Non si caricano dalle app: le mette chi gestisce il server con scripts/brano-in-evidenza.mjs (wrangler scrive
// gli oggetti in R2 e la riga in D1). Qui c'è solo la lettura, senza accesso:
// - GET /v1/featured: la lista in evidenza, ogni brano com'è una fotografia per le app (key `wv:<id>`).
// - GET e HEAD /v1/tracks/<id>/audio: l'audio, anche a pezzi (Range), perché il lettore salta avanti e indietro.
// Un brano tolto dall'evidenza (rank NULL) resta ascoltabile da chi l'ha messo in una playlist; uno cancellato no.

import { json, notFound, methodNotAllowed } from './http.js';
import { mediaJson } from './users.js';

export const FEATURED_ID_RE = /^[a-z2-7]{16}$/;
export const FEATURED_LIMIT = 10;
const FEATURED_CACHE = 'public, max-age=300';
const AUDIO_CACHE = 'public, max-age=86400';

/** La fotografia di un brano in evidenza, come le app la tengono in playlist e preferiti. */
export function featuredSnapshot(row, origin) {
  const artists = JSON.parse(row.artists || '[]').map((a) => ({ name: String(a.name ?? a) }));
  const snapshot = {
    key: `wv:${row.id}`,
    title: row.title,
    artists,
    duration_ms: row.duration_ms,
    explicit: Boolean(row.explicit),
    refs: { wavo: row.id },
  };
  if (row.album) snapshot.album = { title: row.album };
  // L'indirizzo dell'immagine è relativo quando le immagini passano dal Worker (in locale): le app vogliono quello intero.
  if (row.cover_key) snapshot.artwork = new URL(mediaJson({ key: row.cover_key }).url, origin).href;
  return snapshot;
}

// GET /v1/featured
export async function listFeatured(c) {
  const { results } = await c.db
    .prepare(`SELECT id, title, artists, album, duration_ms, explicit, cover_key FROM featured_tracks
              WHERE rank IS NOT NULL ORDER BY rank, created_at LIMIT ?1`)
    .bind(FEATURED_LIMIT)
    .all();
  return json({ tracks: results.map((row) => featuredSnapshot(row, c.url.origin)) }, 200, { 'cache-control': FEATURED_CACHE });
}

/**
 * Il pezzo chiesto con l'intestazione Range, in byte: { offset, length }, null se non c'è o non si capisce (allora si
 * manda tutto, come fanno i server comuni), `false` se è fuori dal file (416). Solo un intervallo per richiesta.
 */
export function parseRange(header, size) {
  if (!header) return null;
  const match = /^bytes=(\d*)-(\d*)$/.exec(header.trim());
  if (!match || (match[1] === '' && match[2] === '')) return null;
  if (match[1] === '') {
    // gli ultimi N byte
    const suffix = Number(match[2]);
    if (suffix === 0) return false;
    const length = Math.min(suffix, size);
    return { offset: size - length, length };
  }
  const start = Number(match[1]);
  if (start >= size) return false;
  const end = match[2] === '' ? size - 1 : Math.min(Number(match[2]), size - 1);
  if (end < start) return null;
  return { offset: start, length: end - start + 1 };
}

// GET e HEAD /v1/tracks/<id>/audio
export async function getAudio(c, id) {
  const method = c.request.method;
  if (method !== 'GET' && method !== 'HEAD') methodNotAllowed();
  if (!FEATURED_ID_RE.test(id)) notFound();
  const row = await c.db.prepare('SELECT audio_key, audio_type FROM featured_tracks WHERE id = ?1').bind(id).first();
  if (!row) notFound();
  const head = await c.env.MEDIA.head(row.audio_key);
  if (!head) notFound();
  const size = head.size;
  const headers = {
    'content-type': row.audio_type,
    'accept-ranges': 'bytes',
    'cache-control': AUDIO_CACHE,
    etag: head.httpEtag,
    'x-content-type-options': 'nosniff',
  };
  const range = parseRange(c.request.headers.get('range'), size);
  if (range === false) {
    return new Response(null, { status: 416, headers: { ...headers, 'content-range': `bytes */${size}` } });
  }
  if (range) {
    headers['content-range'] = `bytes ${range.offset}-${range.offset + range.length - 1}/${size}`;
    headers['content-length'] = String(range.length);
    if (method === 'HEAD') return new Response(null, { status: 206, headers });
    const object = await c.env.MEDIA.get(row.audio_key, { range });
    if (!object) notFound();
    return new Response(object.body, { status: 206, headers });
  }
  headers['content-length'] = String(size);
  if (method === 'HEAD') return new Response(null, { status: 200, headers });
  if (c.request.headers.get('if-none-match') === head.httpEtag) return new Response(null, { status: 304, headers });
  const object = await c.env.MEDIA.get(row.audio_key);
  if (!object) notFound();
  return new Response(object.body, { status: 200, headers });
}
