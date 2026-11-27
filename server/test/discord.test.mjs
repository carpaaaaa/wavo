// Accesso con Discord. Le chiamate verso discord.com non escono: le ferma Miniflare e risponde un Discord finto,
// che conosce i codici e gli utenti decisi da ogni test.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { createHash, createHmac, randomBytes } from 'node:crypto';
import { startWorker, from, freshIp, PASSWORD } from './worker.mjs';
import NAME from '../src/brand.js';

const CLIENT = 'client-di-prova';
const SECRET = 'segreto-del-client-di-prova';
const ORIGIN = 'https://player.test';
const SCHEME = NAME.toLowerCase();

// Il Discord finto: codice → utente (o uno stato d'errore). Tiene le richieste ricevute per poterle guardare.
const codes = new Map();
const seen = [];
async function fakeDiscord(request) {
  const url = new URL(request.url);
  if (url.hostname !== 'discord.com') return null;
  if (url.pathname === '/api/oauth2/token' && request.method === 'POST') {
    const form = new URLSearchParams(await request.text());
    seen.push({ path: url.pathname, form: Object.fromEntries(form), authorization: request.headers.get('authorization'), type: request.headers.get('content-type') });
    const entry = codes.get(form.get('code'));
    if (!entry) return Response.json({ error: 'invalid_grant' }, { status: 400 });
    if (entry.status) return new Response('guasto', { status: entry.status });
    return Response.json({ access_token: `accesso-${form.get('code')}`, token_type: 'Bearer', expires_in: 604800, refresh_token: 'r', scope: 'identify email' });
  }
  if (url.pathname === '/api/users/@me') {
    const token = (request.headers.get('authorization') || '').replace(/^Bearer accesso-/, '');
    seen.push({ path: url.pathname, authorization: request.headers.get('authorization') });
    const entry = codes.get(token);
    return entry ? Response.json(entry) : Response.json({ message: '401: Unauthorized' }, { status: 401 });
  }
  return new Response('non previsto', { status: 404 });
}

let w;
let counter = 0;
before(async () => {
  w = await startWorker({
    bindings: { DISCORD_CLIENT_ID: CLIENT, DISCORD_CLIENT_SECRET: SECRET, PUBLIC_URL: ORIGIN, EARLY_SUPPORTERS: '3' },
    outbound: fakeDiscord,
  });
});
after(async () => { await w?.dispose(); });

// Un utente Discord e il codice che lo rappresenta nel giro.
function discordUser(fields = {}) {
  counter += 1;
  const user = { id: String(900000000000000000n + BigInt(counter)), username: `utente${counter}`, global_name: `Utente ${counter}`, email: `discord${counter}@example.com`, verified: true, ...fields };
  const code = `codice-${counter}`;
  codes.set(code, user);
  return { user, code };
}
const b64url = (buffer) => Buffer.from(buffer).toString('base64url');
function pkce() {
  const verifier = b64url(randomBytes(32));
  return { verifier, challenge: b64url(createHash('sha256').update(verifier).digest()) };
}
// Fa partire il giro e restituisce lo state che Discord riporterebbe indietro.
async function begin(challenge, device = 'Mac di prova', worker = w) {
  const res = await worker.raw(`/v1/auth/discord/start?challenge=${challenge}&device=${encodeURIComponent(device)}`);
  assert.equal(res.status, 302, await res.text());
  return new URL(res.headers.get('location'));
}
const back = (code, state, lang = 'en', worker = w) => worker.raw(`/v1/auth/discord/callback?code=${encodeURIComponent(code)}&state=${encodeURIComponent(state)}`, { headers: { 'accept-language': lang } });
const ticketIn = (html) => new RegExp(`${SCHEME}://accesso\\?ticket=(atk_[a-z2-7]{32})`).exec(html)?.[1] ?? null;
const exchange = (ticket, verifier, extra = {}) => w.call('POST', '/v1/auth/exchange', { ticket, verifier, ...extra }, null, from(freshIp()));
// Tutto il giro: partenza, ritorno, scambio del biglietto. Restituisce la risposta dello scambio.
async function signIn(code) {
  const { verifier, challenge } = pkce();
  const authorize = await begin(challenge);
  const page = await back(code, authorize.searchParams.get('state'));
  const html = await page.text();
  assert.equal(page.status, 200, html);
  return exchange(ticketIn(html), verifier);
}
// Collegare Discord a un account già aperto, un passo alla volta: l'app comincia (e tiene il segreto), il
// browser torna da Discord con un biglietto, l'app chiude con la sua sessione e il suo segreto.
async function linkBegin(who) {
  const { verifier, challenge } = pkce();
  const started = await w.call('POST', '/v1/me/discord/link/start', { challenge }, who.token);
  assert.equal(started.status, 200, started.text);
  return { verifier, challenge, authorize: new URL(started.body.url), state: new URL(started.body.url).searchParams.get('state') };
}
const linkTicketIn = (html) => new RegExp(`${SCHEME}://discord\\?ticket=(atk_[a-z2-7]{32})`).exec(html)?.[1] ?? null;
async function linkReturn(code, state, lang = 'en') {
  const page = await back(code, state, lang);
  const html = await page.text();
  return { page, html, ticket: linkTicketIn(html) };
}
const finish = (who, ticket, verifier) => w.call('POST', '/v1/me/discord/link/finish', { ticket, verifier }, who?.token ?? null);
// Tutto il giro del collegamento. Restituisce la risposta della chiusura.
async function link(who, code) {
  const { verifier, state } = await linkBegin(who);
  const { page, html, ticket } = await linkReturn(code, state);
  assert.equal(page.status, 200, html);
  return finish(who, ticket, verifier);
}
const discordOf = async (who) => (await w.call('GET', '/v1/me', null, who.token)).body.user.discord;
const linkedTo = async (discordId) => (await w.db.prepare('SELECT id FROM users WHERE discord_id = ?1').bind(discordId).all()).results.map((r) => r.id);

