// Limiti contro gli abusi: la rete del client, i contatori a finestra fissa su D1 (tabella rate_limits)
// e il limitatore dei Worker (binding Rate Limiting in wrangler.jsonc). Niente stato in memoria.

const IPV4_RE = /^\d{1,3}(\.\d{1,3}){3}$/;
const IPV6_RE = /^[0-9a-f:]{2,39}$/;

// La rete da cui arriva la richiesta, da CF-Connecting-IP (lo scrive Cloudflare, il client non può falsarlo).
// IPv4 intero; di un IPv6 solo il /64, perché chi ha un IPv6 ne ha 2^64 a disposizione. Senza intestazione
// (prove in locale) vale "-": un solo secchio per tutti.
export function clientIp(request) {
  const raw = (request.headers.get('cf-connecting-ip') || '').trim().toLowerCase();
  if (IPV4_RE.test(raw)) return raw;
  const mapped = /^::ffff:(\d{1,3}(?:\.\d{1,3}){3})$/.exec(raw);
  if (mapped) return mapped[1];
  if (!IPV6_RE.test(raw) || !raw.includes(':')) return '-';
  const [head, tail] = raw.split('::');
  const left = head ? head.split(':') : [];
  const right = tail ? tail.split(':') : [];
  const groups = tail === undefined ? left : [...left, ...Array(Math.max(0, 8 - left.length - right.length)).fill('0'), ...right];
  if (groups.length !== 8) return '-';
  return `${groups.slice(0, 4).map((g) => g.replace(/^0+(?=.)/, '')).join(':')}::/64`;
}

// Conta un uso della chiave nella finestra in corso. Restituisce { count, reset_at }, oppure null se il
// limite è già raggiunto: in quel caso non scrive nulla, così chi insiste non costa scritture.
export async function hit(db, key, limit, windowMs, now) {
  return db
    .prepare(
      `INSERT INTO rate_limits (key, count, reset_at) VALUES (?1, 1, ?2 + ?3)
       ON CONFLICT (key) DO UPDATE SET
         count = CASE WHEN rate_limits.reset_at <= ?2 THEN 1 ELSE rate_limits.count + 1 END,
         reset_at = CASE WHEN rate_limits.reset_at <= ?2 THEN ?2 + ?3 ELSE rate_limits.reset_at END
       WHERE rate_limits.reset_at <= ?2 OR rate_limits.count < ?4
       RETURNING count, reset_at`,
    )
    .bind(key, now, windowMs, limit)
    .first();
}

// Quanti usi restano alla chiave nella finestra in corso, senza contarne uno.
export async function remaining(db, key, limit, now) {
  const row = await db.prepare('SELECT count FROM rate_limits WHERE key = ?1 AND reset_at > ?2').bind(key, now).first();
  return Math.max(0, limit - (row?.count ?? 0));
}

// Millisecondi che mancano alla fine della finestra della chiave (0 se non c'è o è finita).
export async function waitFor(db, key, now) {
  const row = await db.prepare('SELECT reset_at FROM rate_limits WHERE key = ?1').bind(key).first();
  return row?.reset_at > now ? row.reset_at - now : 0;
}

// Limitatore dei Worker: true se la richiesta può passare. Senza binding (test, locale) o se il
// limitatore non risponde lascia passare: non deve mai essere lui a fermare il servizio.
export async function allowed(binding, key) {
  if (!binding || typeof binding.limit !== 'function') return true;
  try {
    const { success } = await binding.limit({ key });
    return success !== false;
  } catch (err) {
    console.error('limitatore non raggiungibile', String(err?.message || err));
    return true;
  }
}
