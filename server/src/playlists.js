// Playlist: elenchi ordinati di brani, privati, col link o pubblici, anche a più mani.
// Chi non può vedere una playlist riceve 404, non 403: non deve nemmeno sapere che esiste.

import * as auth from './auth.js';
import {
  fail, json, noContent, notFound, forbidden, readJson, invalid, checkText, checkBool, checkChoice, optColor, checkUuid,
  decodeCursor, pageLimit, page, MAX_BULK_BODY,
} from './http.js';
import { checkSnapshot, jsonChunks } from './tracks.js';
import { compactFrom, mediaJson, mediaKey, U_COLUMNS, blockedSql, areFriends } from './users.js';
import { storeImage, removeImage, MAX_COVER_BYTES } from './media.js';
import { notify } from './notifications.js';
import { award, CURATOR_BADGES } from './badges.js';
import { logActivity } from './playlist-activity.js';

export const MAX_PLAYLISTS = 2000;
export const MAX_ITEMS = 10_000;
const MAX_ITEMS_PER_REQUEST = 500;
const MAX_COLLABORATORS = 50;
const MAX_FOLLOWS = 2000;
const VISIBILITIES = ['private', 'link', 'public'];
// Distanza fra due posizioni vicine quando si aggiunge in fondo o si rinumera, e spazio minimo per infilarsi in mezzo.
const GAP = 1024;
const MIN_STEP = 1e-6;

export const PLAYLIST_COLUMNS = `p.id, p.owner_id, p.name, p.description, p.visibility, p.collaborative, p.accent, p.pinned, p.cover,
  p.item_count, p.followers, p.created_at, p.updated_at, ${U_COLUMNS}`;

// role: owner, collaborator, follower o viewer. pinned vale solo per il proprietario.
export function playlistJson(row, role, collaborators = undefined) {
  const out = {
    id: row.id,
    name: row.name,
    description: row.description,
    visibility: row.visibility,
    collaborative: Boolean(row.collaborative),
    accent: row.accent ?? null,
    cover: mediaJson(row.cover),
    owner: compactFrom(row),
    item_count: row.item_count,
    followers: row.followers,
    role,
    pinned: role === 'owner' && Boolean(row.pinned),
    created_at: row.created_at,
    updated_at: row.updated_at,
  };
  if (collaborators) out.collaborators = collaborators;
  return out;
}

const itemJson = (row) => ({ id: row.id, track: JSON.parse(row.track), added_by: row.added_by ?? null, added_at: row.added_at });

const checkName = (raw) => checkText(raw, 'name', 1, 100);
const checkDescription = (raw) => (raw == null ? '' : checkText(raw, 'description', 0, 300, { multiline: true }));

// La playlist come la può vedere chi chiede, con il suo ruolo, oppure 404. Privata: solo proprietario e
// collaboratori. Col link o pubblica: chiunque abbia l'id, tranne chi è bloccato (in un verso o nell'altro).
export async function load(c, rawId) {
  const id = String(rawId || '').toLowerCase();
  const row = await c.db
    .prepare(
      `SELECT ${PLAYLIST_COLUMNS},
         (SELECT 1 FROM playlist_collaborators pc WHERE pc.playlist_id = p.id AND pc.user_id = ?2) AS is_collaborator,
         (SELECT 1 FROM playlist_follows pf WHERE pf.playlist_id = p.id AND pf.user_id = ?2) AS is_following,
         (SELECT count(*) FROM playlist_collaborators pc2 WHERE pc2.playlist_id = p.id) AS collab_count,
         ${blockedSql('?2', 'p.owner_id')} AS blocked
       FROM playlists p JOIN users u ON u.id = p.owner_id WHERE p.id = ?1`,
    )
    .bind(id, c.me.id)
    .first();
  if (!row) notFound('Playlist not found.');
  if (row.owner_id === c.me.id) row.role = 'owner';
  else if (row.blocked) notFound('Playlist not found.');
  else if (row.is_collaborator) row.role = 'collaborator';
  else if (row.visibility === 'private') notFound('Playlist not found.');
  else row.role = row.is_following ? 'follower' : 'viewer';
  return row;
}

