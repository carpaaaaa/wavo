// Scoperta: trovare le playlist pubbliche degli altri, cercandole per nome e descrizione o fra le più seguite.
// Si vedono solo le pubbliche (mai quelle col link), di account verificati che le mostrano sul profilo
// (show_playlists) e mai quelle di una coppia bloccata. Le proprie compaiono nella ricerca anche se il profilo
// non le mostra, come sul profilo stesso.

import { json, charLength, decodeCursor, pageLimit, page } from './http.js';
import { playlistJson, PLAYLIST_COLUMNS } from './playlists.js';
import { blockedSql } from './users.js';

const MIN_QUERY = 2;
const MAX_QUERY = 100;

// Una figura per chi non ha messo la copertina: quella del primo brano che ne ha una (solo indirizzi web).
const FIRST_ARTWORK = `(SELECT json_extract(pi.track, '$.artwork') FROM playlist_items pi
  WHERE pi.playlist_id = p.id
    AND (substr(json_extract(pi.track, '$.artwork'), 1, 8) = 'https://' OR substr(json_extract(pi.track, '$.artwork'), 1, 7) = 'http://')
  ORDER BY pi.position, pi.id LIMIT 1)`;

// Le righe che chiunque può trovare, col ruolo di chi chiede (?1). `where`: condizioni in più, con parametri da ?2.
// L'ordine è quello dell'indice playlists_public: più seguite prima, poi le più aggiornate.
function discoverable(where) {
  return `SELECT ${PLAYLIST_COLUMNS},
      (SELECT 1 FROM playlist_collaborators pc WHERE pc.playlist_id = p.id AND pc.user_id = ?1) AS is_collaborator,
      (SELECT 1 FROM playlist_follows pf WHERE pf.playlist_id = p.id AND pf.user_id = ?1) AS is_following,
      ${FIRST_ARTWORK} AS artwork
    FROM playlists p JOIN users u ON u.id = p.owner_id
    WHERE p.visibility = 'public' AND u.email_verified = 1
      AND (u.show_playlists = 1 OR p.owner_id = ?1)
      AND NOT ${blockedSql('?1', 'p.owner_id')}
      ${where}
    ORDER BY p.followers DESC, p.updated_at DESC, p.id`;
}

// Dopo il cursore (followers, updated_at, id), nello stesso ordine di discoverable.
const AFTER = (f, u, i) => `AND (${f} IS NULL OR p.followers < ${f} OR (p.followers = ${f} AND (p.updated_at < ${u} OR (p.updated_at = ${u} AND p.id > ${i}))))`;

function roleOf(row, me) {
  if (row.owner_id === me) return 'owner';
  if (row.is_collaborator) return 'collaborator';
  return row.is_following ? 'follower' : 'viewer';
}

function answer(c, results, limit) {
  const { items, next_cursor } = page(results, limit, (row) => [row.followers, row.updated_at, row.id]);
  return json({ items: items.map((row) => ({ ...playlistJson(row, roleOf(row, c.me.id)), artwork: row.artwork ?? null })), next_cursor });
}

// GET /v1/playlists/search?q=: per pezzo del nome o della descrizione, senza badare a maiuscole (solo lettere
// ASCII: SQLite non sa abbassare le altre). Con meno di 2 caratteri, o più di 100, l'elenco torna vuoto, così un
// client può chiamarla a ogni tasto. instr e non LIKE: niente caratteri jolly da proteggere né tetto alla lunghezza.
export async function searchPlaylists(c) {
  // Si abbassano solo A-Z, come fa lower() di SQLite: «Été» scritto così trova «Été» (con toLowerCase diventerebbe
  // «été» e nel nome, che SQLite lascia «Été», non ci sarebbe più).
  const q = (c.url.searchParams.get('q') || '').trim().replace(/\s+/g, ' ').replace(/[A-Z]/g, (ch) => ch.toLowerCase());
  if (charLength(q) < MIN_QUERY || charLength(q) > MAX_QUERY) return json({ items: [], next_cursor: null });
  const limit = pageLimit(c.url, 20, 50);
  const cursor = decodeCursor(c.url, 3);
  const { results } = await c.db
    .prepare(
      `${discoverable(`AND (instr(lower(p.name), ?2) > 0 OR instr(lower(p.description), ?2) > 0) ${AFTER('?3', '?4', '?5')}`)} LIMIT ?6`,
    )
    .bind(c.me.id, q, cursor?.[0] ?? null, cursor?.[1] ?? null, cursor?.[2] ?? null, limit + 1)
    .all();
  return answer(c, results, limit);
}

// GET /v1/playlists/popular: le pubbliche più seguite degli altri, con almeno un brano. Su un server giovane, dove
// nessuno segue ancora niente, diventano le più aggiornate.
export async function popularPlaylists(c) {
  const limit = pageLimit(c.url, 20, 50);
  const cursor = decodeCursor(c.url, 3);
  const { results } = await c.db
    .prepare(`${discoverable(`AND p.owner_id != ?1 AND p.item_count > 0 ${AFTER('?2', '?3', '?4')}`)} LIMIT ?5`)
    .bind(c.me.id, cursor?.[0] ?? null, cursor?.[1] ?? null, cursor?.[2] ?? null, limit + 1)
    .all();
  return answer(c, results, limit);
}
