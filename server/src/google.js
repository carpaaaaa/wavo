// Accesso con Google, accanto a email e password e a Discord. Lo stesso giro di Discord (discord.js), con lo stesso
// state firmato, lo stesso segreto dell'app (challenge) e lo stesso biglietto monouso: l'app apre
// /v1/auth/google/start nel foglio d'accesso del sistema, Google riporta la persona su /v1/auth/google/callback, e il
// biglietto torna all'app, che lo scambia con una sessione (POST /v1/auth/exchange, in discord.js).
//
// Solo gli scope openid, email e profile: sono quelli che Google non chiede di verificare, quindi chi entra non vede
// la schermata «app non verificata». prompt=select_account fa scegliere l'account anche a chi ne ha uno solo.
//
// Indirizzi e campi dalla documentazione OpenID Connect di Google (letta il 27 novembre 2026): autorizzazione su
// https://accounts.google.com/o/oauth2/v2/auth, codice scambiato su https://oauth2.googleapis.com/token (modulo con
// client_id e client_secret). La risposta porta l'id_token: arriva direttamente da Google in https, quindi la sua
// guida dice che la firma non serve controllarla; si controllano aud (il nostro client), iss e la scadenza.

import * as auth from './auth.js';
import { appScheme } from './brand.js';
import { fail, isUniqueError, optDevice, json, noContent, readJson } from './http.js';
import { earlySupporterStatements, earlySupporters } from './badges.js';
import { applyPendingSupports } from './support.js';
import { CHALLENGE_RE, STATE_MS, TICKET_MS, checkChallenge, placeholderHandle, languageOf, page, signState, verifyState, returnPort, backToApp, spendTicket } from './discord.js';

const AUTHORIZE_URL = 'https://accounts.google.com/o/oauth2/v2/auth';
const TOKEN_URL = 'https://oauth2.googleapis.com/token';
const ISSUERS = new Set(['https://accounts.google.com', 'accounts.google.com']);

const configured = (env) => Boolean(env.GOOGLE_CLIENT_ID && env.GOOGLE_CLIENT_SECRET && env.PUBLIC_URL);
function requireConfigured(env) {
  if (!configured(env)) fail(404, 'not_configured', 'Sign in with Google is not set up on this server.');
}

// L'indirizzo di ritorno nasce da PUBLIC_URL, mai dalla richiesta, come per Discord.
const redirectUri = (env) => `${new URL(env.PUBLIC_URL).origin}/v1/auth/google/callback`;

// L'indirizzo di Google per un giro: dentro lo state firmato la challenge, il ricevitore dell'app e, per un
// collegamento, l'account che l'ha cominciato.
async function authorizeUrl(env, fields) {
  const url = new URL(AUTHORIZE_URL);
  url.searchParams.set('response_type', 'code');
  url.searchParams.set('client_id', env.GOOGLE_CLIENT_ID);
  url.searchParams.set('scope', 'openid email profile');
  url.searchParams.set('redirect_uri', redirectUri(env));
  url.searchParams.set('prompt', 'select_account');
  url.searchParams.set('state', await signState(env, { ...fields, g: 1, e: Date.now() + STATE_MS }));
  return url.href;
}

// POST /v1/me/google/link/start { challenge, return_port? }: collegare Google all'account già aperto. Come per
// Discord, il ritorno non collega niente: crea un biglietto che l'app chiude con la sua sessione (link/finish).
export async function linkStart(c) {
  requireConfigured(c.env);
  const body = await readJson(c.request);
  const challenge = checkChallenge(body.challenge);
  const port = returnPort(body.return_port);
  return json({ url: await authorizeUrl(c.env, { u: c.me.id, c: challenge, ...(port && { p: port }) }) });
}

// POST /v1/me/google/link/finish { ticket, verifier }: vale solo per l'account che ha cominciato e col suo segreto.
export async function linkFinish(c) {
  requireConfigured(c.env);
  const body = await readJson(c.request);
  const refused = () => fail(400, 'invalid_ticket', 'Missing, used or expired ticket.');
  const ticket = typeof body.ticket === 'string' ? body.ticket : '';
  const verifier = typeof body.verifier === 'string' ? body.verifier : '';
  if (!/^atk_[a-z2-7]{32}$/.test(ticket) || !/^[A-Za-z0-9._~-]{43,128}$/.test(verifier)) refused();
  const now = Date.now();
  const row = await spendTicket(c.db, ticket, verifier, 'link', now);
  if (!row || row.user_id !== c.me.id || !row.google_sub) refused();
  const taken = () => fail(409, 'google_taken', 'This Google account is connected to another account.');
  const owner = await c.db.prepare('SELECT id FROM users WHERE google_sub = ?1').bind(row.google_sub).first();
  if (owner && owner.id !== c.me.id) taken();
  try {
    await c.db.prepare('UPDATE users SET google_sub = ?2, updated_at = ?3 WHERE id = ?1').bind(c.me.id, row.google_sub, now).run();
  } catch (err) {
    if (isUniqueError(err, 'users.google_sub')) taken();
    throw err;
  }
  return json({ google: true });
}

