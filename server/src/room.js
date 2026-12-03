// JamRoom: una stanza dove un gruppo ascolta la stessa cosa nello stesso momento, con una coda in comune.
// Un Durable Object per codice, con WebSocket che ibernano: fra un messaggio e l'altro l'oggetto può uscire dalla
// memoria, quindi lo stato sta nel suo archivio (chiavi `room` e `queue`) e chi è presente si legge dai socket
// aperti e da quello che ognuno porta attaccato. Il server decide il tempo; i client lo seguono.

import { DurableObject } from 'cloudflare:workers';
import { newItemId } from './auth.js';
import { checkSnapshot } from './tracks.js';
import { durationOf, positionAt, endsAt, settle } from './timeline.js';
import { award, HOST_ROOMS, HOST_ROOM_PEOPLE } from './badges.js';
import { roomMusic } from './room-music.js';

const MAX_PEOPLE = 32;
// Lo stato parte intero a ogni cambiamento: 200 brani da 2 kB al massimo tengono il messaggio sotto il mezzo MB.
const MAX_QUEUE = 200;
const MAX_ADD = 50;
// La riproduzione automatica: pochi brani per volta, solo quando davanti a quello in corso ne resta meno di 2, e una
// coda che dopo un'aggiunta automatica resta sotto i 150 (chi aggiunge a mano trova sempre posto per 50).
const MAX_AUTOPLAY = 10;
const AUTOPLAY_LOW = 2;
const AUTOPLAY_ROOM = MAX_QUEUE - MAX_ADD;
// Le canzoni tolte dalla testa della coda per far posto: si ricordano, per non riproporle.
const MAX_RECENT = 200;
const MAX_MESSAGE_CHARS = 128 * 1024;
const MAX_KICKED = 200;
// Una stanza vuota si chiude dopo 5 minuti (la variabile JAM_EMPTY_MS li accorcia nei test).
const EMPTY_MS = 5 * 60 * 1000;
const REACTION_GAP_MS = 250;
// Quanto si ricorda se un ospite è amico di chi ospita (only_friends_add).
const FRIEND_CHECK_MS = 60_000;
const OPEN = 1;
// Codici di chiusura dei socket: la stanza è finita, sei stato tolto dall'ospite, il tuo account non c'è più.
const CLOSED = { ended: 4000, kicked: 4003, removed: 4004 };

const reply = (data, status = 200) => new Response(JSON.stringify(data), { status, headers: { 'content-type': 'application/json' } });
const problem = (status, error, message) => reply({ error, message }, status);

// Un rifiuto a un messaggio del socket: al client torna { t: "error", code }.
class Refusal extends Error {
  constructor(code) {
    super(code);
    this.code = code;
  }
}
const refuse = (code) => {
  throw new Refusal(code);
};

function checkPosition(value) {
  if (!Number.isFinite(value) || value < 0) refuse('invalid_position');
  return Math.round(value);
}