// Uno state firmato come lo firma il server, per provarne uno scaduto.
function signedState(payload) {
  const body = b64url(JSON.stringify(payload));
  return `${body}.${b64url(createHmac('sha256', `oauth-state:${SECRET}`).update(body).digest())}`;
}

test('senza le variabili di Discord le rotte rispondono 404 not_configured', async () => {
  const off = await startWorker();
  try {
    const anna = await off.account('senza.discord');
    for (const res of [
      await off.call('GET', `/v1/auth/discord/start?challenge=${pkce().challenge}`),
      await off.call('GET', '/v1/auth/discord/callback?code=x&state=y'),
      await off.call('POST', '/v1/me/discord/link/start', { challenge: pkce().challenge }, anna.token),
      await off.call('POST', '/v1/me/discord/link/finish', { ticket: `atk_${'a'.repeat(32)}`, verifier: pkce().verifier }, anna.token),
    ]) {
      assert.equal(res.status, 404);
      assert.equal(res.body.error, 'not_configured');
    }
    // Basta che ne manchi una.
    for (const missing of ['DISCORD_CLIENT_ID', 'DISCORD_CLIENT_SECRET', 'PUBLIC_URL']) {
      const partial = await startWorker({ bindings: { DISCORD_CLIENT_ID: CLIENT, DISCORD_CLIENT_SECRET: SECRET, PUBLIC_URL: ORIGIN, [missing]: undefined } });
      try {
        assert.equal((await partial.call('GET', `/v1/auth/discord/start?challenge=${pkce().challenge}`)).body.error, 'not_configured', missing);
      } finally {
        await partial.dispose();
      }
    }
  } finally {
    await off.dispose();
  }
});

test('partenza: 302 verso Discord con i campi giusti e uno state firmato', async () => {
  const { challenge } = pkce();
  const authorize = await begin(challenge);
  assert.equal(`${authorize.origin}${authorize.pathname}`, 'https://discord.com/oauth2/authorize');
  assert.equal(authorize.searchParams.get('response_type'), 'code');
  assert.equal(authorize.searchParams.get('client_id'), CLIENT);
  assert.equal(authorize.searchParams.get('scope'), 'identify email');
  assert.equal(authorize.searchParams.get('redirect_uri'), `${ORIGIN}/v1/auth/discord/callback`);
  const state = authorize.searchParams.get('state');
  const payload = JSON.parse(Buffer.from(state.split('.')[0], 'base64url').toString());
  assert.equal(payload.c, challenge);
  assert.equal(payload.d, 'Mac di prova');
  assert.ok(payload.e > Date.now() + 9 * 60_000 && payload.e <= Date.now() + 10 * 60_000, 'scade fra 10 minuti');
  assert.ok(!authorize.href.includes(SECRET), 'il segreto non viaggia');

  for (const bad of ['', 'corta', 'x'.repeat(44), `${'x'.repeat(42)}=`]) {
    const res = await w.call('GET', `/v1/auth/discord/start?challenge=${encodeURIComponent(bad)}`);
    assert.equal(res.status, 400);
    assert.equal(res.body.error, 'invalid_challenge');
  }
  // L'indirizzo di ritorno nasce da PUBLIC_URL: un altro Host non lo sposta.
  const other = await w.raw(`/v1/auth/discord/start?challenge=${challenge}`, { headers: { host: 'cattivo.example' } });
  assert.equal(new URL(other.headers.get('location')).searchParams.get('redirect_uri'), `${ORIGIN}/v1/auth/discord/callback`);
});

