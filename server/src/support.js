// Chi sostiene il progetto: donazioni e abbonamenti. Arrivano dal webhook di Buy Me a Coffee (POST /v1/hooks/bmc)
// e diventano due badge: supporter (almeno una donazione, per sempre) e member (abbonamento attivo, col livello).
//
// Dalla documentazione del servizio (letta il 27 novembre 2026): ogni consegna è un JSON { event_id, type,
// live_mode, created, attempt, data } firmato nell'intestazione x-signature-sha256 con l'HMAC-SHA256 esadecimale
// del corpo così com'è arrivato, con il segreto del webhook. Vuole una risposta 2xx entro 15 secondi, altrimenti
// riprova fino a 4 volte. In `data`: supporter_email; per gli abbonamenti membership_level_id,
// membership_level_name, status (active, canceled, paused), cancel_at_period_end e current_period_end (secondi).
//
// Di tutto questo qui si tiene il minimo: chi (l'account, o lo SHA-256 dell'email se un account non c'è ancora),
// che cosa (supporter o member) e il livello. Niente nomi, messaggi o importi.

import * as auth from './auth.js';
import { fail, json, readBytes } from './http.js';
import { award, setMember, removeMember } from './badges.js';

const SIGNATURE_RE = /^[0-9a-f]{64}$/;
const MAX_HOOK_BODY = 64 * 1024;
const encoder = new TextEncoder();

const DONATIONS = new Set(['donation.created', 'recurring_donation.started']);
const MEMBERSHIPS = new Set(['membership.started', 'membership.updated', 'membership.cancelled', 'membership.paused']);