// DELETE /v1/me/google: si scollega solo se resta un altro modo per entrare (una password o Discord).
export async function unlink(c) {
  if (!c.me.google_sub) return noContent();
  if (!c.me.password_hash && !c.me.discord_id) fail(409, 'last_sign_in_method', 'Google is the only way into this account: set a password or connect Discord first.');
  await c.db.prepare('UPDATE users SET google_sub = NULL, updated_at = ?2 WHERE id = ?1').bind(c.me.id, Date.now()).run();
  return noContent();
}

// GET /v1/auth/google/start?challenge=&device=
export async function start(c) {
  requireConfigured(c.env);
  const challenge = checkChallenge(c.url.searchParams.get('challenge') || '');
  const device = optDevice(c.url.searchParams.get('device'));
  const port = returnPort(c.url.searchParams.get('return_port'));
  const url = new URL(AUTHORIZE_URL);
  url.searchParams.set('response_type', 'code');
  url.searchParams.set('client_id', c.env.GOOGLE_CLIENT_ID);
  url.searchParams.set('scope', 'openid email profile');
  url.searchParams.set('redirect_uri', redirectUri(c.env));
  url.searchParams.set('prompt', 'select_account');
  url.searchParams.set('state', await signState(c.env, { c: challenge, d: device, g: 1, ...(port && { p: port }), e: Date.now() + STATE_MS }));
  return new Response(null, { status: 302, headers: { location: url.href, 'cache-control': 'no-store' } });
}

function unb64url(text) {
  const s = text.replace(/-/g, '+').replace(/_/g, '/');
  return Uint8Array.from(atob(s + '='.repeat((4 - (s.length % 4)) % 4)), (ch) => ch.charCodeAt(0));
}

// I campi dell'id_token, se è per noi e non è scaduto; null altrimenti.
function claimsOf(env, idToken, now) {
  if (typeof idToken !== 'string' || idToken.length > 8192) return null;
  const parts = idToken.split('.');
  if (parts.length !== 3) return null;
  try {
    const claims = JSON.parse(new TextDecoder().decode(unb64url(parts[1])));
    const audience = Array.isArray(claims.aud) ? claims.aud : [claims.aud];
    if (!audience.includes(env.GOOGLE_CLIENT_ID) || !ISSUERS.has(claims.iss)) return null;
    if (typeof claims.exp !== 'number' || claims.exp * 1000 <= now) return null;
    return typeof claims.sub === 'string' && /^[0-9A-Za-z_-]{1,255}$/.test(claims.sub) ? claims : null;
  } catch {
    return null;
  }
}

// Scambia il codice e legge chi è entrato. Null se Google rifiuta il codice; lancia se non risponde.
async function googleUser(env, code, now) {
  const res = await fetch(TOKEN_URL, {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'authorization_code', code, redirect_uri: redirectUri(env),
      client_id: env.GOOGLE_CLIENT_ID, client_secret: env.GOOGLE_CLIENT_SECRET,
    }),
  });
  if (res.status >= 500) throw new Error(`token ${res.status}`);
  if (!res.ok) return null;
  const token = await res.json();
  return claimsOf(env, token?.id_token, now);
}

// Il nome da mostrare: quello di Google ripulito, o l'handle se non ne resta niente.
function displayNameFrom(g, handle) {
  const raw = String(g.name || g.given_name || '').replace(/[\u0000-\u001f\u007f]/g, '').trim();
  return [...raw].slice(0, 32).join('').trim() || handle;
}

