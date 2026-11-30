// «Year in music» condiviso: la scheda che una persona sceglie di mettere sul suo profilo.
//
// La scheda si calcola sul Mac di chi ascolta; il server non vede mai la lista degli ascolti. Quando la persona preme
// Share arriva solo quello che c'è sulla scheda, e solo le parti che ha lasciato accese: il periodo, le ore, il tipo di
// ascoltatore (un identificativo, mai una frase), cinque artisti, cinque canzoni (titolo e artista), tre generi, la
// serie più lunga, il giorno più ascoltato. È una fotografia: resta com'è finché non la si manda di nuovo (Update).
//
// Chi la vede: `friends` (solo gli amici, sul profilo) o `everyone` (chi apre il profilo, più una pagina pubblica con
// un indirizzo da mandare). Si controlla a ogni lettura: un blocco o un'amicizia finita la tolgono subito. Le ore
// spariscono per gli altri se chi l'ha condivisa non sta in classifica (leaderboard spento), anche se lo spegne dopo.
// «Tell my friends» manda un avviso agli amici, al massimo uno ogni 7 giorni; Remove cancella tutto, avvisi compresi.

import { fail, json, noContent, invalid, readJson, checkText, checkBool, checkChoice } from './http.js';
import { DAY_RE } from './clock.js';
import { normalizeHandle, HANDLE_RE } from './handles.js';
import { unnotify } from './notifications.js';
import { mediaJson, mediaKey, blockedSql } from './users.js';
import { storeImage, removeImage } from './media.js';
import { appName } from './brand.js';

export const RECAP_PERIODS = ['year', 'last_30_days', 'all_time'];
export const RECAP_VISIBILITY = ['friends', 'everyone'];
export const LISTENER_TYPES = [
  'starting', 'night-owl', 'early-bird', 'daily-ritual', 'loyalist', 'on-repeat', 'explorer', 'genre-hopper', 'marathoner', 'steady',
];
export const MAX_RECAP_ITEMS = 5;
export const MAX_RECAP_GENRES = 3;
export const MAX_RECAP_IMAGE_BYTES = 2 * 1024 * 1024;
/** L'avviso agli amici parte al massimo una volta in questo tempo, anche togliendo e rimettendo la scheda. */
export const TELL_FRIENDS_EVERY_MS = 7 * 86_400_000;
/** L'anteprima del link deve sparire presto dopo Remove anche dalle cache: niente anno di cache come le foto. */
const RECAP_IMAGE_CACHE = 'public, max-age=300';
const NAME_MAX = 80;
const TITLE_MAX = 120;
const GENRE_MAX = 40;
const KIND = 'recap_shared';
const ref = (userId) => `recap:${userId}`;

const isPlainObject = (v) => v && typeof v === 'object' && !Array.isArray(v);

function checkKeys(raw, field, allowed) {
  const extra = Object.keys(raw).filter((key) => !allowed.includes(key));
  if (extra.length) invalid(field, `${field} only has: ${allowed.join(', ')}.`);
}

function checkInt(v, field, min, max) {
  if (!Number.isSafeInteger(v) || v < min || v > max) invalid(field, `${field} must be a whole number from ${min} to ${max}.`);
  return v;
}

function checkDay(v, field) {
  if (typeof v !== 'string' || !DAY_RE.test(v) || Number.isNaN(Date.parse(`${v}T00:00:00Z`)) || new Date(`${v}T00:00:00Z`).toISOString().slice(0, 10) !== v) {
    invalid(field, `${field} must be a day like 2026-11-30.`);
  }
  return v;
}

/**
 * La scheda che il client manda, controllata. Ogni chiave è facoltativa tranne `period`: una parte spenta nel foglio
 * semplicemente non c'è. Una chiave sconosciuta, un tipo che non esiste o una misura fuori dai limiti è un 400.
 */
