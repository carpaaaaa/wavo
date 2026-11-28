// I link del profilo: come si controllano quando si salvano (normalizeLink) e l'anteprima ricca di YouTube, Spotify
// e SoundCloud (GET /v1/users/:handle/link-preview).
//
// Il Worker non scarica MAI un indirizzo che gli dà una persona. L'anteprima funziona così:
//   1. l'indirizzo deve essere uno di quelli che la persona ha nel suo profilo (e che chi chiede può vedere);
//   2. si riconosce con regole fisse (detectProvider) e se ne tira fuori l'identificativo del video, del brano ecc.,
//      controllato carattere per carattere;
//   3. l'indirizzo da scaricare lo costruisce il server da quell'identificativo, e può essere solo l'oEmbed ufficiale
//      di quel sito (oembedUrl): tre host fissi, https, mai un indirizzo preso dal link;
//   4. la richiesta ha 3 secondi di tempo, non segue nessun reindirizzamento e legge al massimo 64 kB;
//   5. il risultato si tiene in D1 (link_previews): un link costa al massimo un download al giorno, e due tetti
//      per ora (per account e per tutti) fermano chi ne chiede troppi.
// La miniatura non si scarica: il server dà solo il suo indirizzo, da un elenco fisso di host dei siti stessi.

import * as auth from './auth.js';
import { invalid, json, notFound, tooManyRequests, HOUR_MS, DAY_MS } from './http.js';
import { hit, waitFor } from './limits.js';

// ---------- Controllo di un indirizzo ----------

// Nomi che non sono siti veri: finiscono con una di queste parole.
const PRIVATE_TLDS = new Set(['localhost', 'local', 'internal', 'lan', 'intranet', 'corp', 'home', 'test', 'invalid', 'onion']);
const HOST_RE = /^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,61}$/;
// Un'espressione regolare da intervalli di codici: così nel file non restano caratteri invisibili.
const charClass = (ranges, flags = 'u') => new RegExp(`[${ranges.map(([a, b = a]) => `\\u{${a.toString(16)}}-\\u{${b.toString(16)}}`).join('')}]`, flags);
// Spazi, caratteri di controllo e separatori di riga: mai dentro un indirizzo.
const BAD_CHARS_RE = charClass([[0, 0x20], [0x7f, 0x9f], [0x2028, 0x2029]]);
// Controllo e direzione del testo (che falsificano il verso di quello che si legge): nei titoli diventano spazi.
const TEXT_NOISE_RE = charClass([[0, 0x1f], [0x7f, 0x9f], [0x200e, 0x200f], [0x202a, 0x202e], [0x2066, 0x2069]], 'gu');

/**
 * L'indirizzo di un link, pronto da salvare: un URL https di al massimo 200 caratteri, senza spazi, senza nome e
 * password, senza porta, con un nome di sito vero (niente numeri IP, niente localhost). Restituisce l'URL
 * (url.href è la forma normalizzata) o null.
 */
export function normalizeLink(raw) {
  if (typeof raw !== 'string') return null;
  const text = raw.trim();
  if (text === '' || text.length > 200 || BAD_CHARS_RE.test(text)) return null;
  let url;
  try {
    url = new URL(text);
  } catch {
    return null;
  }
  if (url.protocol !== 'https:' || url.username !== '' || url.password !== '' || url.port !== '') return null;
  if (!HOST_RE.test(url.hostname) || PRIVATE_TLDS.has(url.hostname.slice(url.hostname.lastIndexOf('.') + 1))) return null;
  if (url.href.length > 200) return null;
  return url;
}

// ---------- Riconoscere il sito ----------

const YOUTUBE_HOSTS = new Set(['youtube.com', 'www.youtube.com', 'm.youtube.com', 'music.youtube.com']);
const SOUNDCLOUD_HOSTS = new Set(['soundcloud.com', 'www.soundcloud.com', 'm.soundcloud.com']);
const YOUTUBE_ID_RE = /^[A-Za-z0-9_-]{11}$/;
const YOUTUBE_LIST_RE = /^[A-Za-z0-9_-]{10,64}$/;
const SPOTIFY_ID_RE = /^[A-Za-z0-9]{22}$/;
const SPOTIFY_TYPES = new Set(['track', 'album', 'playlist', 'artist', 'episode', 'show']);
const SOUNDCLOUD_PART_RE = /^[A-Za-z0-9_-]{1,100}$/;

