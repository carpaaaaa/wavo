// Ascoltare insieme: la parte HTTP. Qui si apre una stanza, si chiede il biglietto per il WebSocket e si invitano
// gli amici; lo stato vivo (coda, tempo, persone) sta nel Durable Object JamRoom (src/room.js), uno per codice.
// Una stanza può avere un titolo, una descrizione e stare fra le pubbliche (i consigliati di GET /v1/jams): vengono con
// qualsiasi sostegno al progetto (le stanze pubbliche di src/perks.js) e stanno nel registro jams, non nel Durable Object.

import * as auth from './auth.js';
import { fail, json, notFound, readJson, invalid, checkBool, checkText, UUID_RE } from './http.js';
import { compactUser, compactFrom, blockedBetween, visibleAvatarRing, U_COLUMNS } from './users.js';
import { notify } from './notifications.js';
import { loadBadges } from './badges.js';
import { requireRoomPerks, ROOM_BADGES } from './perks.js';
import { emptyMusic } from './room-music.js';

// Un biglietto apre un solo WebSocket e vale 30 secondi: sta nell'indirizzo, dove un token di sessione non deve stare.
const TICKET_TTL_MS = 30 * 1000;
const MAX_INVITES = 32;
// I consigliati: al massimo 20 stanze, e a ognuna si chiede chi c'è e cosa suona. Chi non risponde in tempo si salta.
const MAX_LISTED = 20;
// La lista grezza (uguale per tutti) ne prende qualcuna in più: la propria stanza e quelle dei blocchi si tolgono dopo,
// persona per persona, e a chi ne ha qualcuna da togliere devono restarne comunque 20.
const RAW_LISTED = MAX_LISTED + 10;
const INFO_TIMEOUT_MS = 2000;
// Quanti secondi la lista grezza resta in cache (la variabile JAMS_CACHE_SECONDS; 0 la spegne, come nelle prove).
const DEFAULT_CACHE_SECONDS = 30;
const MAX_TITLE = 40;
const MAX_DESCRIPTION = 80;

export const roomStub = (env, code) => env.JAM.get(env.JAM.idFromName(code));

function checkCode(raw) {
  const code = String(raw || '').toUpperCase();
  if (!auth.ROOM_CODE_RE.test(code)) notFound('Room not found.');
  return code;
}

// La stanza nel registro, o 404. Chi è bloccato dall'ospite (o lo ha bloccato) non la vede.
async function findRoom(c, rawCode) {
  const code = checkCode(rawCode);
  const row = await c.db.prepare('SELECT code, host_id, title, description, public FROM jams WHERE code = ?1').bind(code).first();
  if (!row) notFound('Room not found.');
  if (row.host_id !== c.me.id && (await blockedBetween(c.db, c.me.id, row.host_id))) notFound('Room not found.');
  return row;
}

async function roomInfo(c, code) {
  const res = await roomStub(c.env, code).fetch('https://room/info');
  if (!res.ok) notFound('Room not found.');
  return res.json();
}

function settingsFrom(body) {
  const settings = {};
  if (body.guests_can_add != null) settings.guests_can_add = checkBool(body.guests_can_add, 'guests_can_add');
  if (body.guests_can_control != null) settings.guests_can_control = checkBool(body.guests_can_control, 'guests_can_control');
  // Solo gli amici di chi ospita aggiungono brani; tutti gli altri ascoltano e basta (src/room.js).
  if (body.only_friends_add != null) settings.only_friends_add = checkBool(body.only_friends_add, 'only_friends_add');
  return settings;
}

// Titolo (da 1 a 40, vuoto o null = nessuno), descrizione (da 0 a 80, null = vuota) e pubblica (vero o falso):
// solo quelli che arrivano. Una riga sola ciascuno.
function listingFrom(body) {
  const out = {};
  if ('title' in body) out.title = body.title == null ? null : checkText(body.title, 'title', 0, MAX_TITLE) || null;
  if ('description' in body) out.description = body.description == null ? '' : checkText(body.description, 'description', 0, MAX_DESCRIPTION);
  if (body.public != null) out.public = checkBool(body.public, 'public');
  return out;
}

// Scegliere un titolo, una descrizione o i consigliati è di chi ha sostenuto il progetto (supporter, member, founder o
// contributor: le stanze pubbliche di src/perks.js); toglierli si può sempre (anche a chi ha ereditato la stanza, o ha
// perso il diritto). `fields`: quello che è arrivato. Una pubblica senza titolo si può salvare, ma nei consigliati entra
// solo quando il titolo c'è (vedi listJams).
async function checkListing(c, fields) {
  if (fields.title || fields.description || fields.public === true) {
    requireRoomPerks(await loadBadges(c.db, c.me.id, c.now), 'A public room, its title or description');
  }
}

