// Accesso con Google. Le chiamate verso Google non escono: le ferma Miniflare e risponde un Google finto, che conosce
// i codici e le persone decise da ogni test e restituisce un id_token come quello vero.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { createHash, createHmac, randomBytes } from 'node:crypto';
import { startWorker, from, freshIp, PASSWORD } from './worker.mjs';
import NAME from '../src/brand.js';

const CLIENT = 'client-google-di-prova.apps.googleusercontent.com';
const SECRET = 'segreto-google-di-prova';
const ORIGIN = 'https://player.test';
const SCHEME = NAME.toLowerCase();

const b64url = (buffer) => Buffer.from(buffer).toString('base64url');
const jwt = (claims) => `${b64url(JSON.stringify({ alg: 'RS256', kid: 'k' }))}.${b64url(JSON.stringify(claims))}.${b64url('firma')}`;

// Il Google finto: codice → persona (o uno stato d'errore). Tiene le richieste ricevute per poterle guardare.
const codes = new Map();
const seen = [];
async function fakeGoogle(request) {
  const url = new URL(request.url);
  if (url.hostname !== 'oauth2.googleapis.com') return null;
  if (url.pathname === '/token' && request.method === 'POST') {
    const form = new URLSearchParams(await request.text());
    seen.push({ form: Object.fromEntries(form), type: request.headers.get('content-type') });
    const entry = codes.get(form.get('code'));
    if (!entry) return Response.json({ error: 'invalid_grant' }, { status: 400 });
    if (entry.status) return new Response('guasto', { status: entry.status });
    return Response.json({ access_token: 'a', expires_in: 3599, token_type: 'Bearer', scope: 'openid email profile', id_token: jwt(entry.claims) });
  }
  return new Response('non previsto', { status: 404 });
}

let w;
let counter = 0;
before(async () => {
  w = await startWorker({
    bindings: { GOOGLE_CLIENT_ID: CLIENT, GOOGLE_CLIENT_SECRET: SECRET, PUBLIC_URL: ORIGIN, EARLY_SUPPORTERS: '3' },
    outbound: fakeGoogle,
  });
});
after(async () => { await w?.dispose(); });

// Una persona Google e il codice che la rappresenta nel giro.
function googlePerson(fields = {}, extra = {}) {
  counter += 1;
  const claims = {
    iss: 'https://accounts.google.com', aud: CLIENT, sub: String(100000000000000000000n + BigInt(counter)),
    email: `google${counter}@gmail.com`, email_verified: true, name: `Persona ${counter}`, given_name: 'Persona',
    exp: Math.floor(Date.now() / 1000) + 3600, iat: Math.floor(Date.now() / 1000), ...fields,
  };
  const code = `codice-google-${counter}`;
  codes.set(code, { claims, ...extra });
  return { claims, code };
}
function pkce() {
  const verifier = b64url(randomBytes(32));
  return { verifier, challenge: b64url(createHash('sha256').update(verifier).digest()) };
}
async function begin(challenge, device = 'Mac di prova') {
  const res = await w.raw(`/v1/auth/google/start?challenge=${challenge}&device=${encodeURIComponent(device)}`);
  assert.equal(res.status, 302, await res.text());
  return new URL(res.headers.get('location'));
}
const back = (code, state, lang = 'en') => w.raw(`/v1/auth/google/callback?code=${encodeURIComponent(code)}&state=${encodeURIComponent(state)}`, { headers: { 'accept-language': lang } });
const ticketIn = (html) => new RegExp(`${SCHEME}://accesso\\?ticket=(atk_[a-z2-7]{32})`).exec(html)?.[1] ?? null;
const exchange = (ticket, verifier) => w.call('POST', '/v1/auth/exchange', { ticket, verifier }, null, from(freshIp()));
async function signIn(code) {
  const { verifier, challenge } = pkce();
  const authorize = await begin(challenge);
  const page = await back(code, authorize.searchParams.get('state'));
  const html = await page.text();
  assert.equal(page.status, 200, html);
  return exchange(ticketIn(html), verifier);
}
function signedState(payload) {
  const body = b64url(JSON.stringify(payload));
  return `${body}.${b64url(createHmac('sha256', `oauth-state:${SECRET}`).update(body).digest())}`;
}