// L'account a cui porta questo accesso con Google: quello già collegato; altrimenti quello con la stessa email, ma
// solo se Google dice che l'email è verificata; altrimenti uno nuovo. Restituisce { user } o { problem }.
async function accountFor(c, g, now) {
  const linked = await c.db.prepare('SELECT * FROM users WHERE google_sub = ?1').bind(g.sub).first();
  if (linked) return { user: linked };

  // Un'email non verificata da Google non dimostra niente: non apre l'account di nessuno e non si salva.
  const email = g.email_verified === true && typeof g.email === 'string' && g.email.includes('@') && g.email.length <= 254 ? g.email.trim().toLowerCase() : null;
  const statements = [];
  if (email) {
    const existing = await c.db.prepare('SELECT * FROM users WHERE email = ?1').bind(email).first();
    if (existing?.email_verified) {
      // Già collegato a un altro account Google: non si sovrascrive.
      if (existing.google_sub) return { problem: 'google_conflict' };
      await c.db.prepare('UPDATE users SET google_sub = ?2, updated_at = ?3 WHERE id = ?1').bind(existing.id, g.sub, now).run();
      return { user: { ...existing, google_sub: g.sub } };
    }
    if (existing) {
      // Un account con questa email mai confermato non si eredita: lascia il posto a chi ha dimostrato la casella.
      statements.push(
        c.db.prepare('DELETE FROM email_codes WHERE user_id = ?1').bind(existing.id),
        c.db.prepare('DELETE FROM users WHERE id = ?1 AND email_verified = 0').bind(existing.id),
      );
    }
  }

  // Un handle provvisorio casuale: l'app chiede subito di sceglierne uno (needs_handle_review), come per Discord.
  const handle = placeholderHandle();
  const user = {
    id: crypto.randomUUID(), email, email_verified: 1, password_hash: null, handle, display_name: displayNameFrom(g, handle),
    language: languageOf(c.request), google_sub: g.sub, needs_handle_review: 1, share_taste: 1, created_at: now,
  };
  // share_taste = 1: «Share my taste» accesa di base per gli account nuovi, come in src/accounts.js.
  statements.push(
    c.db
      .prepare(
        `INSERT INTO users (id, email, email_verified, password_hash, handle, display_name, name_key, language, google_sub,
           needs_handle_review, share_taste, created_at, updated_at)
         VALUES (?1, ?2, 1, NULL, ?3, ?4, ?5, ?6, ?7, 1, 1, ?8, ?8)`,
      )
      .bind(user.id, email, handle, user.display_name, user.display_name.toLowerCase(), user.language, g.sub, now),
    // Un account nato così è già confermato: conta fra i primi come gli altri.
    ...earlySupporterStatements(c.db, user.id, earlySupporters(c.env), now),
  );
  try {
    await c.db.batch(statements);
  } catch (err) {
    // Due ritorni insieme per lo stesso account Google: l'account l'ha creato l'altro.
    if (isUniqueError(err, 'users.google_sub')) {
      const again = await c.db.prepare('SELECT * FROM users WHERE google_sub = ?1').bind(g.sub).first();
      if (again) return { user: again };
    }
    if (isUniqueError(err, 'users.handle') || isUniqueError(err, 'users.email')) return { problem: 'try_again' };
    throw err;
  }
  await applyPendingSupports(c.db, user.id, email, now);
  return { user };
}

// GET /v1/auth/google/callback?code=&state=
export async function callback(c) {
  requireConfigured(c.env);
  const lang = languageOf(c.request);
  const now = Date.now();
  const state = await verifyState(c.env, c.url.searchParams.get('state'), now);
  // Lo state deve venire da un giro di Google: uno di Discord non vale qui.
  if (!state || state.g !== 1 || typeof state.c !== 'string' || !CHALLENGE_RE.test(state.c)) return page(c.env, lang, 400, 'invalid_state');
  // Con il ricevitore dell'app (discord.js, backToApp) anche un accesso andato male torna lì.
  const fallito = (status, problem) => (state.p ? backToApp(state.p, { error: problem }) : page(c.env, lang, status, problem));
  const code = c.url.searchParams.get('code') || '';
  // Chi chiude la scelta dell'account torna qui senza codice (error=access_denied).
  if (!code || code.length > 2048) return fallito(400, 'google_denied');

  let g = null;
  try {
    g = await googleUser(c.env, code, now);
  } catch (err) {
    console.error('google: non raggiungibile', String(err?.message || err));
    return fallito(502, 'google_unavailable');
  }
  if (!g) return fallito(400, 'google_denied');

  // Collegamento chiesto da chi è già entrato: nasce solo un biglietto con dentro chi ha cominciato e l'account
  // Google appena letto. Lo chiude l'app, con la sua sessione e il suo segreto.
  if (state.u) {
    const owner = await c.db.prepare('SELECT id FROM users WHERE google_sub = ?1').bind(g.sub).first();
    if (owner && owner.id !== state.u) return fallito(409, 'google_taken');
    const ticket = `atk_${auth.randomBase32(32)}`;
    await c.db.batch([
      c.db.prepare('DELETE FROM auth_tickets WHERE expires_at <= ?1').bind(now),
      c.db
        .prepare(`INSERT INTO auth_tickets (hash, kind, user_id, challenge, google_sub, expires_at) VALUES (?1, 'link', ?2, ?3, ?4, ?5)`)
        .bind(await auth.sha256Hex(ticket), state.u, state.c, g.sub, now + TICKET_MS),
    ]);
    if (state.p) return backToApp(state.p, { ticket, link: 'google' });
    return page(c.env, lang, 200, 'link_ready', `${appScheme(c.env)}://google?ticket=${ticket}`);
  }

  const { user, problem } = await accountFor(c, g, now);
  if (problem) return fallito(problem === 'try_again' ? 503 : 409, problem);

  // Il biglietto: monouso, 60 secondi, legato alla challenge con cui è partito il giro. Si salva solo il suo hash.
  const ticket = `atk_${auth.randomBase32(32)}`;
  await c.db.batch([
    c.db.prepare('DELETE FROM auth_tickets WHERE expires_at <= ?1').bind(now),
    c.db
      .prepare(`INSERT INTO auth_tickets (hash, kind, user_id, challenge, device, expires_at) VALUES (?1, 'signin', ?2, ?3, ?4, ?5)`)
      .bind(await auth.sha256Hex(ticket), user.id, state.c, state.d ?? null, now + TICKET_MS),
  ]);
  if (state.p) return backToApp(state.p, { ticket });
  return page(c.env, lang, 200, 'signed_in', `${appScheme(c.env)}://accesso?ticket=${ticket}`);
}