async function loadOwned(c, rawId) {
  const row = await load(c, rawId);
  if (row.role !== 'owner') forbidden('Only the owner of the playlist can do this.');
  return row;
}

// Chi può cambiare i brani: il proprietario, e i collaboratori finché la playlist è a più mani.
async function loadEditable(c, rawId) {
  const row = await load(c, rawId);
  if (row.role !== 'owner' && !(row.role === 'collaborator' && row.collaborative)) forbidden('You cannot change the tracks of this playlist.');
  return row;
}

async function collaboratorsOf(c, playlistId) {
  const { results } = await c.db
    .prepare(`SELECT ${U_COLUMNS} FROM playlist_collaborators pc JOIN users u ON u.id = pc.user_id WHERE pc.playlist_id = ?1 ORDER BY pc.created_at`)
    .bind(playlistId)
    .all();
  return results.map(compactFrom);
}

// Dopo ogni modifica ai brani: il conto si rifà sulle righe vere, così non può sbagliare.
const recount = (db, playlistId, now) =>
  db
    .prepare('UPDATE playlists SET item_count = (SELECT count(*) FROM playlist_items WHERE playlist_id = ?1), updated_at = ?2 WHERE id = ?1')
    .bind(playlistId, now);

const recountFollowers = (db, playlistId) =>
  db.prepare('UPDATE playlists SET followers = (SELECT count(*) FROM playlist_follows WHERE playlist_id = ?1) WHERE id = ?1').bind(playlistId);

// ---------- Elenchi ----------

// Le mie, quelle a cui collaboro e quelle che seguo, dalla più aggiornata.
export async function listPlaylists(c) {
  const limit = pageLimit(c.url, 100, 200);
  const cursor = decodeCursor(c.url, 2);
  const { results } = await c.db
    .prepare(
      `SELECT * FROM (
         SELECT ${PLAYLIST_COLUMNS}, 'owner' AS role FROM playlists p JOIN users u ON u.id = p.owner_id WHERE p.owner_id = ?1
         UNION ALL
         SELECT ${PLAYLIST_COLUMNS}, 'collaborator' FROM playlist_collaborators pc JOIN playlists p ON p.id = pc.playlist_id
           JOIN users u ON u.id = p.owner_id WHERE pc.user_id = ?1
         UNION ALL
         SELECT ${PLAYLIST_COLUMNS}, 'follower' FROM playlist_follows pf JOIN playlists p ON p.id = pf.playlist_id
           JOIN users u ON u.id = p.owner_id WHERE pf.user_id = ?1 AND p.visibility = 'public'
       )
       WHERE (?2 IS NULL OR updated_at < ?2 OR (updated_at = ?2 AND id > ?3))
       ORDER BY updated_at DESC, id LIMIT ?4`,
    )
    .bind(c.me.id, cursor?.[0] ?? null, cursor?.[1] ?? null, limit + 1)
    .all();
  const { items, next_cursor } = page(results, limit, (row) => [row.updated_at, row.id]);
  return json({ items: items.map((row) => playlistJson(row, row.role)), next_cursor });
}

// ---------- Una playlist ----------

export async function createPlaylist(c) {
  const body = await readJson(c.request);
  const name = checkName(body.name);
  const description = checkDescription(body.description);
  const visibility = body.visibility == null ? 'private' : checkChoice(body.visibility, 'visibility', VISIBILITIES);
  const collaborative = body.collaborative == null ? false : checkBool(body.collaborative, 'collaborative');
  const accent = optColor(body.accent, 'accent');
  const id = await insertPlaylist(c, { name, description, visibility, collaborative, accent });
  return json({ playlist: playlistJson(await load(c, id), 'owner', []) }, 201);
}

async function insertPlaylist(c, { name, description, visibility, collaborative, accent }) {
  const owned = await c.db.prepare('SELECT count(*) AS n FROM playlists WHERE owner_id = ?1').bind(c.me.id).first();
  if (owned.n >= MAX_PLAYLISTS) fail(403, 'playlists_full', `Limit reached: at most ${MAX_PLAYLISTS} playlists per account.`);
  const id = crypto.randomUUID();
  const now = Date.now();
  await c.db
    .prepare(
      `INSERT INTO playlists (id, owner_id, name, description, visibility, collaborative, accent, created_at, updated_at)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?8)`,
    )
    .bind(id, c.me.id, name, description, visibility, collaborative ? 1 : 0, accent, now)
    .run();
  return id;
}

