// Amministrazione: per ora solo i badge dati a mano (founder, founder_friend, contributor) e quelli di sostegno
// (supporter, member), per chi ha sostenuto il progetto fuori dal webhook.
// Gli amministratori sono gli account elencati nella variabile ADMIN_ACCOUNTS (id o email, separati da virgola).

import { fail, json, noContent, notFound, forbidden, readJson, invalid } from './http.js';
import { normalizeHandle, HANDLE_RE } from './handles.js';
import { award, setMember, badgeInfo, loadBadges } from './badges.js';

export function isAdmin(env, user) {
  const admins = String(env?.ADMIN_ACCOUNTS || '').split(',').map((entry) => entry.trim().toLowerCase()).filter(Boolean);
  return Boolean(user.id && admins.includes(user.id)) || Boolean(user.email && admins.includes(String(user.email).toLowerCase()));
}

async function target(c) {
  if (!isAdmin(c.env, c.me)) forbidden('Only administrators can do this.');
  const body = await readJson(c.request);
  const badge = badgeInfo(body.badge);
  // Solo i badge manuali e quelli di sostegno: gli altri nascono dai fatti, non da una decisione.
  if (!badge || (badge.kind !== 'manual' && badge.kind !== 'support')) {
    invalid('badge', 'Only these badges can be granted or revoked: founder, founder_friend, contributor, supporter, member.');
  }
  const handle = normalizeHandle(body.handle);
  if (!handle || !HANDLE_RE.test(handle)) notFound('No one has this handle.');
  const user = await c.db.prepare('SELECT id FROM users WHERE handle = ?1 AND email_verified = 1').bind(handle).first();
  if (!user) notFound('No one has this handle.');
  return { user, badge, body };
}

// POST /v1/admin/badges { handle, badge, tier? }: tier (1, 2 o 3) solo per member.
export async function grantBadge(c) {
  const { user, badge, body } = await target(c);
  const now = Date.now();
  let fresh = false;
  if (badge.id === 'member') {
    if (body.tier !== 1 && body.tier !== 2 && body.tier !== 3) invalid('tier', 'tier must be 1, 2 or 3.');
    await setMember(c.db, user.id, body.tier, null, now);
  } else {
    fresh = await award(c.db, user.id, badge.id, now);
  }
  return json({ badges: await loadBadges(c.db, user.id, now) }, fresh ? 201 : 200);
}

// DELETE /v1/admin/badges { handle, badge }
export async function revokeBadge(c) {
  const { user, badge } = await target(c);
  const [removed] = await c.db.batch([
    c.db.prepare(`DELETE FROM user_badges WHERE user_id = ?1 AND badge_id = ?2 AND season = ''`).bind(user.id, badge.id),
    c.db.prepare(`DELETE FROM notifications WHERE user_id = ?1 AND kind = 'badge' AND ref = ?2`).bind(user.id, badge.id),
  ]);
  if (removed.meta.changes === 0) fail(404, 'not_found', 'This person does not have this badge.');
  return noContent();
}
