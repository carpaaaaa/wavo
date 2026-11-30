// Avvia il Worker vero in Miniflare (incluso con wrangler) con un D1 in memoria e lo schema di schema.sql, un
// bucket R2 e il Durable Object delle stanze. Le email non escono: le richieste al servizio di posta si fermano
// qui e finiscono in `mails`. Non è un file di test.
import { readFile, readdir } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { Miniflare, convertV4MiniflareOptions } from 'miniflare';

const root = fileURLToPath(new URL('..', import.meta.url));
export const BASE = 'https://player.test';
export const PASSWORD = 'password-lunga';

// Esegue un file SQL della cartella server un'istruzione alla volta.
export async function runSqlFile(db, file) {
  const sql = (await readFile(`${root}${file}`, 'utf8')).replace(/--.*$/gm, '');
  for (const statement of sql.split(';').map((s) => s.trim()).filter(Boolean)) await db.prepare(statement).run();
}

// Intestazione che sposta l'ora di una richiesta (vale solo con la variabile TEST_CLOCK, accesa nei test).
export const at = (ms, extra = {}) => ({ ...extra, 'x-test-now': String(ms) });

// Intestazioni di una richiesta che arriva da una certa rete (CF-Connecting-IP, come lo scrive Cloudflare).
export const from = (ip, extra = {}) => ({ ...extra, 'cf-connecting-ip': ip });

export const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// Un'istantanea di brano come la manderebbe un client.
export const track = (n, extra = {}) => ({
  key: `isrc:TEST${String(n).padStart(8, '0')}`,
  title: `Brano ${n}`,
  artists: [{ name: 'Artista di prova' }],
  album: { title: 'Album di prova' },
  duration_ms: 180_000,
  ...extra,
});

let networks = 0;
// Una rete nuova a ogni chiamata: i limiti per rete non devono legare fra loro test diversi.
export const freshIp = () => {
  networks += 1;
  return `198.51.${100 + Math.floor(networks / 250)}.${1 + (networks % 250)}`;
};