// Con i brani, a pagine: { playlist, items, next_cursor }.
export async function getPlaylist(c, rawId) {
  const row = await load(c, rawId);
  const limit = pageLimit(c.url, 500, 1000);
  const cursor = decodeCursor(c.url, 2);
  const { results } = await c.db
    .prepare(
      `SELECT id, position, track, added_by, added_at FROM playlist_items
       WHERE playlist_id = ?1 AND (?2 IS NULL OR (position, id) > (?2, ?3))
       ORDER BY position, id LIMIT ?4`,
    )
    .bind(row.id, cursor?.[0] ?? null, cursor?.[1] ?? null, limit + 1)
    .all();
  const { items, next_cursor } = page(results, limit, (item) => [item.position, item.id]);
  return json({ playlist: playlistJson(row, row.role, await collaboratorsOf(c, row.id)), items: items.map(itemJson), next_cursor });
}

export async function patchPlaylist(c, rawId) {
  const row = await loadOwned(c, rawId);
  const body = await readJson(c.request);
  const set = {};
  if ('name' in body) set.name = checkName(body.name);
  if ('description' in body) set.description = checkDescription(body.description);
  if ('visibility' in body) set.visibility = checkChoice(body.visibility, 'visibility', VISIBILITIES);
  if ('collaborative' in body) set.collaborative = checkBool(body.collaborative, 'collaborative') ? 1 : 0;
  if ('accent' in body) set.accent = optColor(body.accent, 'accent');
  if ('pinned' in body) set.pinned = checkBool(body.pinned, 'pinned') ? 1 : 0;
  const columns = Object.keys(set);
  if (columns.length) {
    const now = Date.now();
    const statements = [
      c.db
        .prepare(`UPDATE playlists SET ${columns.map((name, i) => `${name} = ?${i + 3}`).join(', ')}, updated_at = ?2 WHERE id = ?1`)
        .bind(row.id, now, ...columns.map((name) => set[name])),
    ];
    // Si seguono solo le playlist pubbliche: se smette di esserlo, chi la seguiva non la segue più.
    if (set.visibility && set.visibility !== 'public' && row.visibility === 'public') {
      statements.push(c.db.prepare('DELETE FROM playlist_follows WHERE playlist_id = ?1').bind(row.id), recountFollowers(c.db, row.id));
    }
    await c.db.batch(statements);
  }
  return json({ playlist: playlistJson(await load(c, row.id), 'owner', await collaboratorsOf(c, row.id)) });
}

export async function deletePlaylist(c, rawId) {
  const row = await loadOwned(c, rawId);
  const cover = mediaKey(row.cover);
  await c.db.batch([
    c.db.prepare('DELETE FROM playlist_items WHERE playlist_id = ?1').bind(row.id),
    c.db.prepare('DELETE FROM playlist_collaborators WHERE playlist_id = ?1').bind(row.id),
    c.db.prepare('DELETE FROM playlist_activity WHERE playlist_id = ?1').bind(row.id),
    c.db.prepare('DELETE FROM playlist_follows WHERE playlist_id = ?1').bind(row.id),
    c.db.prepare(`DELETE FROM notifications WHERE ref = ?1 AND kind = 'playlist_invite'`).bind(row.id),
    c.db.prepare('DELETE FROM media WHERE key = ?1').bind(cover ?? ''),
    c.db.prepare('DELETE FROM playlists WHERE id = ?1').bind(row.id),
  ]);
  if (cover) await c.env.MEDIA.delete(cover);
  return noContent();
}

// ---------- Copertina ----------

export async function putCover(c, rawId) {
  const row = await loadOwned(c, rawId);
  const image = await storeImage(c, {
    kind: 'cover',
    ownerId: c.me.id,
    max: MAX_COVER_BYTES,
    oldKey: mediaKey(row.cover),
    set: (img) => c.db.prepare('UPDATE playlists SET cover = ?2, updated_at = ?3 WHERE id = ?1').bind(row.id, JSON.stringify(img), Date.now()),
  });
  return json({ cover: mediaJson(image) });
}