const listingJson = (row) => ({ title: row.title ?? null, description: row.description ?? '', public: Boolean(row.public) });

// Una stanza per volta a testa: chi ne ospita già una riceve 409 col suo codice, così può rientrarci o chiuderla.
export async function createJam(c) {
  const body = await readJson(c.request);
  const settings = { guests_can_add: true, guests_can_control: false, only_friends_add: false, ...settingsFrom(body) };
  const fields = listingFrom(body);
  const listing = { title: null, description: '', public: false, ...fields };
  await checkListing(c, fields);
  const mine = await c.db.prepare('SELECT code FROM jams WHERE host_id = ?1').bind(c.me.id).first();
  if (mine) fail(409, 'already_hosting', 'You are already hosting a room.', { code: mine.code });

  const now = Date.now();
  let code = null;
  for (let attempt = 0; attempt < 5 && !code; attempt++) {
    const candidate = auth.newRoomCode();
    const result = await c.db
      .prepare('INSERT OR IGNORE INTO jams (code, host_id, created_at, title, description, public) VALUES (?1, ?2, ?3, ?4, ?5, ?6)')
      .bind(candidate, c.me.id, now, listing.title, listing.description, listing.public ? 1 : 0)
      .run();
    if (result.meta.changes === 1) code = candidate;
  }
  if (!code) fail(503, 'try_again', 'Could not open a room right now: try again.');
  const res = await roomStub(c.env, code).fetch('https://room/init', {
    method: 'POST',
    body: JSON.stringify({ code, host_id: c.me.id, settings, created_at: now }),
  });
  if (!res.ok) {
    await c.db.prepare('DELETE FROM jams WHERE code = ?1').bind(code).run();
    fail(503, 'try_again', 'Could not open a room right now: try again.');
  }
  return json({ code, host: compactUser(c.me), settings, ...listingJson(listing) }, 201);
}

// Chi ospita, chi c'è e cosa suona, col titolo, la descrizione e se è pubblica. Basta avere il codice.
export async function getJam(c, rawCode) {
  return jamJson(c, await findRoom(c, rawCode));
}

async function jamJson(c, room) {
  const info = await roomInfo(c, room.code);
  let host = info.people.find((p) => p.user_id === info.host_id) ?? null;
  if (host) {
    host = { id: host.user_id, handle: host.handle, display_name: host.display_name, avatar: host.avatar, accent: host.accent };
  } else {
    const row = await c.db.prepare('SELECT id, handle, display_name, avatar, accent FROM users WHERE id = ?1').bind(info.host_id).first();
    host = row ? compactUser(row) : null;
  }
  return json({ code: room.code, host, settings: info.settings, people: info.people, track: info.track, playing: info.playing, ...listingJson(room) });
}

// PATCH /v1/jams/<codice>: titolo, descrizione e pubblica, solo l'ospite di adesso. Risponde come GET.
export async function patchJam(c, rawCode) {
  const room = await findRoom(c, rawCode);
  if (room.host_id !== c.me.id) fail(403, 'not_host', 'Only the host can change the room.');
  const body = await readJson(c.request);
  const fields = listingFrom(body);
  await checkListing(c, fields);
  const next = { ...listingJson(room), ...fields };
  if (Object.keys(fields).length) {
    await c.db
      .prepare('UPDATE jams SET title = ?2, description = ?3, public = ?4 WHERE code = ?1')
      .bind(room.code, next.title, next.description, next.public ? 1 : 0)
      .run();
  }
  return jamJson(c, { ...room, ...next });
}