async function hmacHex(secret, bytes) {
  const key = await crypto.subtle.importKey('raw', encoder.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const mac = new Uint8Array(await crypto.subtle.sign('HMAC', key, bytes));
  return [...mac].map((b) => b.toString(16).padStart(2, '0')).join('');
}

// Confronto a tempo costante di due testi della stessa lunghezza.
function sameText(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

const truthy = (value) => value === true || value === 'true';

/**
 * Il livello (1, 2 o 3) di un abbonamento: la variabile BMC_TIERS è un JSON che fa corrispondere l'id o il nome
 * del livello del servizio a un numero, per esempio {"Gold supporter": 3, "12345": 2}. Un livello che non c'è
 * (o una variabile scritta male) vale 1.
 */
export function tierOf(env, data) {
  let map = {};
  try {
    map = JSON.parse(env.BMC_TIERS || '{}') ?? {};
  } catch {
    console.error('sostegni: BMC_TIERS non è un JSON valido');
  }
  const byName = new Map(Object.entries(map).map(([name, tier]) => [name.trim().toLowerCase(), tier]));
  const found = byName.get(String(data.membership_level_id ?? '').trim().toLowerCase()) ?? byName.get(String(data.membership_level_name ?? '').trim().toLowerCase());
  return found === 1 || found === 2 || found === 3 ? found : 1;
}

// L'account che ha quell'email, confermata. Null se non c'è (ancora).
const accountFor = (db, email) => db.prepare('SELECT id FROM users WHERE email = ?1 AND email_verified = 1').bind(email).first();

const pend = (db, hash, kind, tier, expires, now) =>
  db
    .prepare(
      `INSERT INTO pending_supports (email_hash, kind, tier, expires, created_at) VALUES (?1, ?2, ?3, ?4, ?5)
       ON CONFLICT (email_hash, kind) DO UPDATE SET tier = ?3, expires = ?4`,
    )
    .bind(hash, kind, tier, expires, now);

// POST /v1/hooks/bmc
export async function bmcWebhook(c) {
  // Senza segreto non si può sapere chi sta chiamando: la rotta è come se non ci fosse.
  if (!c.env.BMC_WEBHOOK_SECRET) fail(404, 'not_configured', 'This webhook is not configured.');
  const body = await readBytes(c.request, MAX_HOOK_BODY);
  const signature = (c.request.headers.get('x-signature-sha256') || '').trim().toLowerCase();
  if (!SIGNATURE_RE.test(signature) || !sameText(signature, await hmacHex(c.env.BMC_WEBHOOK_SECRET, body))) {
    fail(401, 'invalid_signature', 'Missing or wrong signature.');
  }
  let event = null;
  try {
    event = JSON.parse(new TextDecoder().decode(body));
  } catch {}
  if (!event || typeof event !== 'object' || typeof event.type !== 'string') fail(400, 'bad_json', 'The request body is not a webhook event.');
  const data = event.data && typeof event.data === 'object' ? event.data : {};
  // Da qui in poi si risponde sempre 200: un evento che non interessa non deve essere riprovato.
  const ignored = (reason) => json({ ok: true, ignored: reason });
  // Gli eventi di prova mandati dal pannello del servizio non danno niente a nessuno.
  if (event.live_mode === false) return ignored('test');
  const email = typeof data.supporter_email === 'string' ? data.supporter_email.trim().toLowerCase() : '';
  if (!email || email.length > 254 || !email.includes('@')) return ignored('no_email');
  const now = Date.now();
  const hash = await auth.sha256Hex(email);
  const user = await accountFor(c.db, email);

  if (DONATIONS.has(event.type)) {
    // Il rimborso ha un evento suo (donation.refunded), che qui non conta: supporter è per sempre. Solo una
    // donazione che arriva già segnata come rimborsata non dà niente.
    if (truthy(data.refunded) || data.status === 'refunded') return ignored('refunded');
    if (user) await award(c.db, user.id, 'supporter', now);
    else await pend(c.db, hash, 'supporter', null, null, now).run();
    return json({ ok: true });
  }

  if (MEMBERSHIPS.has(event.type)) {
    // Una consegna ripetuta, o arrivata dopo una più recente, non riporta indietro lo stato: vale l'istante
    // dell'evento (`created`, in secondi). A parità si riapplica, che dà lo stesso risultato.
    const at = Number.isFinite(event.created) ? Math.floor(event.created) : Math.floor(now / 1000);
    const fresh = await c.db
      .prepare(
        `INSERT INTO support_events (email_hash, kind, event_at) VALUES (?1, 'membership', ?2)
         ON CONFLICT (email_hash, kind) DO UPDATE SET event_at = excluded.event_at WHERE excluded.event_at >= support_events.event_at
         RETURNING event_at`,
      )
      .bind(hash, at)
      .first();
    if (!fresh) return ignored('stale');

    const ended = event.type === 'membership.cancelled' || data.status === 'canceled' || truthy(data.canceled);
    const paused = event.type === 'membership.paused' || data.status === 'paused' || truthy(data.paused);
    // Disdetto ma pagato fino alla fine del periodo: resta fino ad allora. In pausa, o finito del tutto: via subito.
    const until = Number.isFinite(data.current_period_end) ? data.current_period_end * 1000 : 0;
    const lasting = ended && !paused && truthy(data.cancel_at_period_end) && until > now ? until : null;
    const active = !ended && !paused;

    if (active || lasting) {
      const tier = tierOf(c.env, data);
      if (user) {
        await setMember(c.db, user.id, tier, lasting, now);
        // Chi si abbona ha sostenuto il progetto almeno una volta: supporter gli resta anche dopo.
        await award(c.db, user.id, 'supporter', now);
      } else {
        await c.db.batch([pend(c.db, hash, 'member', tier, lasting, now), pend(c.db, hash, 'supporter', null, null, now)]);
      }
    } else if (user) {
      await removeMember(c.db, user.id);
    } else {
      await c.db.prepare(`DELETE FROM pending_supports WHERE email_hash = ?1 AND kind = 'member'`).bind(hash).run();
    }
    return json({ ok: true });
  }

  return ignored('event');
}

/**
 * Un account ha appena confermato quell'email: se nel frattempo erano arrivati sostegni per lei, diventano badge.
 * Da chiamare dopo la verifica dell'email (col codice, col recupero della password, con Discord).
 */
export async function applyPendingSupports(db, userId, email, now) {
  if (!email) return;
  const hash = await auth.sha256Hex(email);
  const { results } = await db.prepare('DELETE FROM pending_supports WHERE email_hash = ?1 RETURNING kind, tier, expires').bind(hash).all();
  for (const row of results) {
    if (row.kind === 'supporter') await award(db, userId, 'supporter', now);
    else if (row.kind === 'member' && (row.expires == null || row.expires > now)) await setMember(db, userId, row.tier ?? 1, row.expires, now);
  }
}