export async function deleteCover(c, rawId) {
  const row = await loadOwned(c, rawId);
  await removeImage(c, mediaKey(row.cover), c.db.prepare('UPDATE playlists SET cover = NULL, updated_at = ?2 WHERE id = ?1').bind(row.id, Date.now()));
  return noContent();
}

// ---------- Brani ----------

// Rinumera tutta la playlist a passi di GAP, nello stesso ordine: serve quando fra due vicini non c'è più spazio.
const renumber = (db, playlistId) =>
  db
    .prepare(
      `UPDATE playlist_items SET position = r.rn * ${GAP}.0
       FROM (SELECT id, row_number() OVER (ORDER BY position, id) AS rn FROM playlist_items WHERE playlist_id = ?1) r
       WHERE playlist_items.id = r.id`,
    )
    .bind(playlistId)
    .run();

// Le `n` posizioni per infilarsi dopo `after`: un id (dopo quel brano), null (in cima) o undefined (in fondo).
// `skip`: il brano che si sta spostando, da non contare fra i vicini.
async function positionsAfter(db, playlistId, after, n, skip = '') {
  if (after === undefined) {
    const last = await db.prepare('SELECT max(position) AS p FROM playlist_items WHERE playlist_id = ?1 AND id != ?2').bind(playlistId, skip).first();
    return Array.from({ length: n }, (_, i) => (last?.p ?? 0) + GAP * (i + 1));
  }
  for (let attempt = 0; ; attempt++) {
    let low = null;
    if (after !== null) {
      const anchor = await db.prepare('SELECT position FROM playlist_items WHERE id = ?1 AND playlist_id = ?2').bind(after, playlistId).first();
      if (!anchor) fail(404, 'item_not_found', 'The item to insert after is not in this playlist.');
      low = anchor.position;
    }
    const next = await db
      .prepare('SELECT min(position) AS p FROM playlist_items WHERE playlist_id = ?1 AND id != ?3 AND (?2 IS NULL OR position > ?2)')
      .bind(playlistId, low, skip)
      .first();
    const high = next?.p ?? null;
    if (high === null) return Array.from({ length: n }, (_, i) => (low ?? 0) + GAP * (i + 1));
    if (low === null) return Array.from({ length: n }, (_, i) => high - GAP * (n - i));
    const step = (high - low) / (n + 1);
    if (step >= MIN_STEP || attempt > 0) return Array.from({ length: n }, (_, i) => low + step * (i + 1));
    await renumber(db, playlistId);
  }
}

function afterParam(body) {
  if (!('after_item' in body)) return undefined;
  if (body.after_item === null) return null;
  if (typeof body.after_item !== 'string' || !body.after_item) invalid('after_item', 'after_item must be an item id or null.');
  return body.after_item;
}

// { tracks: [istantanea], after_item? }: dopo un brano, in cima (after_item: null) o in fondo (senza after_item).
export async function addItems(c, rawId) {
  const row = await loadEditable(c, rawId);
  const body = await readJson(c.request, MAX_BULK_BODY);
  if (!Array.isArray(body.tracks) || body.tracks.length === 0) invalid('tracks', 'tracks must be a list of track snapshots.');
  if (body.tracks.length > MAX_ITEMS_PER_REQUEST) fail(400, 'too_many', `At most ${MAX_ITEMS_PER_REQUEST} tracks per request: split them into several calls.`);
  const tracks = body.tracks.map((track) => checkSnapshot(track, 'track'));
  const after = afterParam(body);
  if (row.item_count + tracks.length > MAX_ITEMS) fail(403, 'playlist_full', `Limit reached: at most ${MAX_ITEMS} tracks per playlist.`);

  const now = Date.now();
  const positions = await positionsAfter(c.db, row.id, after, tracks.length);
  const items = tracks.map((track, i) => ({ id: auth.newItemId(), p: positions[i], t: track }));
  await c.db.batch([
    ...jsonChunks(items).map((chunk) =>
      c.db
        .prepare(
          `INSERT INTO playlist_items (id, playlist_id, position, track, added_by, added_at)
           SELECT json_extract(value, '$.id'), ?1, json_extract(value, '$.p'), json_extract(value, '$.t'), ?2, ?3 FROM json_each(?4)`,
        )
        .bind(row.id, c.me.id, now, chunk),
    ),
    recount(c.db, row.id, now),
  ]);
  await logActivity(c, row, { kind: 'add', count: tracks.length, tracks });
  return json({ items: items.map((item) => ({ id: item.id, track: JSON.parse(item.t), added_by: c.me.id, added_at: now })) }, 201);
}