// Restituisce { call, raw, account, befriend, codeFor, socket, until, cleanup, db, bucket, mails, dispose }.
// Opzioni: bindings (aggiunti a quelli di test; un valore undefined toglie quello di base), outbound(request) per
// rispondere alle richieste verso l'esterno, ratelimits (limitatori dei Worker come in wrangler.jsonc, per esempio
// { RL_USER: { limit: 3 } }; senza, non ce ne sono).
export async function startWorker({ bindings = {}, outbound = null, ratelimits = null } = {}) {
  const mails = [];
  const files = (await readdir(`${root}src`)).filter((f) => f.endsWith('.js'));
  files.sort((a, b) => (a === 'index.js' ? -1 : b === 'index.js' ? 1 : a.localeCompare(b)));
  // Di base: posta finta, nessun badge ai primi iscritti (così le notifiche dei test sono solo quelle che il test
  // fa nascere) e l'orologio dei test acceso (l'intestazione X-Test-Now sposta l'ora di una richiesta).
  const merged = { MAIL_FROM: 'Prova <noreply@example.com>', RESEND_API_KEY: 're_chiave_finta', EARLY_SUPPORTERS: '0', TEST_CLOCK: '1',
    // La cadenza di prima (30 secondi): le prove di ascolto e presenza contano su 90 secondi e 2 minuti. pulse.test la cambia.
    PRESENCE_SECONDS: '30',
    // La lista dei consigliati senza cache: le prove cambiano le stanze e la rileggono subito. perks.test la accende.
    JAMS_CACHE_SECONDS: '0', ...bindings };
  for (const key of Object.keys(merged)) if (merged[key] === undefined) delete merged[key];

  const mf = new Miniflare(convertV4MiniflareOptions({
    modulesRoot: `${root}src`,
    modules: files.map((f) => ({ type: 'ESModule', path: `${root}src/${f}` })),
    compatibilityDate: '2026-10-01',
    d1Databases: { DB: 'player-test' },
    r2Buckets: { MEDIA: 'media-test' },
    durableObjects: { JAM: { className: 'JamRoom', useSQLite: true } },
    ...(ratelimits && {
      ratelimits: Object.fromEntries(
        Object.entries(ratelimits).map(([name, { limit }], i) => [name, { namespace_id: String(9000 + i), simple: { limit, period: 60 } }]),
      ),
    }),
    bindings: merged,
    outboundService: async (request) => {
      const answer = outbound ? await outbound(request) : null;
      if (answer) return answer;
      if (new URL(request.url).hostname === 'api.resend.com') {
        mails.push({ ...(await request.json()), authorization: request.headers.get('authorization') });
        return new Response(JSON.stringify({ id: `email-${mails.length}` }), { headers: { 'content-type': 'application/json' } });
      }
      return new Response('vietato nei test', { status: 404 });
    },
  }));
  const db = await mf.getD1Database('DB');
  await runSqlFile(db, 'schema.sql');
  const bucket = await mf.getR2Bucket('MEDIA');

  // Richiesta JSON. `headers`: intestazioni in più (per esempio la rete, con from()).
  async function call(method, path, body, token, headers = {}) {
    const all = { 'content-type': 'application/json', ...headers };
    if (token) all.authorization = `Bearer ${token}`;
    const res = await mf.dispatchFetch(`${BASE}${path}`, { method, headers: all, body: body == null ? undefined : JSON.stringify(body) });
    const text = await res.text();
    const isJson = (res.headers.get('content-type') || '').includes('json');
    return { status: res.status, body: isJson && text ? JSON.parse(text) : null, text, headers: res.headers };
  }

  // Richiesta grezza (corpo binario, intestazioni proprie): per le immagini e i WebSocket.
  const raw = (path, init = {}) => mf.dispatchFetch(`${BASE}${path}`, { redirect: 'manual', ...init });

  // Il codice nell'ultima email mandata a quell'indirizzo (l'oggetto comincia col codice).
  function codeFor(email) {
    const mail = mails.filter((m) => m.to[0] === email).at(-1);
    return mail ? /^\d{6}/.exec(mail.subject)?.[0] : null;
  }

  let people = 0;
  // Un account pronto: registrato, verificato col codice arrivato per email, con la sua sessione.
  async function account(handle = null, extra = {}) {
    people += 1;
    const name = handle ?? `persona${people}`;
    const email = extra.email ?? `${name.replace(/[^a-z0-9]/g, '')}${people}@example.com`;
    const net = from(freshIp());
    const signup = await call('POST', '/v1/auth/signup', { password: PASSWORD, handle: name, ...extra, email }, null, net);
    if (signup.status !== 202) throw new Error(`signup ${signup.status}: ${signup.text}`);
    const verified = await call('POST', '/v1/auth/verify', { email, code: codeFor(email), device: 'Test' }, null, net);
    if (verified.status !== 200) throw new Error(`verify ${verified.status}: ${verified.text}`);
    return { token: verified.body.session_token, user: verified.body.user, id: verified.body.user.id, handle: name, email };
  }

  // Fa diventare amici due account: uno chiede, l'altro accetta.
  async function befriend(a, b) {
    const asked = await call('POST', '/v1/friends/requests', { handle: b.handle }, a.token);
    if (asked.status !== 201) throw new Error(`request ${asked.status}: ${asked.text}`);
    const accepted = await call('POST', `/v1/friends/requests/${asked.body.request.id}/accept`, null, b.token);
    if (accepted.status !== 200) throw new Error(`accept ${accepted.status}: ${accepted.text}`);
  }

  // Apre il WebSocket di una stanza col biglietto monouso. Restituisce { send, next, all, close }: `next(pred)`
  // aspetta il primo messaggio non ancora consumato che soddisfa `pred` (di base: qualunque).
  async function socket(code, token) {
    const ticket = await call('POST', `/v1/jams/${code}/ticket`, null, token);
    if (ticket.status !== 200) throw new Error(`ticket ${ticket.status}: ${ticket.text}`);
    const res = await raw(`/v1/jams/${code}/ws?ticket=${ticket.body.ticket}`, { headers: { Upgrade: 'websocket' } });
    if (res.status !== 101) throw new Error(`ws ${res.status}: ${await res.text()}`);
    const ws = res.webSocket;
    const inbox = [];
    let cursor = 0;
    let waiting = null;
    let closed = null;
    const wake = () => waiting?.();
    ws.addEventListener('message', (event) => {
      inbox.push(JSON.parse(event.data));
      wake();
    });
    ws.addEventListener('close', (event) => {
      closed = { code: event.code, reason: event.reason };
      wake();
    });
    ws.accept();

    async function next(pred = () => true, timeout = 4000) {
      const deadline = Date.now() + timeout;
      for (;;) {
        while (cursor < inbox.length) {
          const message = inbox[cursor++];
          if (pred(message)) return message;
        }
        const left = deadline - Date.now();
        if (left <= 0) throw new Error(`nessun messaggio atteso entro ${timeout} ms; ricevuti: ${JSON.stringify(inbox.map((m) => m.t))}`);
        await new Promise((resolve) => {
          const timer = setTimeout(resolve, left);
          waiting = () => {
            clearTimeout(timer);
            resolve();
          };
        });
        waiting = null;
      }
    }
    const state = (pred = () => true, timeout) => next((m) => m.t === 'state' && pred(m), timeout);
    return {
      send: (message) => ws.send(JSON.stringify(message)),
      next,
      state,
      all: inbox,
      closed: () => closed,
      close: () => ws.close(1000, 'ciao'),
    };
  }

  // Aspetta che `check` restituisca qualcosa di vero (per quello che il server finisce dopo aver risposto).
  async function until(check, timeout = 4000) {
    const deadline = Date.now() + timeout;
    for (;;) {
      const value = await check();
      if (value) return value;
      if (Date.now() > deadline) throw new Error('condizione mai vera entro il tempo');
      await sleep(25);
    }
  }

  // Fa partire adesso le pulizie di ogni ora: toglie dal database la finestra che le tiene ferme e fa una
  // richiesta di quelle che le controllano (niente cron: partono così anche dal vero).
  async function cleanup(token) {
    await db.prepare("DELETE FROM rate_limits WHERE key = 'maintenance:cleanup'").run();
    const res = await call('GET', '/v1/me', null, token);
    if (res.status !== 200) throw new Error(`pulizie: ${res.status} ${res.text}`);
  }

  return { call, raw, account, befriend, codeFor, socket, until, cleanup, db, bucket, mails, dispose: () => mf.dispose() };
}