// Le code di un titolo che non cambiano la canzone («Song (Live)», «Song - Remastered», «Song [Deluxe]»).
const TITLE_TAILS = [' (', ' [', ' - ', ' \u2013 ', ' \u2014 '];
const fold = (text) => String(text || '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '');

/**
 * Le chiavi con cui si riconosce una canzone: la chiave del brano e, se il titolo ha lettere o cifre, titolo senza
 * code più primo artista, piegati. Come `SongIdentity` nel client, in piccolo: un'altra edizione è la stessa canzone.
 */
export function songKeys(track) {
  const keys = [`k:${track?.key}`];
  let title = String(track?.title || '');
  for (const tail of TITLE_TAILS) {
    const at = title.indexOf(tail);
    if (at > 0) title = title.slice(0, at);
  }
  const artist = String(track?.artists?.[0]?.name || '').split(/\s+(?:&|feat\.?|ft\.?|featuring|with)\s+|,\s*/i)[0];
  if (fold(title)) keys.push(`s:${fold(title)}|${fold(artist)}`);
  return keys;
}

export class JamRoom extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.room = undefined; // undefined: non ancora letta dall'archivio; null: questa stanza non esiste
    this.queue = [];
    this.emptyMs = Number(env.JAM_EMPTY_MS) > 0 ? Number(env.JAM_EMPTY_MS) : EMPTY_MS;
    // Chi è amico di chi ospita, per only_friends_add: «ospite:persona» → { ok, at }. Solo in memoria.
    this.friendsOfHost = new Map();
  }

  // Un ospite aggiunge brani se guests_can_add; con only_friends_add solo se è amico di chi ospita adesso (la stanza
  // può cambiare ospite: per questo la chiave lo contiene). L'amicizia si chiede al database e si ricorda un minuto.
  async guestMayAdd(userId, now) {
    const { settings, host_id } = this.room;
    if (!settings.guests_can_add) return false;
    if (!settings.only_friends_add) return true;
    const key = `${host_id}:${userId}`;
    const known = this.friendsOfHost.get(key);
    if (known && now - known.at < FRIEND_CHECK_MS) return known.ok;
    const row = await this.env.DB.prepare('SELECT 1 AS x FROM friends WHERE user_id = ?1 AND friend_id = ?2').bind(host_id, userId).first();
    if (this.friendsOfHost.size >= 500) this.friendsOfHost.clear();
    this.friendsOfHost.set(key, { ok: Boolean(row), at: now });
    return Boolean(row);
  }

  async load() {
    if (this.room === undefined) {
      const stored = await this.ctx.storage.get(['room', 'queue']);
      this.room = stored.get('room') ?? null;
      this.queue = stored.get('queue') ?? [];
    }
    return this.room;
  }

  // Le chiama solo il Worker (src/jams.js), mai un client direttamente.
  async fetch(request) {
    const { pathname } = new URL(request.url);
    if (pathname === '/init' && request.method === 'POST') return this.init(await request.json());
    if (!(await this.load())) return problem(404, 'not_found', 'Room not found.');
    if (pathname === '/info') return this.info();
    if (pathname === '/ws') return this.join(request);
    if (pathname === '/purge' && request.method === 'POST') return this.purge((await request.json()).user_id);
    return problem(404, 'not_found', 'Not found.');
  }

  async init({ code, host_id, settings, created_at }) {
    if (await this.load()) return problem(409, 'exists', 'This room already exists.');
    this.room = { code, host_id, settings, current: null, rev: 0, created_at, empty_since: created_at, kicked: [] };
    this.queue = [];
    await this.ctx.storage.put({ room: this.room, queue: this.queue });
    // Nessuno è ancora entrato: se resta vuota si chiude da sola.
    await this.ctx.storage.setAlarm(created_at + this.emptyMs);
    return reply({ ok: true }, 201);
  }

  // ---------- Chi c'è ----------

  // Le persone presenti, da chi è qui da più tempo. Una persona con più dispositivi conta una volta sola, dal
  // primo che ha aperto. I socket che si stanno chiudendo non contano più. avatar_ring: l'anello della foto com'era
  // entrando, già con le regole del profilo (src/jams.js, openSocket).
  people() {
    const byUser = new Map();
    for (const ws of this.ctx.getWebSockets()) {
      if (ws.readyState !== OPEN) continue;
      const a = ws.deserializeAttachment();
      if (!a || a.x) continue;
      const seen = byUser.get(a.u.id);
      if (!seen || a.j < seen.joined_at) {
        byUser.set(a.u.id, { user_id: a.u.id, handle: a.u.handle, display_name: a.u.display_name, avatar: a.u.avatar, accent: a.u.accent,
          avatar_ring: a.u.avatar_ring ?? null, joined_at: a.j });
      }
    }
    return [...byUser.values()].sort((a, b) => a.joined_at - b.joined_at || (a.user_id < b.user_id ? -1 : 1));
  }

  broadcast(message) {
    const text = JSON.stringify(message);
    for (const ws of this.ctx.getWebSockets()) {
      if (ws.readyState !== OPEN) continue;
      try {
        ws.send(text);
      } catch {}
    }
  }

  currentItem() {
    return this.queue.find((item) => item.id === this.room.current?.item_id) ?? null;
  }

  // Chiude tutti i socket di una persona, dicendole perché.
  eject(userId, code, closeCode) {
    for (const ws of this.ctx.getWebSockets(userId)) {
      const a = ws.deserializeAttachment();
      try {
        ws.send(JSON.stringify({ t: 'error', code }));
        // Segnato come già uscito: quando arriva la sua chiusura non c'è altro da fare.
        ws.serializeAttachment({ ...a, x: 1 });
        ws.close(closeCode, code);
      } catch {}
    }
  }

  // Qualcuno è uscito: se non ha altri dispositivi dentro esce dal registro; se la stanza resta vuota il tempo
  // si ferma dov'era e parte il conto dei 5 minuti.
  afterLeave(userId, now) {
    const people = this.people();
    if (!people.some((p) => p.user_id === userId)) {
      this.ctx.waitUntil(this.env.DB.prepare('DELETE FROM jam_members WHERE code = ?1 AND user_id = ?2').bind(this.room.code, userId).run().catch(() => {}));
    }
    if (!people.length && this.room.empty_since == null) {
      const current = this.room.current;
      if (current?.playing) {
        this.room.current = { ...current, position_ms: positionAt(current, durationOf(this.currentItem()), now), at: now, playing: false };
      }
      this.room.empty_since = now;
    }
  }

  // ---------- Stato ----------

  // Dopo ogni cambiamento: nuova revisione, ospite ancora presente (se no passa a chi è qui da più tempo),
  // archivio, sveglia, e lo stato intero a tutti.
  async commit(now, queueChanged = false) {
    const room = this.room;
    room.rev += 1;
    const people = this.people();
    if (people.length && !people.some((p) => p.user_id === room.host_id)) {
      room.host_id = people[0].user_id;
      this.ctx.waitUntil(this.env.DB.prepare('UPDATE jams SET host_id = ?2 WHERE code = ?1').bind(room.code, room.host_id).run().catch(() => {}));
    }
    // La prima volta che nella stanza ci sono 3 persone, conta per chi la ospita in quel momento (una volta per stanza).
    if (!room.counted && people.length >= HOST_ROOM_PEOPLE) {
      room.counted = true;
      this.ctx.waitUntil(this.countHostedRoom(room.host_id, now));
    }
    await this.ctx.storage.put(queueChanged ? { room, queue: this.queue } : { room });
    await this.schedule(now, people);
    this.broadcast({
      t: 'state',
      rev: room.rev,
      server_time: now,
      host_id: room.host_id,
      settings: { only_friends_add: false, ...room.settings },
      people,
      queue: this.queue,
      current: room.current,
    });
  }

  // Dieci stanze ospitate con almeno 3 persone: badge.
  async countHostedRoom(hostId, now) {
    try {
      const row = await this.env.DB
        .prepare('INSERT INTO user_stats (user_id, rooms_hosted) VALUES (?1, 1) ON CONFLICT (user_id) DO UPDATE SET rooms_hosted = rooms_hosted + 1 RETURNING rooms_hosted')
        .bind(hostId)
        .first();
      if ((row?.rooms_hosted ?? 0) >= HOST_ROOMS) await award(this.env.DB, hostId, 'host', now);
    } catch (err) {
      console.error('stanza: conteggio non riuscito', String(err?.message || err));
    }
  }

  // Una sveglia sola: la fine del brano in corso finché c'è qualcuno, la chiusura quando la stanza è vuota.
  async schedule(now, people) {
    const at = people.length ? endsAt(this.room.current, durationOf(this.currentItem())) : (this.room.empty_since ?? now) + this.emptyMs;
    if (at == null) await this.ctx.storage.deleteAlarm();
    else await this.ctx.storage.setAlarm(Math.max(at, now));
  }

  async alarm() {
    const room = await this.load();
    if (!room) return;
    const now = Date.now();
    const people = this.people();
    if (!people.length && now - (room.empty_since ?? room.created_at) >= this.emptyMs) return this.destroy();
    if (settle(room, this.queue, now)) await this.commit(now);
    else await this.schedule(now, people);
  }

  // La stanza finisce: prima sparisce dal registro (da qui nessuno la trova più), poi lo si dice a chi c'è.
  async destroy() {
    const code = this.room.code;
    this.room = null;
    this.queue = [];
    await this.ctx.storage.deleteAlarm();
    await this.ctx.storage.deleteAll();
    try {
      await this.env.DB.batch([
        this.env.DB.prepare('DELETE FROM jams WHERE code = ?1').bind(code),
        this.env.DB.prepare('DELETE FROM jam_members WHERE code = ?1').bind(code),
        this.env.DB.prepare('DELETE FROM jam_tickets WHERE code = ?1').bind(code),
        this.env.DB.prepare(`DELETE FROM notifications WHERE ref = ?1 AND kind = 'jam_invite'`).bind(code),
      ]);
    } catch (err) {
      console.error('stanza: registro non aggiornato', code, String(err?.message || err));
    }
    this.broadcast({ t: 'ended' });
    for (const ws of this.ctx.getWebSockets()) {
      try {
        ws.serializeAttachment({ ...ws.deserializeAttachment(), x: 1 });
        ws.close(CLOSED.ended, 'ended');
      } catch {}
    }
  }

  // ---------- Richieste dal Worker ----------

  async info() {
    const now = Date.now();
    if (settle(this.room, this.queue, now)) await this.commit(now);
    return reply({
      host_id: this.room.host_id,
      settings: { only_friends_add: false, ...this.room.settings },
      people: this.people(),
      track: this.currentItem()?.track ?? null,
      playing: Boolean(this.room.current?.playing),
      // per i consigliati: gli artisti di quello che suona e di quello che viene dopo (src/room-music.js)
      music: roomMusic(this.queue, this.room.current?.item_id),
    });
  }

  // Il Worker ha già consumato il biglietto: qui arriva chi è, nell'intestazione x-jam-user.
  async join(request) {
    if ((request.headers.get('upgrade') || '').toLowerCase() !== 'websocket') return problem(426, 'upgrade_required', 'This address only speaks WebSocket.');
    let user = null;
    try {
      user = JSON.parse(decodeURIComponent(request.headers.get('x-jam-user') || ''));
    } catch {}
    if (!user?.id) return problem(400, 'invalid_user', 'Missing user.');
    const room = this.room;
    if (room.kicked.includes(user.id)) return problem(403, 'kicked', 'You were removed from this room.');
    const people = this.people();
    if (people.length >= MAX_PEOPLE && !people.some((p) => p.user_id === user.id)) {
      return problem(409, 'room_full', `This room is full: at most ${MAX_PEOPLE} people.`);
    }

    const now = Date.now();
    const pair = new WebSocketPair();
    this.ctx.acceptWebSocket(pair[1], [user.id]);
    pair[1].serializeAttachment({ u: user, j: now });
    settle(room, this.queue, now);
    room.empty_since = null;
    this.ctx.waitUntil(this.env.DB.prepare('INSERT OR IGNORE INTO jam_members (code, user_id) VALUES (?1, ?2)').bind(room.code, user.id).run().catch(() => {}));
    await this.commit(now);
    return new Response(null, { status: 101, webSocket: pair[0] });
  }

  // Un account eliminato: fuori dalla stanza, via il suo nome dai brani che aveva messo in coda. Se era l'ospite
  // la stanza passa a chi c'è; se non c'è nessuno si chiude.
  async purge(userId) {
    const room = this.room;
    const now = Date.now();
    this.eject(userId, 'account_deleted', CLOSED.removed);
    room.kicked = room.kicked.filter((id) => id !== userId);
    for (const item of this.queue) if (item.added_by === userId) item.added_by = null;
    if (room.host_id === userId) {
      const people = this.people();
      if (!people.length) {
        await this.destroy();
        return reply({ ok: true });
      }
      room.host_id = people[0].user_id;
      // Si aspetta: subito dopo il Worker cancella le stanze rimaste a nome dell'account eliminato.
      await this.env.DB.prepare('UPDATE jams SET host_id = ?2 WHERE code = ?1').bind(room.code, room.host_id).run();
    }
    settle(room, this.queue, now);
    this.afterLeave(userId, now);
    await this.commit(now, true);
    return reply({ ok: true });
  }

  // ---------- Socket ----------

  async webSocketMessage(ws, raw) {
    const room = await this.load();
    const a = ws.deserializeAttachment();
    if (!room || !a || a.x) return;
    const now = Date.now();
    let msg = null;
    try {
      msg = typeof raw === 'string' && raw.length <= MAX_MESSAGE_CHARS ? JSON.parse(raw) : null;
    } catch {}
    if (!msg || typeof msg !== 'object' || typeof msg.t !== 'string') return this.error(ws, 'bad_message');

    // Il ping non tocca la stanza: risponde con l'ora del server, da cui il client stima lo scarto del suo orologio.
    if (msg.t === 'ping') {
      const c = typeof msg.c === 'number' || (typeof msg.c === 'string' && msg.c.length <= 64) ? msg.c : null;
      return ws.send(JSON.stringify({ t: 'pong', c, s: now }));
    }

    // Prima di ogni messaggio il tempo si mette in pari: un brano finito nel frattempo ha già lasciato il posto.
    let changed = settle(room, this.queue, now);
    let queueChanged = false;
    try {
      const result = await this.apply(ws, a, msg, now);
      if (result === 'ended') return;
      changed = changed || result !== 'nothing';
      queueChanged = result === 'queue';
      if (changed) settle(room, this.queue, now);
    } catch (err) {
      const code = err instanceof Refusal ? err.code : err?.code?.startsWith?.('invalid_') || err?.code === 'snapshot_too_large' ? err.code : null;
      if (!code) throw err;
      this.error(ws, code);
    }
    if (changed) await this.commit(now, queueChanged);
  }

  error(ws, code) {
    try {
      ws.send(JSON.stringify({ t: 'error', code }));
    } catch {}
  }

  // Applica un messaggio. Restituisce 'state' (è cambiato lo stato), 'queue' (anche la coda), 'nothing' o 'ended'.
  // L'ospite può sempre tutto; gli altri aggiungono se guests_can_add (e, con only_friends_add, se sono suoi amici) e
  // comandano se guests_can_control.
  async apply(ws, a, msg, now) {
    const room = this.room;
    const queue = this.queue;
    const me = a.u.id;
    const isHost = me === room.host_id;
    const control = isHost || room.settings.guests_can_control;
    const needControl = () => control || refuse('forbidden');
    const needHost = () => isHost || refuse('forbidden');
    const indexOf = (id) => queue.findIndex((item) => item.id === id);
    const currentIndex = () => (room.current ? indexOf(room.current.item_id) : -1);

    switch (msg.t) {
      case 'queue.add': {
        // prima di tutto il resto: è l'unico punto che può aspettare il database
        if (!isHost && !(await this.guestMayAdd(me, now))) refuse('forbidden');
        if (!Array.isArray(msg.tracks) || msg.tracks.length === 0 || msg.tracks.length > MAX_ADD) refuse('invalid_tracks');
        if (queue.length + msg.tracks.length > MAX_QUEUE) refuse('queue_full');
        const items = msg.tracks.map((track) => {
          checkSnapshot(track, 'track');
          return { id: newItemId(), track, added_by: me, added_at: now };
        });
        // next: subito dopo il brano in corso (in cima se non ce n'è uno); altrimenti in fondo, ma prima dei consigliati
        // che devono ancora suonare: la riproduzione automatica riempie, una canzone scelta da qualcuno passa avanti.
        let at = queue.length;
        if (msg.next === true) at = currentIndex() + 1;
        else while (at > currentIndex() + 1 && queue[at - 1].autoplay) at -= 1;
        queue.splice(at, 0, ...items);
        return 'queue';
      }
      case 'queue.autoplay': {
        // I consigliati quando la coda sta finendo, perché la musica non si fermi. Li sceglie il Mac di chi ospita
        // (uno solo per stanza: se l'ospite esce passa a chi resta) e li manda con `after`, l'ultimo elemento della
        // coda che vedeva. Se nel frattempo la coda è cambiata in fondo (un suo altro dispositivo ha già aggiunto, o
        // qualcuno ha messo un brano) non entra niente: due aggiunte automatiche non si sommano mai.
        // I rifiuti hanno codici loro (autoplay_*): il client li tace, non sono cose fatte da una persona.
        if (!isHost) refuse('autoplay_not_host');
        if (!Array.isArray(msg.tracks) || msg.tracks.length === 0 || msg.tracks.length > MAX_AUTOPLAY) refuse('autoplay_invalid');
        const i = currentIndex();
        // Si continua solo da qualcosa che la stanza ha suonato: senza un brano in corso non si parte da soli.
        if (i < 0) refuse('autoplay_not_needed');
        if (typeof msg.after !== 'string' || msg.after !== queue[queue.length - 1].id) refuse('autoplay_stale');
        if (queue.length - i - 1 >= AUTOPLAY_LOW) refuse('autoplay_not_needed');
        for (const track of msg.tracks) {
          try {
            checkSnapshot(track, 'track');
          } catch {
            refuse('autoplay_invalid');
          }
        }
        // Mai una canzone già in coda o tolta da poco, mai due volte la stessa; e niente brani senza durata, che non
        // passerebbero mai da soli al successivo e fermerebbero la stanza.
        const seen = new Set(room.recent ?? []);
        for (const item of queue) for (const key of songKeys(item.track)) seen.add(key);
        const fresh = [];
        for (const track of msg.tracks) {
          const keys = songKeys(track);
          if (!durationOf({ track }) || keys.some((key) => seen.has(key))) continue;
          for (const key of keys) seen.add(key);
          fresh.push(track);
        }
        if (!fresh.length) refuse('autoplay_duplicates');
        // La stanza ferma in fondo all'ultimo brano (finito da solo) riparte col primo consigliato.
        const duration = durationOf(queue[i]);
        const ended = i === queue.length - 1 && !room.current.playing && duration != null && room.current.position_ms >= duration;
        // Posto: via i brani già suonati più vecchi (mai quello in corso né i prossimi), ricordando le loro canzoni.
        // Davanti al brano in corso ce n'è al massimo uno, quindi quelli suonati bastano sempre a far posto.
        const excess = queue.length + fresh.length - AUTOPLAY_ROOM;
        if (excess > 0) {
          const dropped = queue.splice(0, Math.min(excess, i));
          room.recent = [...(room.recent ?? []), ...dropped.flatMap((item) => songKeys(item.track))].slice(-MAX_RECENT);
        }
        const items = fresh.map((track) => ({ id: newItemId(), track, added_by: null, added_at: now, autoplay: true }));
        queue.push(...items);
        if (ended) room.current = { item_id: items[0].id, position_ms: 0, at: now, playing: true };
        return 'queue';
      }
      case 'queue.remove': {
        const i = indexOf(msg.id);
        if (i < 0) refuse('not_found');
        const playingIt = queue[i].id === room.current?.item_id;
        // Chi non comanda può togliere solo un brano che ha proposto lui, e non quello che sta suonando.
        if (!control && !(queue[i].added_by === me && !playingIt)) refuse('forbidden');
        if (playingIt) {
          const next = queue[i + 1];
          room.current = next ? { item_id: next.id, position_ms: 0, at: now, playing: room.current.playing } : null;
        }
        queue.splice(i, 1);
        return 'queue';
      }
      case 'queue.move': {
        needControl();
        const i = indexOf(msg.id);
        if (i < 0 || (msg.after != null && (msg.after === msg.id || indexOf(msg.after) < 0))) refuse('not_found');
        const [item] = queue.splice(i, 1);
        queue.splice(msg.after == null ? 0 : indexOf(msg.after) + 1, 0, item);
        return 'queue';
      }
      case 'play': {
        needControl();
        let i = currentIndex();
        if (i < 0) {
          if (!queue.length) refuse('empty_queue');
          i = 0;
          room.current = { item_id: queue[0].id, position_ms: 0, at: now, playing: false };
        }
        const duration = durationOf(queue[i]);
        let position = msg.position_ms == null ? positionAt(room.current, duration, now) : checkPosition(msg.position_ms);
        if (duration != null) {
          // Play su un brano arrivato in fondo lo fa ripartire da capo.
          if (msg.position_ms == null && position >= duration) position = 0;
          position = Math.min(position, duration);
        }
        room.current = { item_id: queue[i].id, position_ms: position, at: now, playing: true };
        return 'state';
      }
      case 'pause': {
        needControl();
        if (!room.current) refuse('nothing_playing');
        room.current = { ...room.current, position_ms: positionAt(room.current, durationOf(this.currentItem()), now), at: now, playing: false };
        return 'state';
      }
      case 'seek': {
        needControl();
        if (!room.current) refuse('nothing_playing');
        const duration = durationOf(this.currentItem());
        const position = checkPosition(msg.position_ms);
        room.current = { ...room.current, position_ms: duration == null ? position : Math.min(position, duration), at: now };
        return 'state';
      }
      case 'skip': {
        needControl();
        const i = currentIndex();
        let target = null;
        if (msg.to === 'next') target = queue[i + 1] ?? refuse('end_of_queue');
        else if (msg.to === 'prev') target = queue[Math.max(i - 1, 0)] ?? refuse('empty_queue');
        else target = queue[indexOf(msg.to)] ?? refuse('not_found');
        room.current = { item_id: target.id, position_ms: 0, at: now, playing: true };
        return 'state';
      }
      case 'settings': {
        needHost();
        for (const name of ['guests_can_add', 'guests_can_control', 'only_friends_add']) {
          if (msg[name] == null) continue;
          if (typeof msg[name] !== 'boolean') refuse('invalid_settings');
          room.settings = { ...room.settings, [name]: msg[name] };
        }
        return 'state';
      }
      case 'kick': {
        needHost();
        if (typeof msg.user_id !== 'string' || msg.user_id === me) refuse('not_found');
        if (!this.people().some((p) => p.user_id === msg.user_id)) refuse('not_found');
        // Chi è stato tolto non rientra in questa stanza, nemmeno con un biglietto nuovo.
        room.kicked = [...room.kicked.filter((id) => id !== msg.user_id), msg.user_id].slice(-MAX_KICKED);
        this.eject(msg.user_id, 'kicked', CLOSED.kicked);
        this.afterLeave(msg.user_id, now);
        return 'state';
      }
      case 'host': {
        needHost();
        if (typeof msg.user_id !== 'string' || !this.people().some((p) => p.user_id === msg.user_id)) refuse('not_found');
        room.host_id = msg.user_id;
        this.ctx.waitUntil(this.env.DB.prepare('UPDATE jams SET host_id = ?2 WHERE code = ?1').bind(room.code, room.host_id).run().catch(() => {}));
        return 'state';
      }
      case 'react': {
        if (typeof msg.emoji !== 'string' || !msg.emoji || msg.emoji.length > 32 || /[\u0000-\u001f\u007f]/.test(msg.emoji)) refuse('invalid_emoji');
        // Una reazione ogni quarto di secondo per socket: le altre si perdono senza errore.
        if (now - (a.r ?? 0) < REACTION_GAP_MS) return 'nothing';
        ws.serializeAttachment({ ...a, r: now });
        this.broadcast({ t: 'reaction', user_id: me, emoji: msg.emoji });
        return 'nothing';
      }
      case 'end': {
        needHost();
        await this.destroy();
        return 'ended';
      }
      default:
        return refuse('unknown_type');
    }
  }

  async webSocketClose(ws, code, reason) {
    await this.gone(ws);
    try {
      // 1005 e 1006 non si possono mandare: vogliono dire «nessun codice» e «caduta».
      ws.close(code === 1005 || code === 1006 ? 1000 : code, reason);
    } catch {}
  }

  async webSocketError(ws) {
    await this.gone(ws);
  }

  // Un socket non c'è più. Se era già stato chiuso da qui (tolto dall'ospite, stanza finita) è tutto fatto.
  async gone(ws) {
    const a = ws.deserializeAttachment();
    const room = await this.load();
    if (!room || !a || a.x) return;
    try {
      ws.serializeAttachment({ ...a, x: 1 });
    } catch {}
    const now = Date.now();
    settle(room, this.queue, now);
    this.afterLeave(a.u.id, now);
    await this.commit(now);
  }
}