export async function removeItems(c, rawId) {
  const row = await loadEditable(c, rawId);
  const body = await readJson(c.request);
  const ids = body.item_ids;
  if (!Array.isArray(ids) || ids.length === 0 || ids.some((id) => typeof id !== 'string')) invalid('item_ids', 'item_ids must be a list of item ids.');
  if (ids.length > MAX_ITEMS_PER_REQUEST) fail(400, 'too_many', `At most ${MAX_ITEMS_PER_REQUEST} items per request.`);
  const now = Date.now();
  // Per il registro dei collaboratori: i primi brani che stanno per andare via (solo se la playlist ne ha).
  const leaving = row.collab_count
    ? (await c.db.prepare('SELECT track FROM playlist_items WHERE playlist_id = ?1 AND id IN (SELECT value FROM json_each(?2)) LIMIT 3').bind(row.id, JSON.stringify(ids)).all()).results
    : [];
  const [removed] = await c.db.batch([
    c.db.prepare('DELETE FROM playlist_items WHERE playlist_id = ?1 AND id IN (SELECT value FROM json_each(?2))').bind(row.id, JSON.stringify(ids)),
    recount(c.db, row.id, now),
  ]);
  if (removed.meta.changes > 0) await logActivity(c, row, { kind: 'remove', count: removed.meta.changes, tracks: leaving.map((r) => r.track) });
  return noContent();
}

// { item_id, after_item? }: dopo un altro brano, o in cima se after_item manca o è null.
export async function moveItem(c, rawId) {
  const row = await loadEditable(c, rawId);
  const body = await readJson(c.request);
  if (typeof body.item_id !== 'string' || !body.item_id) invalid('item_id', 'item_id must be an item id.');
  const after = afterParam(body) ?? null;
  if (after === body.item_id) invalid('after_item', 'An item cannot be moved after itself.');
  const item = await c.db.prepare('SELECT id, track FROM playlist_items WHERE id = ?1 AND playlist_id = ?2').bind(body.item_id, row.id).first();
  if (!item) fail(404, 'item_not_found', 'This item is not in this playlist.');
  const [position] = await positionsAfter(c.db, row.id, after, 1, item.id);
  const now = Date.now();
  await c.db.batch([
    c.db.prepare('UPDATE playlist_items SET position = ?2 WHERE id = ?1').bind(item.id, position),
    c.db.prepare('UPDATE playlists SET updated_at = ?2 WHERE id = ?1').bind(row.id, now),
  ]);
  await logActivity(c, row, { kind: 'move', tracks: [item.track] });
  return noContent();
}

// ---------- Collaboratori ----------

// Solo il proprietario li aggiunge, e solo fra i suoi amici. Vedono la playlist anche se è privata; cambiano i
// brani finché è a più mani (collaborative).
export async function putCollaborator(c, rawId, rawUser) {
  const row = await loadOwned(c, rawId);
  const userId = checkUuid(rawUser, 'user_id');
  if (userId === c.me.id) fail(400, 'self_collaborator', 'You already own this playlist.');
  if (!(await areFriends(c.db, c.me.id, userId))) fail(403, 'not_friends', 'Collaborators must be among your friends.');
  const existing = await c.db.prepare('SELECT 1 AS x FROM playlist_collaborators WHERE playlist_id = ?1 AND user_id = ?2').bind(row.id, userId).first();
  if (existing) return noContent();
  const count = await c.db.prepare('SELECT count(*) AS n FROM playlist_collaborators WHERE playlist_id = ?1').bind(row.id).first();
  if (count.n >= MAX_COLLABORATORS) fail(409, 'collaborators_full', `Limit reached: at most ${MAX_COLLABORATORS} collaborators per playlist.`);
  const now = Date.now();
  await c.db.batch([
    c.db.prepare('INSERT OR IGNORE INTO playlist_collaborators (playlist_id, user_id, created_at) VALUES (?1, ?2, ?3)').bind(row.id, userId, now),
    // Chi collabora non la segue: la trova già fra le sue.
    c.db.prepare('DELETE FROM playlist_follows WHERE playlist_id = ?1 AND user_id = ?2').bind(row.id, userId),
    recountFollowers(c.db, row.id),
    notify(c.db, userId, 'playlist_invite', c.me.id, row.id, { playlist_id: row.id, name: row.name }, now),
  ]);
  await logActivity(c, row, { kind: 'join', subject: userId });
  return noContent();
}

