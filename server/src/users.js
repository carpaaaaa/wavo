// Come un utente esce in JSON: la vista privata (solo per lui), quella pubblica (il profilo visto da un altro)
// e quella compatta (dentro agli elenchi: amici, proprietario di una playlist, persone in una stanza).

import { tasteJson, tasteFor } from './taste.js';
import { visibleRing } from './decorations.js';
import { noteOf } from './note.js';
import { hasPerks, visiblePlate, visibleRingStyle } from './perks.js';

// Dove stanno le immagini per chi le scarica: di base GET /v1/media/<chiave> su questo server; con MEDIA_PUBLIC_URL
// (lo spazio R2 aperto su un suo indirizzo) le scarica direttamente da lì, senza passare dal Worker e senza contare
// come richiesta. Lo fissa index.js a ogni richiesta: è uguale per tutte, viene dalla configurazione.
let mediaBase = '/v1/media/';
export function useMediaBase(url) {
  mediaBase = typeof url === 'string' && /^https:\/\//.test(url) ? `${url.replace(/\/+$/, '')}/` : '/v1/media/';
}

/** Un'immagine salvata (colonna JSON { key, type, animated }) com'è nelle risposte, o null. */
export function mediaJson(raw) {
  if (!raw) return null;
  const m = typeof raw === 'string' ? JSON.parse(raw) : raw;
  return { url: `${mediaBase}${m.key}`, type: m.type, animated: Boolean(m.animated) };
}

/** La chiave R2 di un'immagine salvata, o null. */
export function mediaKey(raw) {
  if (!raw) return null;
  return (typeof raw === 'string' ? JSON.parse(raw) : raw).key ?? null;
}

const parse = (text, fallback) => {
  try {
    return text ? JSON.parse(text) : fallback;
  } catch {
    return fallback;
  }
};

// Lo stato scaduto non si mostra più, anche se la riga non è ancora stata ripulita.
export function statusOf(u, now) {
  const status = parse(u.status, null);
  if (!status || (status.expires_at != null && status.expires_at <= now)) return null;
  return { emoji: status.emoji ?? null, text: status.text ?? '', expires_at: status.expires_at ?? null };
}

export function compactUser(u) {
  return { id: u.id, handle: u.handle, display_name: u.display_name, avatar: mediaJson(u.avatar), accent: u.accent ?? null };
}

// Le stesse colonne lette da una join, col prefisso u_ (per esempio "JOIN users u" in un elenco di amici).
export const U_COLUMNS = 'u.id AS u_id, u.handle AS u_handle, u.display_name AS u_display_name, u.avatar AS u_avatar, u.accent AS u_accent';

export function compactFrom(row) {
  if (!row.u_id) return null;
  return { id: row.u_id, handle: row.u_handle, display_name: row.u_display_name, avatar: mediaJson(row.u_avatar), accent: row.u_accent ?? null };
}

/** Le canzoni del profilo dalla colonna anthem, che può tenere un brano solo o un elenco. */
function songsOf(u) {
  const valore = parse(u.anthem, null);
  if (Array.isArray(valore)) return valore;
  return valore ? [valore] : [];
}

/**
 * L'anello della foto come lo vede chi guarda, dalla colonna avatar_ring: la decorazione solo se i badge la aprono
 * (src/decorations.js), uno stile dei membri solo a chi ha i bonus, se no solid col suo colore (src/perks.js). Lo stesso
 * nel profilo e fra le persone di una stanza (src/jams.js). `badges`: quelli di loadBadges.
 */
export function visibleAvatarRing(raw, badges) {
  return visibleRingStyle(visibleRing(parse(raw, null), badges), hasPerks(badges));
}