export function checkRecap(raw) {
  if (!isPlainObject(raw)) invalid('recap', 'recap must be an object like { "period": "year", ... }.');
  checkKeys(raw, 'recap', ['period', 'year', 'since', 'total_seconds', 'listener', 'top_artists', 'top_songs', 'top_genres', 'longest_streak', 'busiest_day']);
  const recap = { period: checkChoice(raw.period, 'recap', RECAP_PERIODS) };
  if (recap.period === 'year') recap.year = checkInt(raw.year, 'recap', 2000, 2100);
  else if (raw.year != null) invalid('recap', 'recap.year is only for the period "year".');
  if (raw.since != null) recap.since = checkDay(raw.since, 'recap');
  // al massimo dieci anni di ascolto: più di così è un errore del client
  if (raw.total_seconds != null) recap.total_seconds = checkInt(raw.total_seconds, 'recap', 0, 10 * 366 * 86_400);
  if (raw.listener != null) recap.listener = checkChoice(raw.listener, 'recap', LISTENER_TYPES);
  if (raw.top_artists != null) {
    if (!Array.isArray(raw.top_artists) || raw.top_artists.length > MAX_RECAP_ITEMS) invalid('recap', `recap.top_artists is a list of at most ${MAX_RECAP_ITEMS} names.`);
    recap.top_artists = raw.top_artists.map((name) => checkText(name, 'recap', 1, NAME_MAX));
  }
  if (raw.top_songs != null) {
    if (!Array.isArray(raw.top_songs) || raw.top_songs.length > MAX_RECAP_ITEMS) invalid('recap', `recap.top_songs is a list of at most ${MAX_RECAP_ITEMS} songs.`);
    recap.top_songs = raw.top_songs.map((song) => {
      if (!isPlainObject(song)) invalid('recap', 'Every entry of recap.top_songs is an object like { "title": "...", "artist": "..." }.');
      checkKeys(song, 'recap', ['title', 'artist']);
      return { title: checkText(song.title, 'recap', 1, TITLE_MAX), artist: checkText(song.artist ?? '', 'recap', 0, NAME_MAX) };
    });
  }
  if (raw.top_genres != null) {
    if (!Array.isArray(raw.top_genres) || raw.top_genres.length > MAX_RECAP_GENRES) invalid('recap', `recap.top_genres is a list of at most ${MAX_RECAP_GENRES} names.`);
    recap.top_genres = raw.top_genres.map((name) => checkText(name, 'recap', 1, GENRE_MAX));
  }
  if (raw.longest_streak != null) recap.longest_streak = checkInt(raw.longest_streak, 'recap', 0, 3660);
  if (raw.busiest_day != null) recap.busiest_day = checkDay(raw.busiest_day, 'recap');
  const parts = ['total_seconds', 'listener', 'top_artists', 'top_songs', 'top_genres', 'longest_streak', 'busiest_day'];
  if (!parts.some((key) => recap[key] != null && !(Array.isArray(recap[key]) && recap[key].length === 0))) {
    invalid('recap', 'Turn on at least one part of the card to share it.');
  }
  return recap;
}

const parse = (text) => {
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
};

/** L'indirizzo della pagina pubblica: RECAP_PUBLIC_BASE se c'è (per esempio la pagina sul sito), altrimenti questo server. */
export function publicUrl(c, handle) {
  const base = typeof c.env.RECAP_PUBLIC_BASE === 'string' && /^https:\/\//.test(c.env.RECAP_PUBLIC_BASE)
    ? c.env.RECAP_PUBLIC_BASE.replace(/\/+$/, '')
    : `${c.url.origin}/v1/recap`;
  return `${base}/${encodeURIComponent(handle)}`;
}

/** La scheda com'è nelle risposte. `forOwner`: chi l'ha condivisa vede tutto, gli altri non vedono le ore se lui non sta in classifica. */
function recapJson(c, row, owner, forOwner) {
  const recap = parse(row.data) ?? { period: 'all_time' };
  if (!forOwner && !owner.leaderboard) delete recap.total_seconds;
  const out = { ...recap, visibility: row.visibility, updated_at: row.updated_at };
  if (forOwner) {
    out.public_url = row.visibility === 'everyone' ? publicUrl(c, owner.handle) : null;
    out.image = mediaJson(row.image);
  }
  return out;
}

// GET /v1/me/recap: la mia scheda condivisa, o null.
export async function getMyRecap(c) {
  const row = await c.db.prepare('SELECT * FROM recaps WHERE user_id = ?1').bind(c.me.id).first();
  return json({ recap: row ? recapJson(c, row, c.me, true) : null });
}