// Il proprietario toglie chi vuole; un collaboratore può togliere solo se stesso.
export async function deleteCollaborator(c, rawId, rawUser) {
  const row = await load(c, rawId);
  const userId = checkUuid(rawUser, 'user_id');
  if (row.role !== 'owner' && !(row.role === 'collaborator' && userId === c.me.id)) forbidden('Only the owner of the playlist can do this.');
  const [removed] = await c.db.batch([
    c.db.prepare('DELETE FROM playlist_collaborators WHERE playlist_id = ?1 AND user_id = ?2').bind(row.id, userId),
    c.db.prepare(`DELETE FROM notifications WHERE ref = ?1 AND kind = 'playlist_invite' AND user_id = ?2`).bind(row.id, userId),
  ]);
  if (removed.meta.changes > 0) await logActivity(c, row, { kind: 'leave', subject: userId });
  return noContent();
}

// ---------- Seguire e copiare ----------

export async function followPlaylist(c, rawId) {
  const row = await load(c, rawId);
  if (row.role === 'owner' || row.role === 'collaborator') fail(409, 'own_playlist', 'This playlist is already among yours.');
  if (row.visibility !== 'public') fail(403, 'not_public', 'Only public playlists can be followed.');
  if (row.role !== 'follower') {
    const count = await c.db.prepare('SELECT count(*) AS n FROM playlist_follows WHERE user_id = ?1').bind(c.me.id).first();
    if (count.n >= MAX_FOLLOWS) fail(409, 'follows_full', `Limit reached: at most ${MAX_FOLLOWS} followed playlists.`);
    const now = Date.now();
    const [, , counted] = await c.db.batch([
      c.db.prepare('INSERT OR IGNORE INTO playlist_follows (playlist_id, user_id, created_at) VALUES (?1, ?2, ?3)').bind(row.id, c.me.id, now),
      recountFollowers(c.db, row.id),
      c.db.prepare('SELECT followers FROM playlists WHERE id = ?1').bind(row.id),
    ]);
    // Una playlist pubblica arrivata a 10, 100 o 1.000 persone che la seguono: il badge di quel livello a chi l'ha fatta.
    const followers = counted.results[0]?.followers ?? 0;
    for (const [badge, soglia] of CURATOR_BADGES) {
      if (followers >= soglia) await award(c.db, row.owner_id, badge, now);
    }
  }
  return noContent();
}

export async function unfollowPlaylist(c, rawId) {
  const id = String(rawId || '').toLowerCase();
  await c.db.batch([
    c.db.prepare('DELETE FROM playlist_follows WHERE playlist_id = ?1 AND user_id = ?2').bind(id, c.me.id),
    recountFollowers(c.db, id),
  ]);
  return noContent();
}

// Una copia privata, mia, di una playlist che posso vedere: stessi brani nello stesso ordine, aggiunti da me adesso.
// La copertina non si copia.
export async function copyPlaylist(c, rawId) {
  const row = await load(c, rawId);
  const body = await readJson(c.request);
  const name = body.name == null ? row.name : checkName(body.name);
  const id = await insertPlaylist(c, { name, description: row.description, visibility: 'private', collaborative: false, accent: row.accent ?? null });
  const now = Date.now();
  await c.db.batch([
    c.db
      .prepare(
        `INSERT INTO playlist_items (id, playlist_id, position, track, added_by, added_at)
         SELECT lower(hex(randomblob(10))), ?1, position, track, ?2, ?3 FROM playlist_items WHERE playlist_id = ?4`,
      )
      .bind(id, c.me.id, now, row.id),
    recount(c.db, id, now),
  ]);
  return json({ playlist: playlistJson(await load(c, id), 'owner', []) }, 201);
}