/**
 * Da un URL già controllato (normalizeLink) a { provider, type, id, canonical }, o null se non è un indirizzo di
 * YouTube, Spotify o SoundCloud fatto come lo vogliamo. `canonical` è l'indirizzo che si chiede all'oEmbed:
 * lo costruiamo noi dall'identificativo, non è mai quello della persona.
 */
export function detectProvider(url) {
  const host = url.hostname;
  const parts = url.pathname.split('/').filter(Boolean);

  if (host === 'youtu.be' && parts.length >= 1 && YOUTUBE_ID_RE.test(parts[0])) {
    return { provider: 'youtube', type: 'video', id: parts[0], canonical: `https://www.youtube.com/watch?v=${parts[0]}` };
  }
  if (YOUTUBE_HOSTS.has(host)) {
    const video = parts[0] === 'watch' ? url.searchParams.get('v') : ['shorts', 'live', 'embed', 'v'].includes(parts[0]) ? parts[1] : null;
    if (video && YOUTUBE_ID_RE.test(video)) return { provider: 'youtube', type: 'video', id: video, canonical: `https://www.youtube.com/watch?v=${video}` };
    const list = parts[0] === 'playlist' ? url.searchParams.get('list') : null;
    if (list && YOUTUBE_LIST_RE.test(list)) return { provider: 'youtube', type: 'playlist', id: list, canonical: `https://www.youtube.com/playlist?list=${list}` };
    return null;
  }
  if (host === 'open.spotify.com') {
    // /intl-it/track/<id>: la lingua davanti si salta.
    const rest = /^intl-[a-z]{2}(-[a-z]{2})?$/i.test(parts[0] ?? '') ? parts.slice(1) : parts;
    if (rest.length >= 2 && SPOTIFY_TYPES.has(rest[0]) && SPOTIFY_ID_RE.test(rest[1])) {
      return { provider: 'spotify', type: rest[0], id: rest[1], canonical: `https://open.spotify.com/${rest[0]}/${rest[1]}` };
    }
    return null;
  }
  if (SOUNDCLOUD_HOSTS.has(host) && parts.length >= 1 && parts.length <= 3 && parts.every((p) => SOUNDCLOUD_PART_RE.test(p))) {
    if (parts.length === 3 && parts[1] !== 'sets') return null;
    if (parts.length === 2 && parts[1] === 'sets') return null;
    return { provider: 'soundcloud', type: parts.length === 1 ? 'user' : parts.length === 2 ? 'track' : 'set', id: parts.join('/'), canonical: `https://soundcloud.com/${parts.join('/')}` };
  }
  return null;
}

// ---------- Scaricare l'oEmbed ----------

// Gli unici host a cui il Worker si rivolge per le anteprime, con il percorso fisso dell'oEmbed di ciascuno.
const OEMBED = {
  youtube: { host: 'www.youtube.com', path: '/oembed', extra: 'format=json' },
  spotify: { host: 'open.spotify.com', path: '/oembed', extra: '' },
  soundcloud: { host: 'soundcloud.com', path: '/oembed', extra: 'format=json' },
};

// Da dove possono venire le miniature (host esatti o schemi fissi): quello che non torna non si mostra.
const THUMBNAIL_HOSTS = {
  youtube: /^i\.ytimg\.com$/,
  spotify: /^(?:image-cdn-[a-z0-9-]+\.spotifycdn\.com|i\.scdn\.co|mosaic\.scdn\.co)$/,
  soundcloud: /^[ia][0-9]{0,2}\.sndcdn\.com$/,
};

export const OEMBED_MAX_BYTES = 64 * 1024;
const DEFAULT_TIMEOUT_MS = 3000;
const TITLE_MAX = 140;
const AUTHOR_MAX = 80;

/** L'indirizzo dell'oEmbed per un link riconosciuto: solo https, solo l'host fisso del sito, l'indirizzo canonico codificato. */
export function oembedUrl(found) {
  const where = OEMBED[found.provider];
  if (!where) throw new Error('provider sconosciuto');
  const url = new URL(`https://${where.host}${where.path}?${where.extra ? `${where.extra}&` : ''}url=${encodeURIComponent(found.canonical)}`);
  // Cintura e bretelle: quello che parte deve essere esattamente uno dei tre host.
  if (url.protocol !== 'https:' || url.host !== where.host || url.pathname !== where.path || url.username || url.password) throw new Error('indirizzo non ammesso');
  return url;
}

