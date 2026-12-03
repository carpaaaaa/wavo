// Lavori periodici senza cron: si fanno alla prima richiesta che passa di qui quando è ora. Due cose: chiudere le
// stagioni finite (src/seasons.js) e le pulizie di ogni ora. In memoria resta solo un promemoria per non chiedere
// al database a ogni richiesta; la garanzia vera sta nel database (la riga della stagione, la finestra in
// rate_limits), quindi un Worker appena nato, o cento insieme, non rifanno il lavoro.

import { hit } from './limits.js';
import { HOUR_MS, DAY_MS } from './http.js';
import { seasonOf, dayOf } from './clock.js';
import { closePastSeasons } from './seasons.js';
import { PRESENCE_KEEP_MS } from './presence.js';
import { TOMBSTONE_KEEP_MS } from './library.js';
import { REACTION_CLEANUP, reactionCutoff } from './reactions.js';
import { LISTENER_CLEANUP, LISTENER_FRESH_MS } from './session.js';

// Quanto restano le notifiche e gli account mai verificati.
const NOTIFICATIONS_KEEP_MS = 90 * DAY_MS;
const UNVERIFIED_KEEP_MS = 7 * DAY_MS;
// Ogni quanto un Worker in memoria torna a chiedere al database se è ora delle pulizie.
const CLEANUP_CHECK_MS = 5 * 60 * 1000;

export const CLEANUP_KEY = 'maintenance:cleanup';

const memo = { closedBefore: '', nextCleanupCheck: 0 };

/** Da chiamare all'inizio delle rotte di profilo, ascolto, statistiche, classifica e stagioni. */
export async function maintain(c) {
  const now = c.now;
  const current = seasonOf(now);
  // Stagioni: finché il mese non cambia, questo Worker sa già che quelle passate sono chiuse.
  if (memo.closedBefore !== current) {
    await closePastSeasons(c.db, current);
    memo.closedBefore = current;
  }
  // Le pulizie guardano sempre l'ora vera, anche quando un test sposta quella della richiesta. Nei test il
  // promemoria in memoria non vale: si chiede ogni volta al database, così un test decide quando farle partire.
  const real = Date.now();
  if (real >= memo.nextCleanupCheck || c.env.TEST_CLOCK === '1') {
    memo.nextCleanupCheck = real + CLEANUP_CHECK_MS;
    // Una volta l'ora in tutto: la finestra la tiene il database, vince la prima richiesta che arriva.
    if (await hit(c.db, CLEANUP_KEY, 1, HOUR_MS, real)) await cleanUp(c.db, real);
  }
}

// Pulizie: tutto quello che è scaduto e che nessuna richiesta toglierebbe da sola. Ogni passo va per conto suo.
export async function cleanUp(db, now) {
  const steps = [
    ['DELETE FROM login_attempts WHERE updated_at < ?1 AND coalesce(locked_until, 0) < ?2', now - DAY_MS, now],
    ['DELETE FROM rate_limits WHERE reset_at <= ?1', now],
    ['DELETE FROM email_codes WHERE expires_at < ?1', now],
    ['DELETE FROM sessions WHERE expires_at <= ?1', now],
    ['DELETE FROM jam_tickets WHERE expires_at <= ?1', now],
    ['DELETE FROM handle_holds WHERE until <= ?1', now],
    ['DELETE FROM presence WHERE updated_at < ?1', now - PRESENCE_KEEP_MS],
    ['DELETE FROM library WHERE removed = 1 AND updated_at < ?1', now - TOMBSTONE_KEEP_MS],
    ['DELETE FROM notifications WHERE created_at < ?1', now - NOTIFICATIONS_KEEP_MS],
    // Le reazioni ai brani vivono 24 ore (src/reactions.js).
    [REACTION_CLEANUP, reactionCutoff(now)],
    // Chi non ascolta più la sessione di qualcuno (src/session.js).
    [LISTENER_CLEANUP, now - LISTENER_FRESH_MS],
    ['DELETE FROM auth_tickets WHERE expires_at <= ?1', now],
    // Le visite ai profili servono solo a non contare due volte lo stesso giorno: quelle dei giorni passati vanno via.
    ['DELETE FROM profile_views WHERE day < ?1', dayOf(now)],
    // Un abbonamento disdetto vale fino alla fine del periodo pagato: passata quella il badge member va via.
    [`DELETE FROM user_badges WHERE badge_id = 'member' AND expires_at IS NOT NULL AND expires_at <= ?1`, now],
    ['DELETE FROM pending_supports WHERE expires IS NOT NULL AND expires <= ?1', now],
    // Le anteprime dei link (src/links.js) si rifanno ogni giorno: quelle di una settimana fa non servono più.
    ['DELETE FROM link_previews WHERE fetched_at < ?1', now - 7 * DAY_MS],
    // Lo stato scaduto e la sessione privata finita non si mostrano già più: qui si toglie anche il testo.
    [`UPDATE users SET status = NULL WHERE status IS NOT NULL AND json_extract(status, '$.expires_at') <= ?1`, now],
    ['UPDATE users SET private_until = NULL WHERE private_until <= ?1', now],
    // Account mai verificati: dopo una settimana vanno via (non hanno altro che la riga e un codice scaduto).
    ['DELETE FROM email_codes WHERE user_id IN (SELECT id FROM users WHERE email_verified = 0 AND created_at < ?1)', now - UNVERIFIED_KEEP_MS],
    ['DELETE FROM users WHERE email_verified = 0 AND created_at < ?1', now - UNVERIFIED_KEEP_MS],
  ];
  await Promise.all(
    steps.map(([sql, ...values]) =>
      db
        .prepare(sql)
        .bind(...values)
        .run()
        .catch((err) => console.error('pulizie: passo fallito', sql.slice(0, 40), String(err?.message || err))),
    ),
  );
}