// PUT /v1/me/recap { recap, visibility, tell_friends }: condivide (o sostituisce) la scheda.
export async function putMyRecap(c) {
  const body = await readJson(c.request);
  checkKeys(body, 'body', ['recap', 'visibility', 'tell_friends']);
  const recap = checkRecap(body.recap);
  const visibility = checkChoice(body.visibility, 'visibility', RECAP_VISIBILITY);
  const tell = body.tell_friends == null ? false : checkBool(body.tell_friends, 'tell_friends');
  const now = c.now;
  const before = await c.db.prepare('SELECT * FROM recaps WHERE user_id = ?1').bind(c.me.id).first();
  // L'avviso agli amici: mai più di uno ogni 7 giorni, anche togliendo e rimettendo la scheda. Il momento dell'ultimo
  // sta in counters (la riga della scheda sparisce con Remove, questo no).
  // Senza amici non si avvisa nessuno, e il turno dei 7 giorni non si consuma.
  const [last, friends] = await c.db.batch([
    c.db.prepare('SELECT value AS at FROM counters WHERE key = ?1').bind(`recap-told:${c.me.id}`),
    c.db.prepare('SELECT count(*) AS n FROM friends WHERE user_id = ?1').bind(c.me.id),
  ]);
  const lastAt = last.results[0]?.at;
  const canTell = tell && (friends.results[0]?.n ?? 0) > 0 && (!lastAt || now - lastAt >= TELL_FRIENDS_EVERY_MS);
  // A ogni invio l'immagine di prima va via: mostrerebbe parti che magari ora sono spente. Il client la rimanda (solo
  // con «everyone»).
  const oldImage = mediaKey(before?.image);
  const statements = [
    c.db
      .prepare(
        `INSERT INTO recaps (user_id, data, visibility, image, created_at, updated_at) VALUES (?1, ?2, ?3, NULL, ?4, ?4)
         ON CONFLICT (user_id) DO UPDATE SET data = ?2, visibility = ?3, image = NULL, updated_at = ?4`,
      )
      .bind(c.me.id, JSON.stringify(recap), visibility, now),
  ];
  if (oldImage) statements.push(c.db.prepare('DELETE FROM media WHERE key = ?1').bind(oldImage));
  if (canTell) {
    // un avviso per amico, in una sola istruzione; quelli vecchi della stessa scheda vanno via prima
    statements.push(
      unnotify(c.db, KIND, ref(c.me.id)),
      c.db
        .prepare(
          `INSERT INTO notifications (id, user_id, kind, from_id, ref, data, created_at)
           SELECT lower(hex(randomblob(4)) || '-' || hex(randomblob(2)) || '-4' || substr(hex(randomblob(2)), 2) || '-' || hex(randomblob(2)) || '-' || hex(randomblob(6))),
                  f.friend_id, ?2, ?1, ?3, '{}', ?4
           FROM friends f WHERE f.user_id = ?1`,
        )
        .bind(c.me.id, KIND, ref(c.me.id), now),
      c.db
        .prepare('INSERT INTO counters (key, value) VALUES (?1, ?2) ON CONFLICT (key) DO UPDATE SET value = ?2')
        .bind(`recap-told:${c.me.id}`, now),
    );
  }
  await c.db.batch(statements);
  if (oldImage) await c.env.MEDIA.delete(oldImage);
  const row = await c.db.prepare('SELECT * FROM recaps WHERE user_id = ?1').bind(c.me.id).first();
  return json({ recap: recapJson(c, row, c.me, true), told_friends: canTell });
}

// DELETE /v1/me/recap: toglie la scheda, l'immagine e gli avvisi mandati agli amici.
export async function deleteMyRecap(c) {
  const row = await c.db.prepare('SELECT image FROM recaps WHERE user_id = ?1').bind(c.me.id).first();
  if (!row) return noContent();
  const key = mediaKey(row.image);
  // tutto insieme: o va via tutto o niente
  await c.db.batch([
    unnotify(c.db, KIND, ref(c.me.id)),
    c.db.prepare('DELETE FROM recaps WHERE user_id = ?1').bind(c.me.id),
    c.db.prepare('DELETE FROM media WHERE key = ?1').bind(key ?? ''),
  ]);
  if (key) await c.env.MEDIA.delete(key);
  return noContent();
}