// Testo da mostrare: senza caratteri di controllo né di direzione (che falsificano il verso del testo), spazi
// raccolti, al massimo `max` caratteri veri. Vuoto = null.
function clean(value, max) {
  if (typeof value !== 'string') return null;
  const text = value.replace(TEXT_NOISE_RE, ' ').replace(/\s+/g, ' ').trim();
  if (text === '') return null;
  const chars = [...text];
  return chars.length > max ? `${chars.slice(0, max - 1).join('').trimEnd()}…` : text;
}

function thumbnailOf(provider, raw) {
  if (typeof raw !== 'string' || raw.length > 300) return null;
  try {
    const url = new URL(raw);
    if (url.protocol !== 'https:' || url.username || url.password || url.port || !THUMBNAIL_HOSTS[provider].test(url.hostname)) return null;
    return url.href;
  } catch {
    return null;
  }
}

// Legge il corpo fino a `max` byte: oltre, rinuncia (null).
async function readCapped(response, max) {
  const declared = Number(response.headers.get('content-length'));
  if (Number.isFinite(declared) && declared > max) {
    await response.body?.cancel().catch(() => {});
    return null;
  }
  if (!response.body) return '';
  const reader = response.body.getReader();
  const chunks = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > max) {
      await reader.cancel().catch(() => {});
      return null;
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(size);
  let at = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, at);
    at += chunk.byteLength;
  }
  return new TextDecoder().decode(bytes);
}

/**
 * Chiede l'oEmbed del link riconosciuto. `fetcher` è quello da usare (di base il fetch del Worker; i test ne danno
 * uno finto). Restituisce { status: 'ok', title, author, thumbnail }, { status: 'gone' } (il sito dice che non c'è
 * o che è privato) o { status: 'error' } (tempo scaduto, risposta strana, sito giù).
 */
export async function fetchOEmbed(found, fetcher = fetch, { timeoutMs = DEFAULT_TIMEOUT_MS } = {}) {
  const controller = new AbortController();
  let timer;
  const timeout = new Promise((_, reject) => {
    timer = setTimeout(() => {
      controller.abort();
      reject(new Error('tempo scaduto'));
    }, timeoutMs);
  });
  const run = (async () => {
    const response = await fetcher(oembedUrl(found).href, {
      method: 'GET',
      // Nessun reindirizzamento: un 3xx è un errore, non si va dove dice.
      redirect: 'manual',
      signal: controller.signal,
      headers: { accept: 'application/json', 'user-agent': 'WavoLinkPreview/1' },
    });
    if (response.status === 401 || response.status === 403 || response.status === 404) {
      await response.body?.cancel().catch(() => {});
      return { status: 'gone' };
    }
    if (response.status !== 200 || !(response.headers.get('content-type') ?? '').includes('json')) {
      await response.body?.cancel().catch(() => {});
      return { status: 'error' };
    }
    const text = await readCapped(response, OEMBED_MAX_BYTES);
    if (text === null) return { status: 'error' };
    let data;
    try {
      data = JSON.parse(text);
    } catch {
      return { status: 'error' };
    }
    if (!data || typeof data !== 'object' || Array.isArray(data)) return { status: 'error' };
    let title = clean(data.title, TITLE_MAX);
    const author = clean(data.author_name, AUTHOR_MAX);
    if (!title) return { status: 'error' };
    // SoundCloud scrive «Titolo by Autore»: l'autore si mostra a parte.
    if (found.provider === 'soundcloud' && author && title.endsWith(` by ${author}`)) title = title.slice(0, -(author.length + 4)).trim() || title;
    // Un video di YouTube ha sempre la sua miniatura nello stesso posto: non serve fidarsi di quella della risposta.
    const thumbnail = found.provider === 'youtube' && found.type === 'video'
      ? `https://i.ytimg.com/vi/${found.id}/hqdefault.jpg`
      : thumbnailOf(found.provider, data.thumbnail_url);
    return { status: 'ok', title, author, thumbnail };
  })();
  try {
    return await Promise.race([run, timeout]);
  } catch {
    run.catch(() => {});
    return { status: 'error' };
  } finally {
    clearTimeout(timer);
  }
}

// ---------- L'anteprima di un link del profilo ----------

