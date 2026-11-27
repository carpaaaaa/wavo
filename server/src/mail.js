// Da dove partono le email. Se il Worker ha il binding `EMAIL` di Cloudflare Email Service si manda da lì;
// Resend (secret RESEND_API_KEY) è la riserva, anche quando Cloudflare risponde che il dominio non è pronto o che
// il tetto del giorno è finito. Senza nessuno dei due non parte niente. Il mittente è la variabile MAIL_FROM:
// il dominio non è ancora deciso, quindi qui non c'è un indirizzo di base e senza MAIL_FROM non si manda.

const RESEND_EMAILS = 'https://api.resend.com/emails';

// Errori di Cloudflare dopo i quali conviene provare con Resend: il dominio non ancora pronto, i tetti, un guasto suo.
const FALLBACK = new Set([
  'E_SENDER_NOT_VERIFIED', 'E_SENDER_DOMAIN_NOT_AVAILABLE', 'E_RATE_LIMIT_EXCEEDED', 'E_DAILY_LIMIT_EXCEEDED',
  'E_ACCOUNT_SUSPENDED', 'E_INTERNAL_SERVER_ERROR',
]);
// Come li vede chi chiama `sendMail`, che ragiona con gli stati HTTP di Resend (429 e 5xx: si riprova più tardi).
const STATUS = { E_RATE_LIMIT_EXCEEDED: 429, E_DAILY_LIMIT_EXCEEDED: 429, E_INTERNAL_SERVER_ERROR: 503, E_ACCOUNT_SUSPENDED: 503 };

/** C'è un modo di mandare email: un mittente, e il binding di Cloudflare o la chiave di Resend. */
export const mailReady = (env) => Boolean(env?.MAIL_FROM && (env.EMAIL || env.RESEND_API_KEY));

/** «Nome <indirizzo>» → { name, email } per il binding di Cloudflare. */
export function parseAddress(value) {
  const m = /^\s*(.*?)\s*<\s*([^<>\s]+)\s*>\s*$/.exec(String(value ?? ''));
  return m ? (m[1] ? { name: m[1].replace(/^"|"$/g, ''), email: m[2] } : { email: m[2] }) : { email: String(value ?? '').trim() };
}

// Una risposta come quella di fetch, perché chi chiama legge `ok`, `status` e `text()` come con Resend.
const answer = (ok, status, body = '') => ({ ok, status, text: async () => body });

async function viaResend(env, to, message, idempotencyKey) {
  const headers = { authorization: `Bearer ${env.RESEND_API_KEY}`, 'content-type': 'application/json' };
  // Con la chiave, Resend non rimanda la stessa email se la richiesta si ripete (24 ore).
  if (idempotencyKey) headers['idempotency-key'] = idempotencyKey;
  const body = { from: env.MAIL_FROM, to: [to], ...message };
  if (env.MAIL_REPLY_TO) body.reply_to = env.MAIL_REPLY_TO;
  try {
    return await fetch(RESEND_EMAILS, { method: 'POST', headers, body: JSON.stringify(body) });
  } catch (err) {
    console.error('email: Resend non raggiungibile', String(err?.message || err));
    return null;
  }
}

/**
 * L'unico punto da cui partono le email. `message`: { subject, html, text } (le chiavi di Resend).
 * Restituisce una risposta con `ok`, `status` e `text()`, o null se nessun servizio è raggiungibile.
 */
export async function sendMail(env, to, message, idempotencyKey = null) {
  if (!env.MAIL_FROM) return null;
  if (env.EMAIL) {
    try {
      const { subject, html, text } = message;
      const mail = { to, subject, html, text, from: parseAddress(env.MAIL_FROM) };
      if (env.MAIL_REPLY_TO) mail.replyTo = env.MAIL_REPLY_TO;
      const result = await env.EMAIL.send(mail);
      return answer(true, 200, JSON.stringify({ id: result?.messageId ?? null }));
    } catch (err) {
      const code = err?.code || 'E_UNKNOWN';
      console.error('email: Cloudflare ha rifiutato', code, String(err?.message || err));
      if (env.RESEND_API_KEY && FALLBACK.has(code)) return viaResend(env, to, message, idempotencyKey);
      return answer(false, STATUS[code] ?? 400, `${code}: ${err?.message ?? ''}`);
    }
  }
  if (env.RESEND_API_KEY) return viaResend(env, to, message, idempotencyKey);
  return null;
}