// PUT /v1/me/recap/image (PNG, JPEG o WebP, ferma): l'immagine della scheda per l'anteprima del link pubblico. Solo con
// `everyone`.
export async function putMyRecapImage(c) {
  const row = await c.db.prepare('SELECT visibility, image FROM recaps WHERE user_id = ?1').bind(c.me.id).first();
  if (!row) fail(409, 'recap_not_shared', 'Share your year in music first.');
  if (row.visibility !== 'everyone') fail(409, 'recap_not_public', 'The link preview is only for a card everyone can see.');
  const image = await storeImage(c, {
    kind: 'recap',
    ownerId: c.me.id,
    max: MAX_RECAP_IMAGE_BYTES,
    oldKey: mediaKey(row.image),
    cacheControl: RECAP_IMAGE_CACHE,
    // solo se la scheda è ancora per tutti: un Remove o un passaggio agli amici nel frattempo vince
    set: (img) => c.db.prepare("UPDATE recaps SET image = ?2 WHERE user_id = ?1 AND visibility = 'everyone'").bind(c.me.id, JSON.stringify(img)),
  });
  const now = await c.db.prepare('SELECT image FROM recaps WHERE user_id = ?1').bind(c.me.id).first();
  if (mediaKey(now?.image) !== image.key) {
    // la scheda è cambiata mentre l'immagine saliva: l'immagine non resta orfana
    await removeImage(c, image.key, c.db.prepare('SELECT 1'));
    fail(409, 'recap_not_public', 'The link preview is only for a card everyone can see.');
  }
  if (image.animated) {
    // un'anteprima è una sola immagine ferma
    await removeImage(c, image.key, c.db.prepare('UPDATE recaps SET image = NULL WHERE user_id = ?1').bind(c.me.id));
    fail(400, 'invalid_image', 'The preview must be a still image.');
  }
  return json({ image: mediaJson(image) });
}

/** La riga della scheda e di chi l'ha condivisa, se chi chiede la può vedere. `viewerId` nullo: chi non ha un account. */
async function visibleRecap(c, rawHandle, viewerId) {
  const handle = normalizeHandle(rawHandle);
  if (!handle || !HANDLE_RE.test(handle)) return null;
  const row = await c.db
    .prepare(
      `SELECT r.*, u.id AS owner_id, u.handle AS owner_handle, u.display_name AS owner_name, u.leaderboard AS owner_leaderboard,
         (SELECT 1 FROM friends f WHERE f.user_id = ?2 AND f.friend_id = u.id) AS is_friend,
         ${blockedSql('?2', 'u.id')} AS blocked
       FROM users u JOIN recaps r ON r.user_id = u.id
       WHERE u.handle = ?1 AND u.email_verified = 1`,
    )
    .bind(handle, viewerId ?? '')
    .first();
  if (!row || row.blocked) return null;
  const self = viewerId != null && row.owner_id === viewerId;
  if (!self && row.visibility !== 'everyone' && !row.is_friend) return null;
  return { row, self, owner: { id: row.owner_id, handle: row.owner_handle, display_name: row.owner_name, leaderboard: row.owner_leaderboard } };
}

// GET /v1/users/<handle>/recap: la scheda di qualcuno, se la posso vedere; altrimenti { recap: null } (mai un errore
// che dica se c'è: chi non è amico non deve sapere che esiste una scheda solo per gli amici).
export async function getUserRecap(c, rawHandle) {
  const found = await visibleRecap(c, rawHandle, c.me.id);
  if (!found) return json({ recap: null });
  return json({ recap: recapJson(c, found.row, found.owner, found.self) });
}

// ---------- La pagina pubblica ----------