// Quanto vale una riga del registro: un'anteprima buona o un «non c'è» un giorno; un errore un'ora.
export const OK_TTL_MS = DAY_MS;
export const ERROR_TTL_MS = HOUR_MS;
const USER_PER_HOUR = 20;
const ALL_PER_HOUR = 600;

const positive = (value, fallback) => (Number.isInteger(Number(value)) && Number(value) > 0 ? Number(value) : fallback);

function previewOf(found, row) {
  if (row.status !== 'ok') return null;
  return { provider: found.provider, type: found.type, url: found.canonical, title: row.title, author: row.author ?? null, thumbnail: row.thumbnail ?? null };
}

function storedLinks(user) {
  try {
    const list = JSON.parse(user.links || '[]');
    return Array.isArray(list) ? list : [];
  } catch {
    return [];
  }
}

/**
 * GET /v1/users/:handle/link-preview?url=: l'anteprima di un link che sta nel profilo di quella persona.
 * `user`: l'utente visibile (profile.visibleUser, nullo se non esiste o è bloccato). `fetcher`: per i test.
 * Risponde { preview } con provider, type, url, title, author e thumbnail, oppure { preview: null } (il link non
 * ha un'anteprima: sito non previsto, video privato, sito che non risponde).
 */
export async function getLinkPreview(c, user, fetcher = fetch) {
  if (!user) notFound('No one has this handle.');
  const wanted = normalizeLink(c.url.searchParams.get('url'));
  if (!wanted) invalid('url', 'url must be a plain https address.');
  // Solo i link che la persona ha messo davvero nel suo profilo: la rotta non è un proxy per indirizzi a caso.
  if (!storedLinks(user).some((link) => normalizeLink(link?.url)?.href === wanted.href)) notFound('This link is not on that profile.');
  const found = detectProvider(wanted);
  if (!found) return json({ preview: null });

  const now = c.now;
  const key = (await auth.sha256Hex(found.canonical)).slice(0, 32);
  const row = await c.db.prepare('SELECT status, title, author, thumbnail, fetched_at FROM link_previews WHERE key = ?1').bind(key).first();
  const ttl = row?.status === 'error' ? ERROR_TTL_MS : OK_TTL_MS;
  const headers = { 'cache-control': 'private, max-age=300' };
  if (row && now - row.fetched_at < ttl) return json({ preview: previewOf(found, row) }, 200, headers);

  // Serve un download nuovo: prima i tetti per ora (per account e per tutti). Se sono finiti si mostra quello che
  // c'è, anche se vecchio; senza niente da mostrare, 429.
  const spent =
    !(await hit(c.db, `linkpreview:user:${c.me.id}`, positive(c.env.LINK_PREVIEW_USER_PER_HOUR, USER_PER_HOUR), HOUR_MS, now)) ||
    !(await hit(c.db, 'linkpreview:all', positive(c.env.LINK_PREVIEW_ALL_PER_HOUR, ALL_PER_HOUR), HOUR_MS, now));
  if (spent) {
    if (row) return json({ preview: previewOf(found, row) }, 200, headers);
    tooManyRequests(await waitFor(c.db, `linkpreview:user:${c.me.id}`, now));
  }

  const result = await fetchOEmbed(found, fetcher, { timeoutMs: positive(c.env.LINK_PREVIEW_TIMEOUT_MS, DEFAULT_TIMEOUT_MS) });
  // Un errore dopo un'anteprima buona: si tiene quella vecchia e si riprova fra un'ora.
  if (result.status === 'error' && row?.status === 'ok') {
    await c.db.prepare('UPDATE link_previews SET fetched_at = ?2 WHERE key = ?1').bind(key, now - OK_TTL_MS + ERROR_TTL_MS).run();
    return json({ preview: previewOf(found, row) }, 200, headers);
  }
  await c.db
    .prepare(
      `INSERT INTO link_previews (key, provider, url, status, title, author, thumbnail, fetched_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
       ON CONFLICT (key) DO UPDATE SET status = ?4, title = ?5, author = ?6, thumbnail = ?7, fetched_at = ?8`,
    )
    .bind(key, found.provider, found.canonical, result.status, result.title ?? null, result.author ?? null, result.thumbnail ?? null, now)
    .run();
  return json({ preview: previewOf(found, { ...result }) }, 200, result.status === 'ok' ? headers : { 'cache-control': 'no-store' });
}