// Il brano che suona in una stanza come esce nei consigliati: titolo, primo artista e copertina se c'è.
function nowPlaying(track) {
  if (!track || typeof track !== 'object') return null;
  const clip = (text) => (typeof text === 'string' ? text.slice(0, 120) : '');
  const out = { title: clip(track.title), artist: clip(track.artists?.[0]?.name) };
  if (typeof track.artwork === 'string' && /^https?:\/\//.test(track.artwork)) out.artwork = track.artwork;
  return out;
}

/**
 * Chi c'è e cosa suona in una stanza, chiesto al suo Durable Object; null se non risponde (o non in tempo). Passati
 * `timeoutMs` (di base 2 secondi) il segnale annulla la richiesta al Durable Object, così non resta appesa; e la
 * risposta è null comunque, anche se il runtime non la annullasse: una stanza appesa non ferma la lista di tutti.
 */
export async function peek(env, code, timeoutMs = INFO_TIMEOUT_MS) {
  const annulla = new AbortController();
  let timer = null;
  try {
    const tardi = new Promise((resolve) => {
      timer = setTimeout(() => {
        annulla.abort();
        resolve(null);
      }, timeoutMs);
    });
    const res = await Promise.race([roomStub(env, code).fetch('https://room/info', { signal: annulla.signal }), tardi]);
    return res?.ok ? await res.json() : null;
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

/** I secondi di cache della lista grezza: JAMS_CACHE_SECONDS se è un intero da 0 in su, altrimenti 30. */
export function listCacheSeconds(env) {
  const raw = env?.JAMS_CACHE_SECONDS;
  const n = Number(raw);
  return raw != null && raw !== '' && Number.isInteger(n) && n >= 0 ? n : DEFAULT_CACHE_SECONDS;
}

// La lista grezza dei consigliati, uguale per tutti: le stanze pubbliche col titolo il cui ospite ha ancora il diritto
// alle stanze pubbliche (la regola di src/perks.js: supporter, member non scaduto, founder o contributor; con la stessa
// scadenza di loadBadges), con chi c'è, cosa suona e gli artisti di quello che viene dopo (src/room-music.js: il server
// li conta e basta, il confronto coi gusti lo fa il client). Fra le pubbliche si scelgono prima quelle con più persone
// nel registro jam_members (senza svegliare nessuno), poi le più nuove; il numero vero e il brano li dice ogni stanza,
// in parallelo. Una stanza chiusa non è più nel registro (la sveglia del Durable Object cancella la riga); una che non
// risponde si salta. Già in ordine: più persone prima, poi le più nuove.
async function rawRooms(c) {
  const { results } = await c.db
    .prepare(
      `SELECT j.code, j.title, j.description, j.created_at, ${U_COLUMNS}
       FROM jams j JOIN users u ON u.id = j.host_id
       WHERE j.public = 1 AND j.title IS NOT NULL
         AND EXISTS (SELECT 1 FROM user_badges b WHERE b.user_id = j.host_id
                     AND b.badge_id IN (SELECT value FROM json_each(?2)) AND (b.expires_at IS NULL OR b.expires_at > ?3))
       ORDER BY (SELECT count(*) FROM jam_members m WHERE m.code = j.code) DESC, j.created_at DESC, j.code
       LIMIT ?1`,
    )
    .bind(RAW_LISTED, JSON.stringify(ROOM_BADGES), c.now)
    .all();
  const infos = await Promise.all(results.map((row) => peek(c.env, row.code)));
  const rooms = [];
  results.forEach((row, i) => {
    const info = infos[i];
    if (!info) return;
    rooms.push({
      code: row.code,
      title: row.title,
      description: row.description ?? '',
      host: compactFrom(row),
      listeners: Array.isArray(info.people) ? info.people.length : 0,
      now_playing: nowPlaying(info.track),
      // un Durable Object di prima non lo manda: niente artisti, la stanza resta in lista
      music: info.music ?? emptyMusic(),
      created_at: row.created_at,
    });
  });
  rooms.sort((a, b) => b.listeners - a.listeners || b.created_at - a.created_at || (a.code < b.code ? -1 : 1));
  return rooms;
}

// La lista grezza passata dalla cache dei Worker (caches.default, una per data center), con una chiave interna
// sull'indirizzo del server stesso: una sola lettura ogni JAMS_CACHE_SECONDS invece di 20 Durable Object a richiesta.
// Si mette in cache solo la lista uguale per tutti; la cache che non risponde non ferma niente.
async function cachedRawRooms(c) {
  const seconds = listCacheSeconds(c.env);
  const cache = seconds > 0 && typeof caches !== 'undefined' ? caches.default : null;
  const key = cache ? new Request(new URL('/__interno/consigliati', c.url).toString()) : null;
  if (cache) {
    try {
      const hit = await cache.match(key);
      if (hit) return await hit.json();
    } catch {
      // si legge dal registro
    }
  }
  const rooms = await rawRooms(c);
  if (cache) {
    try {
      const headers = { 'content-type': 'application/json', 'cache-control': `max-age=${seconds}` };
      await cache.put(key, new Response(JSON.stringify(rooms), { headers }));
    } catch {
      // la prossima richiesta rifà la lista
    }
  }
  return rooms;
}

// GET /v1/jams: i consigliati, le stanze pubbliche aperte di altri che hanno un titolo, al massimo 20. Dalla lista
// grezza (in cache) si tolgono, persona per persona, la propria stanza e quelle di un blocco, in un verso o nell'altro.
export async function listJams(c) {
  const raw = await cachedRawRooms(c);
  const hosts = [...new Set(raw.map((room) => room.host.id).filter((id) => id !== c.me.id))];
  let blocked = new Set();
  if (hosts.length) {
    const { results } = await c.db
      .prepare(
        `SELECT blocked_id AS id FROM blocks WHERE user_id = ?1 AND blocked_id IN (SELECT value FROM json_each(?2))
         UNION SELECT user_id AS id FROM blocks WHERE blocked_id = ?1 AND user_id IN (SELECT value FROM json_each(?2))`,
      )
      .bind(c.me.id, JSON.stringify(hosts))
      .all();
    blocked = new Set(results.map((row) => row.id));
  }
  const rooms = raw.filter((room) => room.host.id !== c.me.id && !blocked.has(room.host.id)).slice(0, MAX_LISTED);
  return json({ rooms });
}

// Inviti: solo agli amici, e solo da chi è nella stanza (o la ospita). Chi non è amico si salta in silenzio;
// un invito ancora da leggere per la stessa stanza non si ripete.
export async function inviteToJam(c, rawCode) {
  const room = await findRoom(c, rawCode);
  const body = await readJson(c.request);
  const ids = body.user_ids;
  if (!Array.isArray(ids) || ids.length === 0 || ids.length > MAX_INVITES || ids.some((id) => typeof id !== 'string' || !UUID_RE.test(id))) {
    invalid('user_ids', `user_ids must be a list of 1 to ${MAX_INVITES} user ids.`);
  }
  const info = await roomInfo(c, room.code);
  if (info.host_id !== c.me.id && !info.people.some((p) => p.user_id === c.me.id)) fail(403, 'not_in_room', 'Join the room before inviting someone.');

  const { results } = await c.db
    .prepare(
      `SELECT f.friend_id AS id FROM friends f
       WHERE f.user_id = ?1 AND f.friend_id IN (SELECT value FROM json_each(?2))
         AND NOT EXISTS (SELECT 1 FROM notifications n WHERE n.user_id = f.friend_id AND n.from_id = ?1
                         AND n.kind = 'jam_invite' AND n.ref = ?3 AND n.read_at IS NULL)`,
    )
    .bind(c.me.id, JSON.stringify([...new Set(ids)]), room.code)
    .all();
  const now = Date.now();
  if (results.length) {
    await c.db.batch(results.map((row) => notify(c.db, row.id, 'jam_invite', c.me.id, room.code, { code: room.code }, now)));
  }
  return json({ invited: results.map((row) => row.id) });
}

export async function createTicket(c, rawCode) {
  const room = await findRoom(c, rawCode);
  const ticket = auth.newTicket();
  const now = Date.now();
  await c.db.batch([
    c.db.prepare('DELETE FROM jam_tickets WHERE expires_at <= ?1 AND user_id = ?2').bind(now, c.me.id),
    c.db
      .prepare('INSERT INTO jam_tickets (hash, code, user_id, expires_at) VALUES (?1, ?2, ?3, ?4)')
      .bind(await auth.sha256Hex(ticket), room.code, c.me.id, now + TICKET_TTL_MS),
  ]);
  return json({ ticket, expires_at: now + TICKET_TTL_MS });
}

// GET /v1/jams/<codice>/ws?ticket=: senza token, perché un browser non può metterlo in un WebSocket. Il biglietto
// si consuma nella stessa istruzione che lo controlla: due richieste con lo stesso biglietto non passano tutte e due.
export async function openSocket(c, rawCode) {
  const code = checkCode(rawCode);
  if ((c.request.headers.get('upgrade') || '').toLowerCase() !== 'websocket') fail(426, 'upgrade_required', 'This address only speaks WebSocket.');
  const ticket = c.url.searchParams.get('ticket') || '';
  const refused = () => fail(401, 'invalid_ticket', 'Missing, used or expired ticket.');
  if (!auth.TICKET_RE.test(ticket)) refused();
  const used = await c.db
    .prepare('DELETE FROM jam_tickets WHERE hash = ?1 AND code = ?2 AND expires_at > ?3 RETURNING user_id')
    .bind(await auth.sha256Hex(ticket), code, Date.now())
    .first();
  if (!used) refused();
  const user = await c.db
    .prepare('SELECT id, handle, display_name, avatar, accent, avatar_ring FROM users WHERE id = ?1 AND email_verified = 1')
    .bind(used.user_id)
    .first();
  if (!user) refused();
  // L'anello della foto com'è sul profilo, con le stesse regole: la decorazione solo se i badge la aprono, uno stile dei
  // membri solo a chi ha i bonus (se no solid). Si legge entrando: un cambio fatto dentro la stanza si vede rientrando.
  const person = { ...compactUser(user), avatar_ring: visibleAvatarRing(user.avatar_ring, await loadBadges(c.db, user.id, c.now)) };

  // Il profilo viaggia in un'intestazione (codificato: i nomi hanno caratteri che un'intestazione non porta).
  const headers = new Headers({ upgrade: 'websocket', 'x-jam-user': encodeURIComponent(JSON.stringify(person)) });
  const res = await roomStub(c.env, code).fetch('https://room/ws', { headers });
  if (res.status === 101) return res;
  const problem = await res.json().catch(() => ({}));
  fail(res.status, problem.error || 'not_found', problem.message || 'Room not found.');
}
