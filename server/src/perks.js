// I bonus dei membri: quello che si può scegliere solo con la membership di Buy Me a Coffee (badge member, di
// qualsiasi livello) o col badge founder. Una regola sola, qui, per tutte le scritture riservate e per i profili in
// uscita: chi non ha (più) il diritto prende 403 members_only quando prova a scegliere un bonus, e quello che aveva
// scelto prima resta nel database ma non si vede finché il diritto non torna.
//
// I bonus: il bordo della scheda (plate), gli stili riservati dell'anello della foto, l'immagine dietro la scheda
// (background, con il suo card) e le stanze col titolo nei consigliati (src/jams.js).

import { fail, invalid } from './http.js';

// I badge che danno i bonus; ne basta uno. member scaduto non arriva fin qui: loadBadges lo lascia fuori.
export const PERK_BADGES = ['member', 'founder'];

// Gli stili riservati, uguali per il bordo della scheda e per l'anello della foto. «neon» ha preso il posto di «dither»
// il 30 novembre 2026 (tavola design/tavola-neon): il nome di prima si accetta ancora in scrittura, dai client
// installati prima, e si salva come neon; quello già salvato con dither si legge come neon
// (migrations/2026-11-30-neon.sql lo riscrive nel database).
export const MEMBER_STYLES = ['gold', 'shadow', 'neon'];

/** Lo stile col nome di adesso: `dither` diventa `neon`, tutto il resto resta com'è. Va chiamato PRIMA dei controlli. */
export const currentStyle = (style) => (style === 'dither' ? 'neon' : style);

/** Vero se fra i badge dati (quelli di loadBadges) c'è member o founder. Senza badge (null) niente bonus. */
export const hasPerks = (badges) => Array.isArray(badges) && badges.some((badge) => PERK_BADGES.includes(badge.id));

/** 403 members_only se la persona non ha i bonus. `badges`: quelli di loadBadges. */
export function requirePerks(badges, what = 'This') {
  if (!hasPerks(badges)) fail(403, 'members_only', `${what} is for members: it needs an active membership or the founder badge.`);
}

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