const esc = (s) => String(s).replace(/[&<>"']/g, (ch) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[ch]);

// Il tipo di ascoltatore detto di qualcun altro: niente «tu», niente numeri.
const LISTENERS = {
  starting: ['Just getting started', 'A listening history that is still short.'],
  'night-owl': ['Night owl', 'A big part of the listening happens between midnight and 6 am.'],
  'early-bird': ['Early bird', 'Most plays come before noon.'],
  'daily-ritual': ['Daily ritual', 'Music every day, many days in a row.'],
  loyalist: ['Loyalist', 'One artist makes up a big part of everything played.'],
  'on-repeat': ['On repeat', 'The same songs, again and again.'],
  explorer: ['Explorer', 'There is always someone new.'],
  'genre-hopper': ['Genre hopper', 'No single genre owns the listening.'],
  marathoner: ['Marathoner', 'On listening days, long hours of music.'],
  steady: ['Steady listener', 'A balanced mix of artists, songs and hours.'],
};

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const shortDay = (day) => `${Number(day.slice(8, 10))} ${MONTHS[Number(day.slice(5, 7)) - 1] ?? ''}`;

/** Cosa dice la scheda in alto a destra: l'anno, i 30 giorni o «All time»; con la storia più corta, da quando vale. */
export function periodLabel(recap) {
  if (recap.period === 'all_time') return 'All time';
  if (recap.since) return `Since ${shortDay(recap.since)}`;
  return recap.period === 'year' ? String(recap.year) : 'Last 30 days';
}

function hours(seconds) {
  const h = seconds / 3600;
  if (h >= 10) return [Math.round(h).toLocaleString('en-US'), 'hours listened'];
  if (h >= 1) {
    const one = Math.round(h * 10) / 10;
    return [one === 1 ? '1' : one.toFixed(1), one === 1 ? 'hour listened' : 'hours listened'];
  }
  const m = Math.max(1, Math.round(seconds / 60));
  return [String(m), m === 1 ? 'minute listened' : 'minutes listened'];
}

function cardHtml(recap, owner, name) {
  const parts = [];
  parts.push(`<div class="alto"><span class="marchio">${esc(name)}</span><span class="per">${esc(periodLabel(recap))}</span></div>`);
  parts.push(`<p class="sopra">@${esc(owner.handle)}, year in music</p>`);
  if (recap.total_seconds != null && owner.leaderboard) {
    const [n, unit] = hours(recap.total_seconds);
    parts.push(`<p class="numero"><b>${esc(n)}</b><span>${esc(unit)}</span></p>`);
  }
  const type = recap.listener && LISTENERS[recap.listener];
  if (type) parts.push(`<p class="tipo">${esc(type[0])}</p><p class="frase">${esc(type[1])}</p>`);
  const lists = [];
  if (recap.top_artists?.length) {
    lists.push(`<div class="box"><h2>Top artists</h2><ol>${recap.top_artists.map((a) => `<li>${esc(a)}</li>`).join('')}</ol></div>`);
  }
  if (recap.top_songs?.length) {
    lists.push(`<div class="box"><h2>Top songs</h2><ol>${recap.top_songs.map((s) => `<li>${esc(s.title)}${s.artist ? `<small>${esc(s.artist)}</small>` : ''}</li>`).join('')}</ol></div>`);
  }
  if (lists.length) parts.push(`<div class="due">${lists.join('')}</div>`);
  const small = [];
  if (recap.top_genres?.length) small.push(`<div class="box"><h2>Top genres</h2><p class="piccolo">${recap.top_genres.map(esc).join('<br>')}</p></div>`);
  if (recap.longest_streak >= 2) small.push(`<div class="box"><h2>Longest streak</h2><p>${recap.longest_streak} days</p></div>`);
  if (recap.busiest_day) small.push(`<div class="box"><h2>Busiest day</h2><p>${esc(shortDay(recap.busiest_day))}</p></div>`);
  if (small.length) parts.push(`<div class="tre">${small.join('')}</div>`);
  return parts.join('\n');
}

function pageResponse(status, title, body, meta = '') {
  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex, nofollow">
<meta name="color-scheme" content="dark">
<title>${esc(title)}</title>
${meta}
<style>
:root { --fg: #f3f2f0; --muted: #a5a39e; --dim: #6f6d69; --bg: #0c0d0c; --card: #171717; --box: #212121; --accent: #f71735; }
* { box-sizing: border-box; }
body { margin: 0; min-height: 100vh; background: radial-gradient(120% 60% at 50% 100%, rgba(247, 23, 53, .22), transparent 62%), var(--bg); color: var(--fg); font: 500 16px/1.5 -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif; display: grid; place-items: center; padding: 40px 16px; }
main { width: 100%; max-width: 440px; display: grid; gap: 20px; justify-items: center; }
.scheda { width: 100%; padding: 26px; border-radius: 28px; background: var(--card); display: grid; gap: 4px; }
.alto { display: flex; justify-content: space-between; align-items: center; }
.marchio { font-size: 18px; font-weight: 800; letter-spacing: -.03em; }
.per { padding: 4px 11px; border-radius: 12px; background: #242424; font-size: 13px; font-weight: 700; }
.sopra { margin: 14px 0 0; color: var(--muted); font-weight: 600; font-size: 14px; }
.numero { margin: 0; display: flex; align-items: baseline; gap: 8px; flex-wrap: wrap; }
.numero b { font-size: 76px; line-height: 1; font-weight: 800; letter-spacing: -.06em; color: var(--accent); }
.numero span { font-size: 18px; font-weight: 700; }
.tipo { margin: 10px 0 0; font-size: 28px; font-weight: 800; letter-spacing: -.035em; line-height: 1.1; }
.frase { margin: 0; color: var(--muted); font-size: 14px; }
.due { display: grid; grid-template-columns: 1fr 1fr; gap: 10px; margin-top: 16px; }
.tre { display: grid; grid-template-columns: repeat(3, 1fr); gap: 10px; margin-top: 10px; }
.box { min-width: 0; padding: 12px 13px; border-radius: 16px; background: var(--box); }
.box h2 { margin: 0 0 6px; font-size: 12.5px; color: var(--muted); font-weight: 600; }
.box ol { margin: 0; padding-left: 18px; font-size: 14px; font-weight: 700; }
.box li { margin: 2px 0; overflow-wrap: anywhere; }
.box li::marker { color: var(--dim); }
.box li:first-child::marker { color: var(--accent); }
.box small { display: block; color: var(--muted); font-weight: 600; font-size: 12px; }
.box p { margin: 0; font-size: 18px; font-weight: 800; letter-spacing: -.02em; }
.box p.piccolo { font-size: 14px; letter-spacing: 0; line-height: 1.35; }
.chi { color: var(--muted); font-size: 14px; font-weight: 600; text-decoration: none; }
.chi:hover { color: var(--fg); }
.vuoto { text-align: center; }
.vuoto h1 { margin: 0 0 6px; font-size: 26px; letter-spacing: -.03em; }
.vuoto p { margin: 0; color: var(--muted); }
@media (max-width: 380px) { .tre { grid-template-columns: 1fr 1fr; } .due { grid-template-columns: 1fr; } }
</style>
</head>
<body>
<main>
${body}
</main>
</body>
</html>`;
  return new Response(html, {
    status,
    headers: {
      'content-type': 'text/html; charset=utf-8',
      // niente cache: dopo Remove (o passando ai soli amici) la pagina deve sparire subito, anche dal browser
      'cache-control': 'no-store',
      'x-robots-tag': 'noindex, nofollow',
      'x-content-type-options': 'nosniff',
      'referrer-policy': 'no-referrer',
      'content-security-policy': "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
    },
  });
}

// GET /v1/recap/<handle>: la pagina pubblica, senza accesso. Solo per una scheda che chi l'ha condivisa ha aperto a
// tutti; altrimenti (o dopo Remove) una pagina che dice che non c'è, senza dire se esiste per gli amici.
export async function publicRecapPage(c, rawHandle) {
  const name = appName(c.env);
  const found = await visibleRecap(c, rawHandle, null);
  if (!found || found.row.visibility !== 'everyone') {
    return pageResponse(404, `${name}`, `<div class="vuoto"><h1>Nothing here</h1><p>This year in music isn't shared, or it was removed.</p></div>`);
  }
  const recap = parse(found.row.data) ?? { period: 'all_time' };
  const owner = { ...found.owner, leaderboard: found.row.owner_leaderboard };
  const title = pageTitle(owner.display_name || owner.handle, recap);
  // Le ore nascoste (fuori classifica) non devono uscire nemmeno dall'immagine dell'anteprima, disegnata quando c'erano.
  const image = !owner.leaderboard && recap.total_seconds != null ? null : mediaJson(found.row.image);
  const imageUrl = image ? (image.url.startsWith('http') ? image.url : `${c.url.origin}${image.url}`) : null;
  const meta = [
    `<meta property="og:title" content="${esc(title)}">`,
    `<meta property="og:site_name" content="${esc(name)}">`,
    `<meta property="og:type" content="website">`,
    `<meta property="og:url" content="${esc(publicUrl(c, owner.handle))}">`,
    imageUrl ? `<meta property="og:image" content="${esc(imageUrl)}">` : '',
    imageUrl ? `<meta name="twitter:card" content="summary_large_image">` : '',
  ].filter(Boolean).join('\n');
  return pageResponse(200, title, `<section class="scheda" aria-label="${esc(title)}">\n${cardHtml(recap, owner, name)}\n</section>\n<a class="chi" href="/">What is ${esc(name)}?</a>`, meta);
}

/** Il titolo della pagina e dell'anteprima: «Ada's 2026 in music», «Ada's year in music, since 3 Mar», «Ada's all time in music». */
export function pageTitle(name, recap) {
  if (recap.period === 'all_time') return `${name}'s all time in music`;
  if (recap.since) return `${name}'s year in music, since ${shortDay(recap.since)}`;
  return recap.period === 'year' ? `${name}'s ${recap.year} in music` : `${name}'s last 30 days in music`;
}

/** Per la cancellazione dell'account: la riga della scheda e gli avvisi mandati. Le immagini vanno via con `media`. */
export function wipeRecapStatements(db, userId) {
  return [db.prepare('DELETE FROM recaps WHERE user_id = ?1').bind(userId), db.prepare('DELETE FROM counters WHERE key = ?1').bind(`recap-told:${userId}`)];
}

