// I bonus di chi sostiene Wavo, in due regole, qui, per tutte le scritture riservate e per i profili in uscita.
//
// 1. I bonus dei membri, la personalizzazione del profilo: solo con la membership di Buy Me a Coffee (badge member, di
//    qualsiasi livello) o coi badge founder e founder_friend (nelle app «GOAT», dato a mano dal founder: tutto
//    sbloccato gratis, scelta di carpa dell'11 dicembre 2026). Il bordo della scheda (plate), gli stili riservati dell'anello della foto e
//    l'immagine dietro la scheda (background, con il suo card). Chi non ha (più) il diritto prende 403 members_only
//    quando prova a sceglierne uno, e quello che aveva scelto prima resta nel database ma non si vede finché il diritto
//    non torna.
// 2. Le stanze pubbliche (src/jams.js): titolo, riga e posto fra le pubbliche, che chiunque trova e in cui chiunque
//    entra. Basta aver sostenuto il progetto in qualsiasi modo: supporter (una donazione qualsiasi, per sempre), member,
//    founder, founder_friend o contributor. Senza, 403 supporters_only. Scelta di carpa del 30 novembre 2026.

import { fail, invalid } from './http.js';

// I badge che danno i bonus dei membri; ne basta uno. member scaduto non arriva fin qui: loadBadges lo lascia fuori.
export const PERK_BADGES = ['member', 'founder', 'founder_friend'];

// I badge che aprono le stanze pubbliche; ne basta uno. Chi ha i bonus dei membri le ha sempre.
export const ROOM_BADGES = ['supporter', 'member', 'founder', 'founder_friend', 'contributor'];

// Gli stili riservati, uguali per il bordo della scheda e per l'anello della foto. «neon» ha preso il posto di «dither»
// il 30 novembre 2026 (tavola design/tavola-neon): il nome di prima si accetta ancora in scrittura, dai client
// installati prima, e si salva come neon; quello già salvato con dither si legge come neon
// (migrations/2026-11-30-neon.sql lo riscrive nel database).
export const MEMBER_STYLES = ['gold', 'shadow', 'neon'];

/** Lo stile col nome di adesso: `dither` diventa `neon`, tutto il resto resta com'è. Va chiamato PRIMA dei controlli. */
export const currentStyle = (style) => (style === 'dither' ? 'neon' : style);

/** Vero se fra i badge dati (quelli di loadBadges) c'è member, founder o founder_friend. Senza badge (null) niente bonus. */
export const hasPerks = (badges) => Array.isArray(badges) && badges.some((badge) => PERK_BADGES.includes(badge.id));

/** 403 members_only se la persona non ha i bonus. `badges`: quelli di loadBadges. */
export function requirePerks(badges, what = 'This') {
  if (!hasPerks(badges)) fail(403, 'members_only', `${what} is for members: it needs an active membership or the founder or GOAT badge.`);
}

/** Vero se fra i badge dati c'è supporter, member, founder, founder_friend o contributor: le stanze pubbliche. Senza badge niente. */
export const hasRoomPerks = (badges) => Array.isArray(badges) && badges.some((badge) => ROOM_BADGES.includes(badge.id));

/** 403 supporters_only se la persona non ha mai sostenuto il progetto. `badges`: quelli di loadBadges. */
export function requireRoomPerks(badges, what = 'This') {
  if (!hasRoomPerks(badges)) {
    fail(403, 'supporters_only', `${what} comes with any support: a one-off coffee, a membership or the contributor badge.`);
  }
}

/** I bonus come li dice GET /v1/me: `member` per il profilo, `rooms` per le stanze pubbliche. */
export const perksJson = (badges) => ({ member: hasPerks(badges), rooms: hasRoomPerks(badges) });

/** Il bordo della scheda da un PATCH: { style } con uno stile riservato, o null per toglierlo. */
export function checkPlate(raw) {
  if (raw == null) return null;
  if (typeof raw !== 'object' || Array.isArray(raw)) invalid('plate', 'plate must be an object like { "style": "gold" } or null.');
  if (Object.keys(raw).some((key) => key !== 'style')) invalid('plate', 'plate only has: style.');
  const style = currentStyle(raw.style);
  if (!MEMBER_STYLES.includes(style)) invalid('plate', `plate.style must be one of: ${MEMBER_STYLES.join(', ')}.`);
  return { style };
}

/** Il bordo come esce nel profilo: solo se la persona ha ancora i bonus (e lo stile è uno di quelli conosciuti). */
export function visiblePlate(plate, perks) {
  const style = currentStyle(plate?.style);
  if (!perks || !plate || !MEMBER_STYLES.includes(style)) return null;
  return { style };
}

/** L'anello come esce nel profilo: uno stile riservato, senza più i bonus, diventa solid. Il colore resta. */
export function visibleRingStyle(ring, perks) {
  if (!ring) return ring;
  const style = currentStyle(ring.style);
  if (!MEMBER_STYLES.includes(style)) return ring;
  return { ...ring, style: perks ? style : 'solid' };
}