test('account nuovo: nome e handle da Discord, email solo se verificata, senza password, e l’handle si sceglie una volta senza che conti', async () => {
  const { user, code } = discordUser({ username: 'Luna.Park_88', global_name: 'Luna Park ✨' });
  const { verifier, challenge } = pkce();
  const authorize = await begin(challenge, 'Mac di Luna');
  seen.length = 0;
  const page = await back(code, authorize.searchParams.get('state'), 'it-IT,it;q=0.9');
  const html = await page.text();
  assert.equal(page.status, 200, html);

  // Lo scambio del codice come lo vuole Discord: modulo, credenziali in HTTP Basic, stesso redirect_uri.
  const token = seen.find((r) => r.path === '/api/oauth2/token');
  assert.match(token.type, /^application\/x-www-form-urlencoded/);
  assert.deepEqual(token.form, { grant_type: 'authorization_code', code, redirect_uri: `${ORIGIN}/v1/auth/discord/callback` });
  assert.equal(token.authorization, `Basic ${Buffer.from(`${CLIENT}:${SECRET}`).toString('base64')}`);
  assert.equal(seen.find((r) => r.path === '/api/users/@me').authorization, `Bearer accesso-${code}`);

  // La paginetta: in italiano, senza niente da fuori, con il link che riapre l'app e un pulsante.
  assert.match(page.headers.get('content-type'), /^text\/html/);
  assert.equal(page.headers.get('cache-control'), 'no-store');
  assert.match(html, /<html lang="it"/);
  assert.match(html, new RegExp(`Apri ${NAME}`));
  const ticket = ticketIn(html);
  assert.ok(ticket);
  assert.equal(html.split(`${SCHEME}://accesso?ticket=${ticket}`).length - 1, 2, 'nel refresh e nel pulsante');
  assert.doesNotMatch(html, /https?:\/\//, 'nessun indirizzo esterno: né immagini, né caratteri, né script');
  assert.doesNotMatch(html, /<script|<img|<link/);
  assert.doesNotMatch(html, /[\u2013\u2014]/);
  assert.ok(!html.includes(user.email));
  const row = await w.db.prepare('SELECT * FROM auth_tickets').first();
  assert.ok(!row.hash.includes(ticket.slice(4)), 'del biglietto resta solo l’hash');

  const res = await exchange(ticket, verifier);
  assert.equal(res.status, 200, res.text);
  assert.deepEqual(Object.keys(res.body).sort(), ['needs_handle_review', 'session_token', 'user']);
  assert.match(res.body.session_token, /^ses_[a-z2-7]{40}$/);
  assert.equal(res.body.needs_handle_review, true);
  const u = res.body.user;
  assert.equal(u.handle, 'luna.park_88', 'dal nome utente, secondo le regole degli handle');
  assert.equal(u.display_name, 'Luna Park ✨');
  assert.equal(u.email, user.email);
  assert.equal(u.email_verified, true);
  assert.equal(u.has_password, false);
  assert.equal(u.needs_handle_review, true);
  assert.equal(u.language, 'it');
  assert.deepEqual(u.discord, { username: 'Luna.Park_88' });
  assert.deepEqual(u.badges.map((b) => b.id), ['early_supporter'], 'fra i primi: vale la stessa regola');
  const sessions = (await w.call('GET', '/v1/auth/sessions', null, res.body.session_token)).body.sessions;
  assert.deepEqual(sessions.map((s) => s.device), ['Mac di Luna'], 'il nome del dispositivo dato alla partenza');
  const stored = await w.db.prepare('SELECT password_hash, discord_id FROM users WHERE id = ?1').bind(u.id).first();
  assert.deepEqual(stored, { password_hash: null, discord_id: user.id });

  // Sceglie il suo handle: non conta fra i cambi, e quello dato dal server torna libero subito.
  const who = { token: res.body.session_token };
  const renamed = await w.call('PATCH', '/v1/me', { handle: 'lunapark' }, who.token);
  assert.equal(renamed.status, 200, renamed.text);
  assert.equal(renamed.body.user.handle, 'lunapark');
  assert.equal(renamed.body.user.needs_handle_review, false);
  assert.equal(renamed.body.handle_changes_left, 2, 'la prima scelta non conta');
  assert.deepEqual((await w.call('GET', '/v1/handles/check?handle=luna.park_88')).body, { available: true });
  // Dal secondo in poi vale la regola di tutti.
  assert.equal((await w.call('PATCH', '/v1/me', { handle: 'luna.due' }, who.token)).body.handle_changes_left, 1);

  // Con la password non entra (non ne ha una), nemmeno vuota.
  for (const password of ['', 'qualunque-cosa', 'null']) {
    assert.equal((await w.call('POST', '/v1/auth/login', { login: user.email, password }, null, from(freshIp()))).status, 401);
  }
});

test('tenere l’handle proposto vale come scelta: il primo cambio dopo conta', async () => {
  const { code } = discordUser({ username: 'mi_va_bene' });
  const res = await signIn(code);
  assert.equal(res.body.user.handle, 'mi_va_bene');
  const kept = await w.call('PATCH', '/v1/me', { handle: 'mi_va_bene' }, res.body.session_token);
  assert.equal(kept.body.user.needs_handle_review, false);
  assert.equal(kept.body.handle_changes_left, 2);
  assert.equal((await w.call('PATCH', '/v1/me', { handle: 'ci.ripenso' }, res.body.session_token)).body.handle_changes_left, 1);
});

test('handle da nomi difficili: caratteri tolti, parole riservate e handle presi evitati', async () => {
  await w.account('gia.preso');
  const cases = [
    ['Già.Preso', /^gi\.preso$/], // l'accento va via: resta un handle libero diverso
    ['gia.preso', /^gia\.preso_\d{4}$/], // preso: con un numero in coda
    ['admin', /^admin_\d{4}$/], // riservato
    ['..', /^user$|^user_\d{4}$|^user_[a-z2-7]{12}$/], // niente di valido
    ['ab', /^userab$/], // troppo corto
    ['a'.repeat(32), /^a{24}$/], // troppo lungo
    ['.punto..doppio.', /^punto\.doppio$/],
    ['🎧🎧🎧', /^user(_\d{4}|_[a-z2-7]{12})?$/],
  ];
  for (const [username, pattern] of cases) {
    const { code } = discordUser({ username, global_name: null });
    const res = await signIn(code);
    assert.equal(res.status, 200, username);
    assert.match(res.body.user.handle, pattern, username);
    assert.match(res.body.user.handle, /^(?!\.)(?!.*\.\.)(?!.*\.$)[a-z0-9_.]{3,24}$/);
    assert.ok(res.body.user.display_name.length >= 1, 'senza nome su Discord vale il nome utente o l’handle');
  }
});

test('chi torna: lo stesso Discord porta allo stesso account, e il nome utente si aggiorna', async () => {
  const { user, code } = discordUser({ username: 'ritorna' });
  const first = await signIn(code);
  await w.call('PATCH', '/v1/me', { handle: 'ritorna.sempre', bio: 'Sono io' }, first.body.session_token);

  codes.set('codice-ritorno', { ...user, username: 'ritorna_nuovo', email: 'cambiata@example.com' });
  const again = await signIn('codice-ritorno');
  assert.equal(again.status, 200);
  assert.equal(again.body.user.id, first.body.user.id);
  assert.equal(again.body.user.handle, 'ritorna.sempre');
  assert.equal(again.body.user.bio, 'Sono io');
  assert.equal(again.body.needs_handle_review, false);
  assert.deepEqual(again.body.user.discord, { username: 'ritorna_nuovo' });
  assert.equal(again.body.user.email, user.email, 'l’email dell’account non cambia da sola');
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM users WHERE discord_id = ?1').bind(user.id).first()).n, 1);
});

test('stessa email, verificata da Discord: si collega all’account che c’è già', async () => {
  const anna = await w.account('aveva.password', { display_name: 'Anna Con Password' });
  const { user, code } = discordUser({ email: anna.email.toUpperCase(), username: 'anna_su_discord' });
  const res = await signIn(code);
  assert.equal(res.status, 200, res.text);
  assert.equal(res.body.user.id, anna.id, 'lo stesso account');
  assert.equal(res.body.user.handle, 'aveva.password');
  assert.equal(res.body.user.display_name, 'Anna Con Password', 'niente di suo cambia');
  assert.equal(res.body.needs_handle_review, false);
  assert.equal(res.body.user.has_password, true);
  assert.deepEqual(res.body.user.discord, { username: 'anna_su_discord' });
  // La password vale ancora, e la prossima volta Discord la riconosce dall'id.
  assert.equal((await w.call('POST', '/v1/auth/login', { login: anna.email, password: PASSWORD }, null, from(freshIp()))).status, 200);
  assert.equal((await signIn(code)).body.user.id, anna.id);
  assert.equal((await w.db.prepare('SELECT discord_id FROM users WHERE id = ?1').bind(anna.id).first()).discord_id, user.id);
});

test('stessa email ma NON verificata da Discord: non si entra nell’account di nessuno', async () => {
  const victim = await w.account('vittima');
  const { code } = discordUser({ email: victim.email, verified: false, username: 'finge_di_essere' });
  const res = await signIn(code);
  assert.equal(res.status, 200);
  assert.notEqual(res.body.user.id, victim.id, 'un account suo, separato');
  assert.equal(res.body.user.email, null, 'un’email non verificata non si salva');
  assert.equal(res.body.user.email_verified, false);
  assert.equal(res.body.user.handle, 'finge_di_essere');
  // L'account della vittima non è stato toccato.
  const row = await w.db.prepare('SELECT discord_id, email FROM users WHERE id = ?1').bind(victim.id).first();
  assert.deepEqual(row, { discord_id: null, email: victim.email });
  assert.equal((await w.call('GET', '/v1/me', null, victim.token)).body.user.discord, null);
  // Senza `verified`, o senza email, vale lo stesso.
  for (const fields of [{ email: victim.email, verified: undefined }, { email: victim.email, verified: 'true' }, { email: null }]) {
    const other = await signIn(discordUser(fields).code);
    assert.notEqual(other.body.user.id, victim.id);
    assert.equal(other.body.user.email, null);
  }
});

test('un account con quell’email mai confermato non si eredita: lascia il posto a chi ha dimostrato la casella', async () => {
  const email = 'contesa@example.com';
  // Qualcuno ha registrato l'email (con una sua password) e non l'ha mai confermata.
  await w.call('POST', '/v1/auth/signup', { email, password: 'password-di-un-altro', handle: 'in.agguato' }, null, from(freshIp()));
  const pending = await w.db.prepare('SELECT id FROM users WHERE email = ?1').bind(email).first();
  const res = await signIn(discordUser({ email, username: 'la_vera' }).code);
  assert.equal(res.status, 200);
  assert.notEqual(res.body.user.id, pending.id);
  assert.equal(res.body.user.email, email);
  assert.equal(res.body.user.has_password, false, 'la password scelta dall’altro non c’è più');
  assert.equal(await w.db.prepare('SELECT 1 AS x FROM users WHERE id = ?1').bind(pending.id).first(), null);
  assert.equal((await w.call('POST', '/v1/auth/login', { login: email, password: 'password-di-un-altro' }, null, from(freshIp()))).status, 401);
});

test('state manomesso o scaduto: il ritorno si ferma lì', async () => {
  const { code } = discordUser();
  const { challenge } = pkce();
  const state = (await begin(challenge)).searchParams.get('state');
  const [body, sig] = state.split('.');
  const forged = b64url(JSON.stringify({ c: pkce().challenge, d: 'Altro', e: Date.now() + 600_000 }));
  const users = async () => (await w.db.prepare('SELECT count(*) AS n FROM users').first()).n;
  const tickets = async () => (await w.db.prepare('SELECT count(*) AS n FROM auth_tickets').first()).n;
  const before = await users();
  const ticketsBefore = await tickets();

  for (const bad of [
    `${forged}.${sig}`, // corpo cambiato, firma di prima
    `${body}.${sig.slice(0, -2)}AA`, // firma cambiata
    body, // senza firma
    `${body}.`, '', 'x.y', 'a'.repeat(3000),
    signedState({ c: challenge, d: null, e: Date.now() - 1 }), // firmato bene ma scaduto
    createHmacState('un-altro-segreto', { c: challenge, e: Date.now() + 600_000 }), // firmato con un altro segreto
  ]) {
    const page = await back(code, bad);
    const html = await page.text();
    assert.equal(page.status, 400, bad.slice(0, 40));
    assert.match(html, /data-result="invalid_state"/);
    assert.equal(ticketIn(html), null);
    assert.doesNotMatch(html, new RegExp(`${SCHEME}://`), 'niente che riapra l’app');
  }
  assert.equal(await users(), before, 'nessun account è nato');
  assert.equal(await tickets(), ticketsBefore, 'e nessun biglietto');
  // Uno state firmato bene e ancora valido passa.
  assert.equal((await back(code, signedState({ c: challenge, d: null, e: Date.now() + 60_000 }))).status, 200);
});

function createHmacState(secret, payload) {
  const body = b64url(JSON.stringify(payload));
  return `${body}.${b64url(createHmac('sha256', `oauth-state:${secret}`).update(body).digest())}`;
}

test('Discord che rifiuta il codice, o che non risponde: una pagina d’errore, nessun biglietto', async () => {
  const { challenge } = pkce();
  const state = (await begin(challenge)).searchParams.get('state');
  const unknown = await back('codice-mai-visto', state, 'it');
  assert.equal(unknown.status, 400);
  assert.match(await unknown.text(), /data-result="discord_denied"/);
  // Chi preme «Annulla» torna senza codice.
  const denied = await w.raw(`/v1/auth/discord/callback?error=access_denied&state=${encodeURIComponent(state)}`);
  assert.equal(denied.status, 400);
  assert.match(await denied.text(), /data-result="discord_denied"/);
  codes.set('codice-guasto', { status: 503 });
  const down = await back('codice-guasto', state);
  assert.equal(down.status, 502);
  assert.match(await down.text(), /data-result="discord_unavailable"/);
  codes.set('codice-strano', { username: 'senza-id' });
  assert.equal((await back('codice-strano', state)).status, 400);
});

test('il biglietto: una volta sola, 60 secondi, e solo per chi conosce il segreto', async () => {
  const fresh = async () => {
    const { verifier, challenge } = pkce();
    const state = (await begin(challenge)).searchParams.get('state');
    return { verifier, ticket: ticketIn(await (await back(discordUser().code, state)).text()) };
  };

  // Una volta sola.
  const a = await fresh();
  assert.equal((await exchange(a.ticket, a.verifier)).status, 200);
  const twice = await exchange(a.ticket, a.verifier);
  assert.equal(twice.status, 401);
  assert.equal(twice.body.error, 'invalid_ticket');

  // Scade dopo 60 secondi.
  const b = await fresh();
  const row = await w.db.prepare('SELECT expires_at FROM auth_tickets').first();
  assert.ok(row.expires_at - Date.now() <= 60_000 && row.expires_at > Date.now() + 50_000);
  await w.db.prepare('UPDATE auth_tickets SET expires_at = ?1').bind(Date.now() - 1).run();
  assert.equal((await exchange(b.ticket, b.verifier)).status, 401);

  // Segreto sbagliato: no, e il biglietto è speso (chi l'ha intercettato non può riprovare, e nemmeno chi lo aveva).
  const c = await fresh();
  const wrong = await exchange(c.ticket, pkce().verifier);
  assert.equal(wrong.status, 401);
  assert.equal(wrong.body.error, 'invalid_ticket');
  assert.equal((await exchange(c.ticket, c.verifier)).status, 401, 'un tentativo solo');

  // Il segreto di un altro giro non apre questo biglietto, e viceversa.
  const d = await fresh();
  const e = await fresh();
  assert.equal((await exchange(d.ticket, e.verifier)).status, 401);
  assert.equal((await exchange(e.ticket, e.verifier)).status, 200, 'quello non toccato vale ancora');

  for (const [ticket, verifier] of [['', a.verifier], ['atk_corto', a.verifier], [`atk_${'a'.repeat(32)}`, a.verifier], [a.ticket, ''], [a.ticket, 'corto'], [undefined, undefined]]) {
    assert.equal((await exchange(ticket, verifier)).status, 401);
  }
  // Il nome del dispositivo si può dare anche allo scambio.
  const f = await fresh();
  const named = await exchange(f.ticket, f.verifier, { device: 'Portatile' });
  assert.deepEqual((await w.call('GET', '/v1/auth/sessions', null, named.body.session_token)).body.sessions.map((s) => s.device), ['Portatile']);
});

test('collegare Discord a un account già aperto: l’app comincia, il browser torna con un biglietto, l’app chiude', async () => {
  const anna = await w.account('collega');
  // Serve la challenge, come per l'accesso.
  for (const body of [{}, { challenge: 'corta' }, { challenge: 42 }, null]) {
    const res = await w.call('POST', '/v1/me/discord/link/start', body, anna.token);
    assert.equal(res.status, 400);
    assert.equal(res.body.error, 'invalid_challenge');
  }
  const { verifier, challenge, authorize, state } = await linkBegin(anna);
  assert.equal(`${authorize.origin}${authorize.pathname}`, 'https://discord.com/oauth2/authorize');
  assert.equal(authorize.searchParams.get('redirect_uri'), `${ORIGIN}/v1/auth/discord/callback`);
  assert.equal(authorize.searchParams.get('scope'), 'identify email');
  const payload = JSON.parse(Buffer.from(state.split('.')[0], 'base64url').toString());
  assert.equal(payload.u, anna.id, 'lo state porta chi ha cominciato');
  assert.equal(payload.c, challenge, 'e la challenge');
  assert.ok(payload.e > Date.now() + 9 * 60_000 && payload.e <= Date.now() + 10 * 60_000);

  // Il ritorno dal browser: una pagina che riapre l'app con un biglietto. Niente è ancora collegato.
  const { user, code } = discordUser({ username: 'anna_collegata', email: 'tutta.un.altra@example.com' });
  const { page, html, ticket } = await linkReturn(code, state, 'it');
  assert.equal(page.status, 200, html);
  assert.match(html, /data-result="link_ready"/);
  assert.match(html, /<html lang="it"/);
  assert.ok(ticket);
  assert.equal(html.split(`${SCHEME}://discord?ticket=${ticket}`).length - 1, 2, 'nel refresh e nel pulsante');
  assert.equal(ticketIn(html), null, 'non è un biglietto di accesso');
  assert.doesNotMatch(html, /https?:\/\//);
  assert.equal(await discordOf(anna), null, 'il ritorno da solo non collega');
  assert.deepEqual(await linkedTo(user.id), []);
  const row = await w.db.prepare("SELECT * FROM auth_tickets WHERE kind = 'link'").first();
  assert.ok(!row.hash.includes(ticket.slice(4)), 'del biglietto resta solo l’hash');
  assert.deepEqual([row.user_id, row.discord_id, row.discord_username, row.challenge], [anna.id, user.id, 'anna_collegata', challenge]);
  assert.ok(row.expires_at - Date.now() <= 60_000 && row.expires_at > Date.now() + 50_000, '60 secondi');

  // L'app chiude: la sua sessione, il suo segreto.
  const done = await finish(anna, ticket, verifier);
  assert.equal(done.status, 200, done.text);
  assert.deepEqual(done.body, { discord: { username: 'anna_collegata' } });
  const me = (await w.call('GET', '/v1/me', null, anna.token)).body.user;
  assert.deepEqual(me.discord, { username: 'anna_collegata' });
  assert.equal(me.email, anna.email, 'l’email di Discord non sostituisce la sua');
  assert.deepEqual(await linkedTo(user.id), [anna.id]);
  // Da adesso con quel Discord si entra in questo account.
  assert.equal((await signIn(code)).body.user.id, anna.id);

  // Collegarne un altro prende il posto del primo.
  const second = discordUser({ username: 'secondo_discord' });
  assert.equal((await link(anna, second.code)).status, 200);
  assert.deepEqual(await discordOf(anna), { username: 'secondo_discord' });
  assert.deepEqual(await linkedTo(user.id), []);

  assert.equal((await w.call('POST', '/v1/me/discord/link/start', { challenge }, null)).status, 401);
  assert.equal((await finish(null, ticket, verifier)).status, 401);
});

test('un giro cominciato da un altro account e completato nel browser di qualcuno non collega niente', async () => {
  // Chi attacca comincia il collegamento dal proprio account e fa aprire l'indirizzo di Discord alla vittima,
  // che autorizza col proprio Discord. Prima bastava questo per legare il Discord della vittima all'account
  // di chi attacca: al prossimo «entra con Discord» la vittima sarebbe finita lì dentro.
  const mallory = await w.account('comincia.lei');
  const victim = await w.account('autorizza.lui');
  const { verifier, state } = await linkBegin(mallory);
  const { user, code } = discordUser({ username: 'discord_della_vittima', email: 'solo.della.vittima@example.com' });
  const users = async () => JSON.stringify((await w.db.prepare('SELECT id, discord_id, discord_username, email, handle FROM users ORDER BY id').all()).results);
  const before = await users();

  // La vittima completa il ritorno nel suo browser: nasce solo un biglietto, mostrato a lei.
  const { page, ticket } = await linkReturn(code, state);
  assert.equal(page.status, 200);
  assert.ok(ticket);
  assert.equal(await users(), before, 'nessun account è cambiato');
  assert.equal(await discordOf(mallory), null);
  assert.deepEqual(await linkedTo(user.id), []);

  // Il biglietto arriva all'app della vittima, che non ha cominciato niente: con la sua sessione non vale,
  // qualunque segreto mandi.
  const fromVictim = await finish(victim, ticket, pkce().verifier);
  assert.equal(fromVictim.status, 400);
  assert.equal(fromVictim.body.error, 'invalid_ticket');
  assert.equal(await users(), before);
  // E chi ha cominciato il biglietto non l'ha mai visto: senza, il suo segreto non serve a niente.
  assert.equal((await finish(mallory, `atk_${'a'.repeat(32)}`, verifier)).status, 400);
  assert.equal(await discordOf(mallory), null);

  // La vittima che poi entra con Discord trova un account suo, non quello di chi ha cominciato.
  const own = await signIn(code);
  assert.equal(own.status, 200);
  assert.notEqual(own.body.user.id, mallory.id);
  assert.deepEqual(await linkedTo(user.id), [own.body.user.id]);
});

test('chiudere dalla sessione di un altro account: rifiutato, anche col segreto giusto', async () => {
  const anna = await w.account('ha.cominciato');
  const bruno = await w.account('prova.a.chiudere');
  const { verifier, state } = await linkBegin(anna);
  const { user, code } = discordUser();
  const { ticket } = await linkReturn(code, state);

  const refused = await finish(bruno, ticket, verifier);
  assert.equal(refused.status, 400);
  assert.equal(refused.body.error, 'invalid_ticket');
  assert.equal(await discordOf(bruno), null);
  assert.equal(await discordOf(anna), null);
  assert.deepEqual(await linkedTo(user.id), []);
  // Un biglietto ha un tentativo solo: dopo quello sbagliato non vale più nemmeno per chi aveva cominciato.
  assert.equal((await finish(anna, ticket, verifier)).status, 400);
  assert.equal(await discordOf(anna), null);
});

test('segreto sbagliato, biglietto riusato, scaduto o dell’altro tipo: rifiutati', async () => {
  const anna = await w.account('biglietti.link');
  const ready = async () => {
    const { verifier, state } = await linkBegin(anna);
    const { user, code } = discordUser();
    const { ticket } = await linkReturn(code, state);
    return { verifier, ticket, user, code };
  };

  // Segreto sbagliato: no, e il biglietto è speso.
  const a = await ready();
  const wrong = await finish(anna, a.ticket, pkce().verifier);
  assert.equal(wrong.status, 400);
  assert.equal(wrong.body.error, 'invalid_ticket');
  assert.equal((await finish(anna, a.ticket, a.verifier)).status, 400, 'un tentativo solo');
  assert.equal(await discordOf(anna), null);

  // Scaduto dopo 60 secondi.
  const b = await ready();
  await w.db.prepare('UPDATE auth_tickets SET expires_at = ?1').bind(Date.now() - 1).run();
  assert.equal((await finish(anna, b.ticket, b.verifier)).status, 400);
  assert.equal(await discordOf(anna), null);

  // Il segreto di un altro giro non chiude questo.
  const c = await ready();
  const d = await ready();
  assert.equal((await finish(anna, c.ticket, d.verifier)).status, 400);

  // Una volta sola: usato bene, la seconda volta non vale.
  const once = await finish(anna, d.ticket, d.verifier);
  assert.equal(once.status, 200);
  assert.equal((await finish(anna, d.ticket, d.verifier)).status, 400);
  assert.deepEqual(await linkedTo(d.user.id), [anna.id]);

  // Un biglietto di collegamento non apre una sessione, e uno di accesso non collega.
  const e = await ready();
  const sessions = async () => (await w.db.prepare('SELECT count(*) AS n FROM sessions').first()).n;
  const count = await sessions();
  const asLogin = await exchange(e.ticket, e.verifier);
  assert.equal(asLogin.status, 401);
  assert.equal(await sessions(), count, 'nessuna sessione nuova');
  const login = pkce();
  const loginState = (await begin(login.challenge)).searchParams.get('state');
  const loginTicket = ticketIn(await (await back(discordUser().code, loginState)).text());
  assert.equal((await finish(anna, loginTicket, login.verifier)).status, 400);

  for (const [ticket, verifier] of [['', a.verifier], ['atk_corto', a.verifier], [a.ticket, ''], [a.ticket, 'corto'], [undefined, undefined]]) {
    assert.equal((await finish(anna, ticket, verifier)).status, 400);
  }
});

test('un Discord già di un altro account non si collega: né al ritorno, né alla chiusura', async () => {
  const anna = await w.account('prima.arrivata');
  const bruno = await w.account('vorrebbe.lo.stesso');
  const { user, code } = discordUser({ email: 'una.casella.sua@example.com' });
  assert.equal((await link(anna, code)).status, 200);

  // Già di Anna quando Bruno torna dal browser: pagina d'errore, nessun biglietto.
  const first = await linkBegin(bruno);
  const refused = await linkReturn(code, first.state);
  assert.equal(refused.page.status, 409);
  assert.match(refused.html, /data-result="discord_taken"/);
  assert.equal(refused.ticket, null);
  assert.equal(await discordOf(bruno), null);

  // Libero al ritorno, preso da un altro prima della chiusura: rifiutato lì.
  const other = discordUser();
  const second = await linkBegin(bruno);
  const ready = await linkReturn(other.code, second.state);
  assert.ok(ready.ticket);
  const taker = await signIn(other.code);
  assert.equal(taker.status, 200, 'nel frattempo qualcuno entra con quel Discord e nasce il suo account');
  const late = await finish(bruno, ready.ticket, second.verifier);
  assert.equal(late.status, 409);
  assert.equal(late.body.error, 'discord_taken');
  assert.equal(await discordOf(bruno), null);
  assert.deepEqual(await linkedTo(other.user.id), [taker.body.user.id]);
  assert.deepEqual(await linkedTo(user.id), [anna.id]);

  // Ricollegare il proprio va bene (aggiorna il nome utente).
  codes.set('codice-rinominato', { ...user, username: 'nome_nuovo' });
  assert.equal((await link(anna, 'codice-rinominato')).status, 200);
  assert.deepEqual(await discordOf(anna), { username: 'nome_nuovo' });
});

test('scollegare: sì se resta la password, no se Discord è l’unico modo per entrare', async () => {
  // Con password: si scollega, e quel Discord non porta più qui.
  const anna = await w.account('scollega');
  const { code } = discordUser({ email: 'altra.casella@example.com' });
  assert.equal((await link(anna, code)).status, 200);
  assert.equal((await w.call('DELETE', '/v1/me/discord', null, anna.token)).status, 204);
  assert.equal(await discordOf(anna), null);
  assert.equal((await w.call('DELETE', '/v1/me/discord', null, anna.token)).status, 204, 'due volte non è un errore');
  assert.notEqual((await signIn(code)).body.user.id, anna.id);

  // Nato da Discord, senza password: rifiutato.
  const born = await signIn(discordUser().code);
  const token = born.body.session_token;
  const refused = await w.call('DELETE', '/v1/me/discord', null, token);
  assert.equal(refused.status, 409);
  assert.equal(refused.body.error, 'last_sign_in_method');
  assert.deepEqual((await w.call('GET', '/v1/me', null, token)).body.user.discord, { username: born.body.user.discord.username });

  // Con un'email verificata può darsi una password dal recupero, e allora sì.
  const email = born.body.user.email;
  assert.equal((await w.call('POST', '/v1/auth/password/forgot', { email }, null, from(freshIp()))).status, 202);
  assert.equal((await w.call('POST', '/v1/auth/password/reset', { email, code: w.codeFor(email), password: 'password-tutta-mia' }, null, from(freshIp()))).status, 204);
  const login = await w.call('POST', '/v1/auth/login', { login: email, password: 'password-tutta-mia' }, null, from(freshIp()));
  assert.equal(login.status, 200);
  assert.equal(login.body.user.has_password, true);
  assert.equal((await w.call('DELETE', '/v1/me/discord', null, login.body.session_token)).status, 204);
});

test('show_discord: il nome Discord si vede nel profilo pubblico solo se lo si vuole', async () => {
  const born = await signIn(discordUser({ username: 'si_vede_o_no' }).code);
  const viewer = await w.account('guarda.discord');
  const handle = born.body.user.handle;
  const pub = async () => (await w.call('GET', `/v1/users/${handle}`, null, viewer.token)).body.user.discord;
  assert.equal(born.body.user.privacy.show_discord, false);
  assert.equal(await pub(), null, 'di base no');
  await w.call('PATCH', '/v1/me', { privacy: { show_discord: true } }, born.body.session_token);
  assert.deepEqual(await pub(), { username: 'si_vede_o_no' });
  await w.call('PATCH', '/v1/me', { privacy: { show_discord: false } }, born.body.session_token);
  assert.equal(await pub(), null);
  assert.equal((await w.call('PATCH', '/v1/me', { privacy: { show_discord: 'sì' } }, born.body.session_token)).body.error, 'invalid_show_discord');
});

test('un account senza password si elimina confermando il proprio handle', async () => {
  const born = await signIn(discordUser({ username: 'senza_password' }).code);
  const token = born.body.session_token;
  assert.equal((await w.call('DELETE', '/v1/me', { password: 'qualunque' }, token)).body.error, 'handle_required');
  assert.equal((await w.call('DELETE', '/v1/me', { handle: 'un_altro' }, token)).body.error, 'handle_required');
  assert.equal((await w.call('DELETE', '/v1/me', { handle: '@Senza_Password' }, token)).status, 204);
  assert.equal(await w.db.prepare('SELECT 1 AS x FROM users WHERE id = ?1').bind(born.body.user.id).first(), null);
  assert.equal((await w.call('GET', '/v1/me', null, token)).status, 401);
});

test('lo schema dell’app si cambia con APP_SCHEME, e la pagina è in inglese se il browser non è in italiano', async () => {
  const custom = await startWorker({ bindings: { DISCORD_CLIENT_ID: CLIENT, DISCORD_CLIENT_SECRET: SECRET, PUBLIC_URL: `${ORIGIN}/`, APP_SCHEME: 'Altro-Schema', APP_NAME: 'Altro Nome' }, outbound: fakeDiscord });
  try {
    const { challenge } = pkce();
    const authorize = await begin(challenge, 'Mac', custom);
    assert.equal(authorize.searchParams.get('redirect_uri'), `${ORIGIN}/v1/auth/discord/callback`, 'PUBLIC_URL con la barra finale va bene');
    const page = await back(discordUser().code, authorize.searchParams.get('state'), 'de-CH,de;q=0.9', custom);
    const html = await page.text();
    assert.match(html, /<html lang="en"/);
    assert.match(html, /altro-schema:\/\/accesso\?ticket=atk_/);
    assert.match(html, /Open Altro Nome/);
    assert.ok(!html.includes(NAME), 'il nome viene da APP_NAME');
  } finally {
    await custom.dispose();
  }
});
