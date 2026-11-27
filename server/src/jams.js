// Ascoltare insieme: la parte HTTP. Qui si apre una stanza, si chiede il biglietto per il WebSocket e si invitano
// gli amici; lo stato vivo (coda, tempo, persone) sta nel Durable Object JamRoom (src/room.js), uno per codice.

import * as auth from './auth.js';
import { fail, json, notFound, readJson, invalid, checkBool, UUID_RE } from './http.js';
import { compactUser, blockedBetween } from './users.js';
import { notify } from './notifications.js';

// Un biglietto apre un solo WebSocket e vale 30 secondi: sta nell'indirizzo, dove un token di sessione non deve stare.
const TICKET_TTL_MS = 30 * 1000;
const MAX_INVITES = 32;

export const roomStub = (env, code) => env.JAM.get(env.JAM.idFromName(code));

function checkCode(raw) {
  const code = String(raw || '').toUpperCase();
  if (!auth.ROOM_CODE_RE.test(code)) notFound('Room not found.');
  return code;
}

// La stanza nel registro, o 404. Chi è bloccato dall'ospite (o lo ha bloccato) non la vede.
async function findRoom(c, rawCode) {
  const code = checkCode(rawCode);
  const row = await c.db.prepare('SELECT code, host_id FROM jams WHERE code = ?1').bind(code).first();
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
  return settings;
}

// Una stanza per volta a testa: chi ne ospita già una riceve 409 col suo codice, così può rientrarci o chiuderla.
export async function createJam(c) {
  const body = await readJson(c.request);
  const settings = { guests_can_add: true, guests_can_control: false, ...settingsFrom(body) };
  const mine = await c.db.prepare('SELECT code FROM jams WHERE host_id = ?1').bind(c.me.id).first();
  if (mine) fail(409, 'already_hosting', 'You are already hosting a room.', { code: mine.code });

  const now = Date.now();
  let code = null;
  for (let attempt = 0; attempt < 5 && !code; attempt++) {
    const candidate = auth.newRoomCode();
    const result = await c.db.prepare('INSERT OR IGNORE INTO jams (code, host_id, created_at) VALUES (?1, ?2, ?3)').bind(candidate, c.me.id, now).run();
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
  return json({ code, host: compactUser(c.me), settings }, 201);
}

// Chi ospita, chi c'è e cosa suona. Basta avere il codice.
export async function getJam(c, rawCode) {
  const room = await findRoom(c, rawCode);
  const info = await roomInfo(c, room.code);
  let host = info.people.find((p) => p.user_id === info.host_id) ?? null;
  if (host) {
    host = { id: host.user_id, handle: host.handle, display_name: host.display_name, avatar: host.avatar, accent: host.accent };
  } else {
    const row = await c.db.prepare('SELECT id, handle, display_name, avatar, accent FROM users WHERE id = ?1').bind(info.host_id).first();
    host = row ? compactUser(row) : null;
  }
  return json({ code: room.code, host, settings: info.settings, people: info.people, track: info.track, playing: info.playing });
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
  const user = await c.db.prepare('SELECT id, handle, display_name, avatar, accent FROM users WHERE id = ?1 AND email_verified = 1').bind(used.user_id).first();
  if (!user) refused();

  // Il profilo viaggia in un'intestazione (codificato: i nomi hanno caratteri che un'intestazione non porta).
  const headers = new Headers({ upgrade: 'websocket', 'x-jam-user': encodeURIComponent(JSON.stringify(compactUser(user))) });
  const res = await roomStub(c.env, code).fetch('https://room/ws', { headers });
  if (res.status === 101) return res;
  const problem = await res.json().catch(() => ({}));
  fail(res.status, problem.error || 'not_found', problem.message || 'Room not found.');
}
