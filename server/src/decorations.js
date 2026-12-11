// Le decorazioni della foto: figure piatte che il client disegna attorno alla foto del profilo. Il server conosce
// solo gli id e le regole per sbloccarle; il disegno e i nomi sono dei client. Le regole stanno qui, non solo nelle
// app: chi manda una decorazione che non ha sbloccato prende 403, e una decorazione che non si ha più (il badge
// member finisce con l'abbonamento) non esce più nel profilo.
//
// La scelta sta dentro avatar_ring, accanto a colore e stile: { color, style, decoration? }. Il colore è lo
// stesso dell'anello: la decorazione lo usa per disegnarsi. I valori di prima restano validi.
//
// needs: null = per tutti. Altrimenti un elenco di badge, ne basta uno. «member:2» vuol dire il badge member dal
// livello 2 in su (il livello sta in `tier`).

import { fail, invalid } from './http.js';

export const DECORATIONS = [
  { id: 'stitch', needs: null },
  { id: 'beads', needs: null },
  { id: 'dial', needs: null },
  { id: 'grooves', needs: null },
  { id: 'seal', needs: ['founder', 'founder_friend', 'contributor', 'early_supporter'] },
  { id: 'rays', needs: ['streak_7', 'streak_30', 'streak_100'] },
  { id: 'spectrum', needs: ['minutes_1k', 'minutes_10k', 'minutes_100k'] },
  { id: 'laurel', needs: ['season_champion', 'season_podium', 'season_top10'] },
  { id: 'crown', needs: ['season_champion'] },
  { id: 'gems', needs: ['supporter', 'member', 'founder_friend'] },
  { id: 'orbit', needs: ['member:2', 'founder_friend'] }, // founder_friend («GOAT»): tutto sbloccato, 11 dic 2026
];

const BY_ID = new Map(DECORATIONS.map((d) => [d.id, d]));
export const decorationInfo = (id) => BY_ID.get(id) ?? null;

/** Vero se fra i badge dati (quelli di loadBadges) ce n'è uno che apre la decorazione. */
export function isUnlocked(decoration, badges) {
  if (!decoration.needs) return true;
  return decoration.needs.some((need) => {
    const [id, tier] = need.split(':');
    return badges.some((badge) => badge.id === id && (tier === undefined || (badge.tier ?? 1) >= Number(tier)));
  });
}

/** L'id che arriva da un PATCH: una stringa dell'elenco, altrimenti 400. */
export function checkDecorationId(raw) {
  if (typeof raw !== 'string' || !BY_ID.has(raw)) invalid('avatar_ring', `avatar_ring.decoration must be one of: ${DECORATIONS.map((d) => d.id).join(', ')}.`);
  return raw;
}

/** 403 se la persona non ha sbloccato la decorazione. `badges`: quelli di loadBadges. */
export function requireUnlocked(id, badges) {
  const decoration = BY_ID.get(id);
  if (!decoration || !isUnlocked(decoration, badges)) {
    fail(403, 'decoration_locked', `You haven't unlocked this decoration yet: it needs ${decoration?.needs?.join(' or ') ?? 'a newer app'}.`);
  }
}

/**
 * L'anello come esce nel profilo: senza la decorazione che la persona non ha (più) o che il server non conosce.
 * Senza i badge (`badges` nullo, una risposta che non li ha letti) non si tocca niente.
 */
export function visibleRing(ring, badges) {
  if (!ring || ring.decoration == null || !badges) return ring;
  const decoration = BY_ID.get(ring.decoration);
  if (decoration && isUnlocked(decoration, badges)) return ring;
  const { decoration: _removed, ...rest } = ring;
  return rest;
}
