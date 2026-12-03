// I gusti di ascolto che una persona condivide con gli amici (impostazione «Share my taste»). Dal 30 novembre 2026 è
// accesa di base per gli account nuovi (le tre INSERT di src/accounts.js, src/google.js e src/discord.js); gli account di
// prima restano come li avevano lasciati, e chiunque la può spegnere.
//
// Cosa sta qui: una sintesi piccola, { top_artists, top_genres, updated_at }, calcolata dal client su quello che
// ascolta e mandata con PATCH /v1/me. Il server non la calcola e non la legge: la controlla (forma, misure), la
// conserva nella colonna users.taste e la mostra agli amici di chi l'ha condivisa, o a tutti se la persona lo sceglie
// (users.taste_audience = everyone). Spegnere l'impostazione la
// cancella. Il confronto fra due persone (la compatibilità) lo fa ogni client, con le due sintesi in mano.

import { fail, json, invalid, byteLength, checkText, decodeCursor, pageLimit, page } from './http.js';

export const MAX_TASTE_ARTISTS = 20;
export const MAX_TASTE_GENRES = 8;
export const MAX_TASTE_BYTES = 4096;
const ARTIST_NAME_MAX = 80;
const GENRE_NAME_MAX = 40;

// Per accorgersi dei doppioni: minuscolo, senza accenti, spazi uniti.
const fold = (name) => name.normalize('NFKD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/\s+/g, ' ');

// Un elenco di { name, weight }: il peso è un numero da 0 (escluso) a 1, di solito quello più alto è 1. Il server lo
// arrotonda a tre decimali e ordina dal più pesante. Una chiave in più, un doppione o un peso fuori misura è un 400.
function checkList(raw, label, max, nameMax) {
  if (!Array.isArray(raw)) invalid('taste', `taste.${label} must be a list.`);
  if (raw.length > max) invalid('taste', `taste.${label} has at most ${max} entries.`);
  const seen = new Set();
  const list = raw.map((entry) => {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) invalid('taste', `Every entry of taste.${label} must be an object like { "name": "...", "weight": 0.5 }.`);
    if (Object.keys(entry).some((key) => key !== 'name' && key !== 'weight')) invalid('taste', `Entries of taste.${label} only have: name, weight.`);
    const name = checkText(entry.name, 'taste', 1, nameMax);
    if (typeof entry.weight !== 'number' || !Number.isFinite(entry.weight) || entry.weight <= 0 || entry.weight > 1) {
      invalid('taste', `A weight in taste.${label} must be a number above 0 and at most 1.`);
    }
    const key = fold(name);
    if (seen.has(key)) invalid('taste', `taste.${label} lists "${name}" twice.`);
    seen.add(key);
    // mai zero dopo l'arrotondamento: sarebbe un artista che non conta ma occupa un posto
    return { name, weight: Math.max(0.001, Math.round(entry.weight * 1000) / 1000) };
  });
  return list.sort((a, b) => b.weight - a.weight || a.name.localeCompare(b.name));
}

/** La sintesi che il client manda, controllata; null se non c'è niente da condividere. `updated_at` lo mette il server. */
export function checkTaste(raw, now) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    invalid('taste', 'taste must be an object like { "top_artists": [], "top_genres": [] } or null.');
  }
  // updated_at si accetta (un client può rimandare quello che ha letto) ma si ignora: il tempo lo dice il server
  if (Object.keys(raw).some((key) => !['top_artists', 'top_genres', 'updated_at'].includes(key))) {
    invalid('taste', 'taste only has: top_artists, top_genres.');
  }
  const top_artists = checkList(raw.top_artists ?? [], 'top_artists', MAX_TASTE_ARTISTS, ARTIST_NAME_MAX);
  const top_genres = checkList(raw.top_genres ?? [], 'top_genres', MAX_TASTE_GENRES, GENRE_NAME_MAX);
  if (!top_artists.length && !top_genres.length) return null;
  const taste = { top_artists, top_genres, updated_at: now };
  if (byteLength(JSON.stringify(taste)) > MAX_TASTE_BYTES) invalid('taste', `taste is at most ${MAX_TASTE_BYTES} bytes of JSON.`);
  return taste;
}

/**
 * Dentro PATCH /v1/me: quello che cambia nelle colonne dei gusti. `set` ha già l'eventuale privacy.share_taste.
 * - la sintesi si accetta solo se dopo questa richiesta la condivisione è accesa (400 taste_not_shared);
 * - spegnere la condivisione cancella la sintesi, anche se la richiesta non la nomina;
 * - `taste: null` la cancella e lascia la condivisione com'è.
 */
export function applyTaste(body, set, me, now) {
  const sharing = 'share_taste' in set ? Boolean(set.share_taste) : Boolean(me.share_taste);
  if ('share_taste' in set && !sharing) set.taste = null;
  if (!('taste' in body)) return;
  if (body.taste == null) {
    set.taste = null;
    return;
  }
  const taste = checkTaste(body.taste, now);
  if (taste && !sharing) fail(400, 'taste_not_shared', 'Turn on Share my taste before publishing your taste.');
  set.taste = taste ? JSON.stringify(taste) : null;
}

/** La sintesi come sta nel database, in JSON, o null. */
export function tasteJson(text) {
  if (!text) return null;
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

/**
 * Quello che chi guarda può vedere: la propria sempre, quella di un amico se la condivide, quella degli altri solo se
 * la persona la mostra a tutti (taste_audience = everyone). Chi è bloccato non arriva a vedere il profilo.
 */
export function tasteFor(u, relation) {
  if (!u.share_taste || !u.taste) return null;
  if (relation === 'self' || relation === 'friend' || u.taste_audience === 'everyone') return tasteJson(u.taste);
  return null;
}

// GET /v1/friends/taste?cursor=&limit=: i gusti degli amici che li condividono, per mostrare la compatibilità
// nell'elenco degli amici con una richiesta sola. Solo amici (un blocco toglie l'amicizia). A pagine, per id.
export async function friendsTaste(c) {
  const limit = pageLimit(c.url, 50, 100);
  const cursor = decodeCursor(c.url, 1);
  const { results } = await c.db
    .prepare(
      `SELECT u.id, u.taste FROM friends f JOIN users u ON u.id = f.friend_id
       WHERE f.user_id = ?1 AND u.share_taste = 1 AND u.taste IS NOT NULL AND (?2 IS NULL OR u.id > ?2)
       ORDER BY u.id LIMIT ?3`,
    )
    .bind(c.me.id, cursor?.[0] ?? null, limit + 1)
    .all();
  const { items, next_cursor } = page(results, limit, (row) => [row.id]);
  return json({ items: items.map((row) => ({ user_id: row.id, taste: tasteJson(row.taste) })), next_cursor });
}