test('senza le variabili di Google le rotte rispondono 404 not_configured', async () => {
  const bare = await startWorker({ bindings: { PUBLIC_URL: ORIGIN } });
  try {
    for (const path of ['/v1/auth/google/start?challenge=x', '/v1/auth/google/callback?code=x&state=y']) {
      const res = await bare.raw(path);
      assert.equal(res.status, 404);
      assert.equal((await res.json()).error, 'not_configured');
    }
  } finally {
    await bare.dispose();
  }
});

test('partenza: 302 verso Google con solo openid, email e profile, la scelta dell’account e uno state firmato', async () => {
  const { challenge } = pkce();
  const url = await begin(challenge);
  assert.equal(url.origin + url.pathname, 'https://accounts.google.com/o/oauth2/v2/auth');
  assert.equal(url.searchParams.get('response_type'), 'code');
  assert.equal(url.searchParams.get('client_id'), CLIENT);
  assert.equal(url.searchParams.get('scope'), 'openid email profile');
  assert.equal(url.searchParams.get('prompt'), 'select_account');
  assert.equal(url.searchParams.get('redirect_uri'), `${ORIGIN}/v1/auth/google/callback`);
  assert.match(url.searchParams.get('state'), /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/);
  const bad = await w.raw('/v1/auth/google/start?challenge=corta');
  assert.equal(bad.status, 400);
});

test('account nuovo: handle provvisorio casuale (mai da nome o email), nome da Google, email verificata, senza password', async () => {
  const { claims, code } = googlePerson({ email: 'Luna.Park88@gmail.com', name: 'Luna Park' });
  seen.length = 0;
  const res = await signIn(code);
  assert.equal(res.status, 200, res.text);
  // Lo scambio come lo vuole Google: modulo con client_id, client_secret, codice e lo stesso redirect_uri.
  assert.match(seen[0].type, /^application\/x-www-form-urlencoded/);
  assert.deepEqual(seen[0].form, { grant_type: 'authorization_code', code, redirect_uri: `${ORIGIN}/v1/auth/google/callback`, client_id: CLIENT, client_secret: SECRET });
  const u = res.body.user;
  assert.match(u.handle, /^user_[a-z2-7]{12}$/, 'lo sceglie la persona subito dopo, nell’app');
  assert.equal(u.display_name, 'Luna Park');
  assert.equal(u.email, 'luna.park88@gmail.com');
  assert.equal(u.has_password, false);
  assert.equal(res.body.needs_handle_review, true);
  assert.equal(u.privacy.share_taste, true, '«Share my taste» accesa di base per gli account nuovi');
  assert.equal((await w.db.prepare('SELECT google_sub FROM users WHERE id = ?1').bind(u.id).first()).google_sub, claims.sub);
  // Chi torna con lo stesso account Google ritrova lo stesso account.
  assert.equal((await signIn(code)).body.user.id, u.id);
});

test('stessa email verificata da Google: si collega all’account che c’è già, la password vale ancora', async () => {
  const anna = await w.account('anna.google', { display_name: 'Anna Con Password' });
  const { claims, code } = googlePerson({ email: anna.email.toUpperCase() });
  const res = await signIn(code);
  assert.equal(res.status, 200, res.text);
  assert.equal(res.body.user.id, anna.id);
  assert.equal(res.body.user.display_name, 'Anna Con Password');
  assert.equal(res.body.needs_handle_review, false);
  assert.equal((await w.db.prepare('SELECT google_sub FROM users WHERE id = ?1').bind(anna.id).first()).google_sub, claims.sub);
  assert.equal((await w.call('POST', '/v1/auth/login', { login: anna.email, password: PASSWORD }, null, from(freshIp()))).status, 200);
});