// La parte del profilo uguale nelle due viste. `extras`: { badges, featured } da src/badges.js.
// I bonus dei membri (src/perks.js) escono solo se la persona ha ancora il diritto: il bordo della scheda, gli stili
// riservati dell'anello, l'immagine dietro la scheda e il suo card. Quello che c'era resta salvato e torna col diritto.
function profileOf(u, now, extras) {
  const perks = hasPerks(extras?.badges);
  return {
    id: u.id,
    handle: u.handle,
    display_name: u.display_name,
    bio: u.bio ?? '',
    pronouns: u.pronouns ?? '',
    location: u.location ?? '',
    accent: u.accent ?? null,
    banner_color: u.banner_color ?? null,
    avatar: mediaJson(u.avatar),
    banner: mediaJson(u.banner),
    background: perks ? mediaJson(u.background) : null,
    theme: parse(u.theme, null),
    card: perks ? parse(u.card, null) : null,
    plate: visiblePlate(parse(u.plate, null), perks),
    name_effect: u.name_effect || 'none',
    avatar_ring: visibleAvatarRing(u.avatar_ring, extras?.badges),
    status: statusOf(u, now),
    showcase: parse(u.showcase, []),
    // Le canzoni del profilo stanno nella colonna anthem: un brano solo (come prima) o un elenco fino a 3.
    // anthem resta il primo, per chi conosce solo quello.
    anthem: songsOf(u)[0] ?? null,
    anthems: songsOf(u),
    links: parse(u.links, []),
    badges: extras?.badges ?? [],
    featured_badges: extras?.featured ?? [],
    created_at: u.created_at,
  };
}

const discordOf = (u) => (u.discord_id ? { username: u.discord_username ?? '' } : null);

// La sessione privata finita vale come nessuna.
export const privateUntil = (u, now) => (u.private_until != null && u.private_until > now ? u.private_until : null);

/** Vero se in questo momento l'utente condivide quello che ascolta con gli amici. */
export const sharesListening = (u, now) => u.share_listening === 'friends' && privateUntil(u, now) === null;

export function privateUser(u, now, extras = null) {
  return {
    ...profileOf(u, now, extras),
    note: noteOf(u, now),
    views: u.views ?? 0,
    discord: discordOf(u),
    email: u.email ?? null,
    email_verified: Boolean(u.email && u.email_verified),
    has_password: Boolean(u.password_hash),
    google: Boolean(u.google_sub),
    taste: tasteJson(u.taste),
    needs_handle_review: Boolean(u.needs_handle_review),
    language: u.language ?? 'en',
    privacy: {
      share_listening: u.share_listening ?? 'friends',
      private_until: privateUntil(u, now),
      friend_requests: u.friend_requests ?? 'everyone',
      discoverable: Boolean(u.discoverable ?? 1),
      show_playlists: Boolean(u.show_playlists ?? 1),
      leaderboard: Boolean(u.leaderboard ?? 1),
      show_views: Boolean(u.show_views ?? 1),
      show_discord: Boolean(u.show_discord ?? 0),
      share_taste: Boolean(u.share_taste ?? 0),
      follow_policy: u.follow_policy ?? 'everyone',
      show_follow_counts: Boolean(u.show_follow_counts ?? 1),
      song_reactions: u.song_reactions ?? 'friends',
      listen_along: u.listen_along ?? 'friends',
      taste_audience: u.taste_audience ?? 'friends',
    },
  };
}

// relation: self, friend, request_sent, request_received o none. request_id solo quando c'è una richiesta aperta.
// Le visite e il nome Discord si vedono solo se chi ha il profilo lo vuole.
export function publicUser(u, now, relation, requestId = null, extras = null) {
  return {
    ...profileOf(u, now, extras),
    // La nota veloce la vedono solo gli amici (src/note.js).
    note: relation === 'friend' || relation === 'self' ? noteOf(u, now) : null,
    views: u.show_views ? (u.views ?? 0) : null,
    discord: u.show_discord ? discordOf(u) : null,
    taste: tasteFor(u, relation),
    relation,
    request_id: requestId,
  };
}

// Condizione SQL: fra `a` e `b` (due espressioni che valgono un id utente) c'è un blocco, in un verso o nell'altro.
export const blockedSql = (a, b) =>
  `EXISTS (SELECT 1 FROM blocks bl WHERE (bl.user_id = ${a} AND bl.blocked_id = ${b}) OR (bl.user_id = ${b} AND bl.blocked_id = ${a}))`;

export async function blockedBetween(db, a, b) {
  const row = await db
    .prepare('SELECT 1 AS x FROM blocks WHERE (user_id = ?1 AND blocked_id = ?2) OR (user_id = ?2 AND blocked_id = ?1) LIMIT 1')
    .bind(a, b)
    .first();
  return Boolean(row);
}

export async function areFriends(db, a, b) {
  return Boolean(await db.prepare('SELECT 1 AS x FROM friends WHERE user_id = ?1 AND friend_id = ?2').bind(a, b).first());
}