test('stessa email ma NON verificata da Google: non si entra nell’account di nessuno', async () => {
  const victim = await w.account('vittima.google');
  const res = await signIn(googlePerson({ email: victim.email, email_verified: false, given_name: 'Finta' }).code);
  assert.equal(res.status, 200);
  assert.notEqual(res.body.user.id, victim.id);
  assert.equal(res.body.user.email, null);
  assert.equal((await w.db.prepare('SELECT google_sub FROM users WHERE id = ?1').bind(victim.id).first()).google_sub, null);
});

test('un’email già collegata a un altro account Google non si sovrascrive', async () => {
  const { claims } = googlePerson();
  const first = await signIn([...codes.entries()].find(([, v]) => v.claims === claims)[0]);
  assert.equal(first.status, 200);
  const page = await (async () => {
    const { challenge } = pkce();
    const authorize = await begin(challenge);
    return back(googlePerson({ email: claims.email }).code, authorize.searchParams.get('state'));
  })();
  assert.equal(page.status, 409);
  assert.match(await page.text(), /data-result="google_conflict"/);
});

test('id_token non nostro, scaduto o di un altro emittente; Google che rifiuta o non risponde: nessun biglietto', async () => {
  const cases = [
    [googlePerson({ aud: 'un-altro-client' }).code, 400, 'google_denied'],
    [googlePerson({ exp: Math.floor(Date.now() / 1000) - 10 }).code, 400, 'google_denied'],
    [googlePerson({ iss: 'https://example.com' }).code, 400, 'google_denied'],
    ['codice-sconosciuto', 400, 'google_denied'],
    [googlePerson({}, { status: 503 }).code, 502, 'google_unavailable'],
  ];
  for (const [code, status, result] of cases) {
    const { challenge } = pkce();
    const authorize = await begin(challenge);
    const page = await back(code, authorize.searchParams.get('state'));
    const html = await page.text();
    assert.equal(page.status, status, result);
    assert.match(html, new RegExp(`data-result="${result}"`));
    assert.equal(ticketIn(html), null);
  }
});

test('state manomesso, scaduto o partito da Discord: il ritorno si ferma lì', async () => {
  const { code } = googlePerson();
  const { challenge } = pkce();
  const states = [
    'manomesso.firma',
    signedState({ c: challenge, g: 1, e: Date.now() - 1000 }),
    signedState({ c: challenge, e: Date.now() + 60000 }),
  ];
  for (const state of states) {
    const page = await back(code, state);
    assert.equal(page.status, 400);
    assert.match(await page.text(), /data-result="invalid_state"/);
  }
});

test('il biglietto vale una volta sola e solo col segreto giusto', async () => {
  const { code } = googlePerson();
  const { verifier, challenge } = pkce();
  const authorize = await begin(challenge);
  const ticket = ticketIn(await (await back(code, authorize.searchParams.get('state'))).text());
  assert.equal((await exchange(ticket, pkce().verifier)).status, 401, 'segreto sbagliato');
  assert.equal((await exchange(ticket, verifier)).status, 401, 'già speso dal tentativo sbagliato');
});

test('le pagine pubbliche chieste da Google: presentazione, privacy e termini, senza niente da fuori', async () => {
  for (const path of ['/', '/privacy', '/terms']) {
    const res = await w.raw(path);
    const html = await res.text();
    assert.equal(res.status, 200, path);
    assert.match(res.headers.get('content-type'), /^text\/html/);
    assert.match(html, new RegExp(NAME));
    assert.doesNotMatch(html, /<script|<img|<link/);
    assert.doesNotMatch(html, /[\u2013\u2014]/);
  }
  assert.equal((await w.raw('/altro')).status, 404);
});

test('con return_port il browser torna all’app su 127.0.0.1: col biglietto, o col motivo se non è andata', async () => {
  const { verifier, challenge } = pkce();
  const res = await w.raw(`/v1/auth/google/start?challenge=${challenge}&return_port=53111`);
  assert.equal(res.status, 302);
  const state = new URL(res.headers.get('location')).searchParams.get('state');
  const back = await w.raw(`/v1/auth/google/callback?code=${encodeURIComponent(googlePerson().code)}&state=${encodeURIComponent(state)}`);
  assert.equal(back.status, 302);
  const location = new URL(back.headers.get('location'));
  assert.equal(location.origin, 'http://127.0.0.1:53111', 'solo 127.0.0.1, mai un altro indirizzo');
  assert.equal(location.pathname, '/callback');
  const ticket = location.searchParams.get('ticket');
  assert.match(ticket, /^atk_[a-z2-7]{32}$/);
  assert.equal((await exchange(ticket, verifier)).status, 200);

  const denied = await w.raw(`/v1/auth/google/callback?code=&state=${encodeURIComponent(state)}`);
  assert.equal(new URL(denied.headers.get('location')).searchParams.get('error'), 'google_denied');

  for (const bad of ['80', '70000', 'abc', '1023']) {
    assert.equal((await w.raw(`/v1/auth/google/start?challenge=${challenge}&return_port=${bad}`)).status, 400, bad);
  }
});

test('collegare Google a un account già aperto, scollegarlo, e mai togliere l’ultimo modo per entrare', async () => {
  const anna = await w.account('anna.collega');
  const { claims, code } = googlePerson({ email: 'altra.casella@gmail.com' });
  const { verifier, challenge } = pkce();
  const started = await w.call('POST', '/v1/me/google/link/start', { challenge, return_port: 53120 }, anna.token);
  assert.equal(started.status, 200, started.text);
  const state = new URL(started.body.url).searchParams.get('state');
  const back = await w.raw(`/v1/auth/google/callback?code=${encodeURIComponent(code)}&state=${encodeURIComponent(state)}`);
  const location = new URL(back.headers.get('location'));
  assert.equal(location.origin, 'http://127.0.0.1:53120');
  assert.equal(location.searchParams.get('link'), 'google');
  const ticket = location.searchParams.get('ticket');

  // il biglietto vale solo per chi ha cominciato, col suo segreto
  const ben = await w.account('ben.estraneo');
  assert.equal((await w.call('POST', '/v1/me/google/link/finish', { ticket, verifier }, ben.token)).status, 400);
  const again = await w.call('POST', '/v1/me/google/link/start', { challenge }, anna.token);
  const state2 = new URL(again.body.url).searchParams.get('state');
  const page2 = await w.raw(`/v1/auth/google/callback?code=${encodeURIComponent(code)}&state=${encodeURIComponent(state2)}`);
  const ticket2 = /accesso|google\?ticket=(atk_[a-z2-7]{32})/.exec(await page2.text())?.[1];
  const done = await w.call('POST', '/v1/me/google/link/finish', { ticket: ticket2, verifier }, anna.token);
  assert.equal(done.status, 200, done.text);
  const me = (await w.call('GET', '/v1/me', null, anna.token)).body.user;
  assert.equal(me.google, true);
  assert.equal((await w.db.prepare('SELECT google_sub FROM users WHERE id = ?1').bind(anna.id).first()).google_sub, claims.sub);
  // da ora si entra anche con Google, nello stesso account
  assert.equal((await signIn(code)).body.user.id, anna.id);

  // con la password resta un modo per entrare: si scollega
  assert.equal((await w.call('DELETE', '/v1/me/google', null, anna.token)).status, 204);
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.user.google, false);

  // un account nato da Google, senza password: Google non si scollega
  const solo = await signIn(googlePerson().code);
  const res = await w.call('DELETE', '/v1/me/google', null, solo.body.session_token);
  assert.equal(res.status, 409);
  assert.equal(res.body.error, 'last_sign_in_method');
});
