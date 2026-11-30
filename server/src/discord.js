// Accesso con Discord, accanto a email e password. Il giro passa dal browser: l'app apre /v1/auth/discord/start,
// Discord riporta la persona su /v1/auth/discord/callback, e una paginetta riapre l'app con un biglietto monouso
// che l'app scambia con una sessione (POST /v1/auth/exchange).
//
// L'app tiene un segreto (verifier) e manda solo il suo SHA-256 (challenge): il biglietto vale solo per chi
// conosce il segreto, quindi un'altra app che intercetta l'indirizzo di ritorno non ci fa niente.
//
// Collegare Discord a un account già aperto fa lo stesso giro, e il ritorno dal browser non collega niente: crea
// solo un biglietto, che vale se lo presenta una sessione dell'account che ha cominciato, col suo segreto
// (POST /v1/me/discord/link/finish). Così chi ha autorizzato nel browser e l'app che ha cominciato sono per forza
// la stessa persona: far completare a qualcuno un giro cominciato da un altro account non collega niente.
//
// Indirizzi e campi di Discord dalla sua documentazione OAuth2 (letta il 27 novembre 2026): autorizzazione su
// https://discord.com/oauth2/authorize, scambio del codice su https://discord.com/api/oauth2/token (modulo
// application/x-www-form-urlencoded, credenziali in HTTP Basic), utente su https://discord.com/api/users/@me
// (id, username, global_name; email e verified con lo scope email).

import * as auth from './auth.js';
import { appName, appScheme } from './brand.js';
import { fail, json, noContent, readJson, optDevice, isUniqueError } from './http.js';
import { handleProblem, handleTaken } from './handles.js';
import { privateUser } from './users.js';
import { newSession } from './accounts.js';
import { profileExtras, earlySupporterStatements, earlySupporters } from './badges.js';
import { applyPendingSupports } from './support.js';

const AUTHORIZE_URL = 'https://discord.com/oauth2/authorize';
const TOKEN_URL = 'https://discord.com/api/oauth2/token';
const USER_URL = 'https://discord.com/api/users/@me';
export const STATE_MS = 10 * 60 * 1000;
export const TICKET_MS = 60 * 1000;
// SHA-256 in base64url: 43 caratteri. Il segreto dell'app: da 43 a 128 caratteri, come in PKCE.
export const CHALLENGE_RE = /^[A-Za-z0-9_-]{43}$/;
const VERIFIER_RE = /^[A-Za-z0-9._~-]{43,128}$/;
const TICKET_RE = /^atk_[a-z2-7]{32}$/;
const encoder = new TextEncoder();

const b64url = (bytes) => btoa(String.fromCharCode(...bytes)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
function unb64url(text) {
  const s = text.replace(/-/g, '+').replace(/_/g, '/');
  return Uint8Array.from(atob(s + '='.repeat((4 - (s.length % 4)) % 4)), (ch) => ch.charCodeAt(0));
}

const configured = (env) => Boolean(env.DISCORD_CLIENT_ID && env.DISCORD_CLIENT_SECRET && env.PUBLIC_URL);
function requireConfigured(env) {
  if (!configured(env)) fail(404, 'not_configured', 'Sign in with Discord is not set up on this server.');
}

// L'indirizzo di ritorno nasce da PUBLIC_URL, mai dalla richiesta: chi chiama con un altro Host non lo sposta.
const redirectUri = (env) => `${new URL(env.PUBLIC_URL).origin}/v1/auth/discord/callback`;

// ---------- State firmato ----------
// Lo state fa il giro da Discord e torna: porta la challenge, il dispositivo e una scadenza di 10 minuti, firmati
// con HMAC-SHA256 (variabile STATE_SECRET; se manca, il segreto del client Discord o di Google). Nessuna riga nel
// database. Lo stesso state serve anche all'accesso con Google (google.js).

async function stateKey(env) {
  const secret = `oauth-state:${env.STATE_SECRET || env.DISCORD_CLIENT_SECRET || env.GOOGLE_CLIENT_SECRET}`;
  return crypto.subtle.importKey('raw', encoder.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign', 'verify']);
}

export async function signState(env, payload) {
  const body = b64url(encoder.encode(JSON.stringify(payload)));
  const sig = await crypto.subtle.sign('HMAC', await stateKey(env), encoder.encode(body));
  return `${body}.${b64url(new Uint8Array(sig))}`;
}

export async function verifyState(env, state, now) {
  if (typeof state !== 'string' || state.length > 2048) return null;
  const [body, sig] = state.split('.');
  if (!body || !sig) return null;
  try {
    // verify confronta la firma a tempo costante.
    const ok = await crypto.subtle.verify('HMAC', await stateKey(env), unb64url(sig), encoder.encode(body));
    if (!ok) return null;
    const payload = JSON.parse(new TextDecoder().decode(unb64url(body)));
    return payload && typeof payload.e === 'number' && payload.e > now ? payload : null;
  } catch {
    return null;
  }
}

async function authorizeUrl(env, payload) {
  const url = new URL(AUTHORIZE_URL);
  url.searchParams.set('response_type', 'code');
  url.searchParams.set('client_id', env.DISCORD_CLIENT_ID);
  url.searchParams.set('scope', 'identify email');
  url.searchParams.set('redirect_uri', redirectUri(env));
  url.searchParams.set('state', await signState(env, payload));
  return url.href;
}

// GET /v1/auth/discord/start?challenge=&device=
export async function start(c) {
  requireConfigured(c.env);
  const challenge = checkChallenge(c.url.searchParams.get('challenge') || '');
  const device = optDevice(c.url.searchParams.get('device'));
  const port = returnPort(c.url.searchParams.get('return_port'));
  const location = await authorizeUrl(c.env, { c: challenge, d: device, ...(port && { p: port }), e: Date.now() + STATE_MS });
  return new Response(null, { status: 302, headers: { location, 'cache-control': 'no-store' } });
}

// ---------- Ritorno all'app sul Mac ----------
// L'app apre l'accesso nel browser predefinito e intanto ascolta su 127.0.0.1, su una porta scelta dal sistema, che
// passa qui come return_port. Alla fine il server riporta il browser lì (mai altrove: solo 127.0.0.1 e una porta),
// e l'app riceve il biglietto senza che il browser chieda «Aprire l'app?». Il biglietto vale solo con il segreto
// dell'app (challenge), quindi chi altro ascoltasse su quella porta non ne farebbe niente.
export function returnPort(value) {
  if (value == null || value === '') return null;
  const port = Number(value);
  if (!Number.isInteger(port) || port < 1024 || port > 65535) fail(400, 'invalid_return_port', 'return_port must be a port between 1024 and 65535.');
  return port;
}

/** Dove riportare il browser alla fine: il ricevitore dell'app con il biglietto, o con il motivo se non è andata. */
export function backToApp(port, fields) {
  const url = new URL(`http://127.0.0.1:${port}/callback`);
  for (const [k, v] of Object.entries(fields)) url.searchParams.set(k, v);
  return new Response(null, { status: 302, headers: { location: url.href, 'cache-control': 'no-store', 'referrer-policy': 'no-referrer' } });
}

export const checkChallenge = (value) => {
  if (typeof value !== 'string' || !CHALLENGE_RE.test(value)) fail(400, 'invalid_challenge', 'challenge must be the base64url SHA-256 of a verifier.');
  return value;
};

// POST /v1/me/discord/link/start { challenge }: lo stesso giro per chi è già entrato. Lo state porta il suo id e
// la challenge: il ritorno prepara il collegamento a questo account, che si chiude con /link/finish.
export async function linkStart(c) {
  requireConfigured(c.env);
  const body = await readJson(c.request);
  const challenge = checkChallenge(body.challenge);
  const port = returnPort(body.return_port);
  return json({ url: await authorizeUrl(c.env, { u: c.me.id, c: challenge, ...(port && { p: port }), e: Date.now() + STATE_MS }) });
}

// DELETE /v1/me/discord: si scollega solo se resta un altro modo per entrare (una password o Google).
export async function unlink(c) {
  if (!c.me.discord_id) return noContent();
  if (!c.me.password_hash && !c.me.google_sub) fail(409, 'last_sign_in_method', 'Discord is the only way into this account: set a password or connect Google first.');
  await c.db.prepare('UPDATE users SET discord_id = NULL, discord_username = NULL, show_discord = 0, updated_at = ?2 WHERE id = ?1').bind(c.me.id, Date.now()).run();
  return noContent();
}

// ---------- Discord ----------

// Scambia il codice e legge l'utente. Null se Discord rifiuta il codice; lancia se non risponde.
async function discordUser(env, code) {
  const res = await fetch(TOKEN_URL, {
    method: 'POST',
    headers: {
      'content-type': 'application/x-www-form-urlencoded',
      authorization: `Basic ${btoa(`${env.DISCORD_CLIENT_ID}:${env.DISCORD_CLIENT_SECRET}`)}`,
    },
    body: new URLSearchParams({ grant_type: 'authorization_code', code, redirect_uri: redirectUri(env) }),
  });
  if (res.status >= 500) throw new Error(`token ${res.status}`);
  if (!res.ok) return null;
  const token = await res.json();
  if (typeof token.access_token !== 'string') return null;
  const me = await fetch(USER_URL, { headers: { authorization: `Bearer ${token.access_token}` } });
  if (me.status >= 500) throw new Error(`utente ${me.status}`);
  if (!me.ok) return null;
  const user = await me.json();
  return typeof user?.id === 'string' && /^\d{1,32}$/.test(user.id) ? user : null;
}

// L'handle provvisorio di chi entra con Discord o con Google: casuale, mai ricavato dal nome o dall'email. L'app
// chiede subito di sceglierne uno (needs_handle_review) e quella prima scelta non conta fra i cambi; finché non lo
// sceglie nessuno lo trova cercandolo, perché non dice niente di lui.
export const placeholderHandle = () => `user_${auth.randomBase32(12)}`;

// Un handle libero a partire da un nome, secondo le regole degli handle.
export async function freeHandle(c, username, now) {
  let base = String(username || '').toLowerCase().replace(/[^a-z0-9_.]/g, '').replace(/\.{2,}/g, '.').replace(/^\.+|\.+$/g, '');
  if (base.length < 3) base = `user${base}`;
  base = base.slice(0, 24).replace(/\.+$/, '');
  const free = async (handle) => handleProblem(c.env, handle) === null && !(await handleTaken(c.db, handle, null, now));
  if (await free(base)) return base;
  for (let i = 0; i < 8; i++) {
    const candidate = `${base.slice(0, 19).replace(/\.+$/, '')}_${String(auth.newCode()).slice(0, 4)}`;
    if (await free(candidate)) return candidate;
  }
  return `user_${auth.randomBase32(12)}`;
}

// Il nome da mostrare: quello di Discord ripulito, o l'handle se non ne resta niente.
function displayNameFrom(d, handle) {
  const raw = String(d.global_name || d.username || '').replace(/[\u0000-\u001f\u007f]/g, '').trim();
  return [...raw].slice(0, 32).join('').trim() || handle;
}

export const languageOf = (request) => ((request.headers.get('accept-language') || '').trim().toLowerCase().startsWith('it') ? 'it' : 'en');

// L'account a cui porta questo accesso con Discord: quello già collegato; altrimenti quello con la stessa email,
// ma solo se Discord dice che l'email è verificata; altrimenti uno nuovo. Restituisce { user } o { problem }.
async function accountFor(c, d, now) {
  const username = String(d.username || '').slice(0, 64);
  const linked = await c.db.prepare('SELECT * FROM users WHERE discord_id = ?1').bind(d.id).first();
  if (linked) {
    if (linked.discord_username !== username) await c.db.prepare('UPDATE users SET discord_username = ?2 WHERE id = ?1').bind(linked.id, username).run();
    return { user: { ...linked, discord_username: username } };
  }

  // Un'email non verificata da Discord non dimostra niente: non apre l'account di nessuno e non si salva.
  const email = d.verified === true && typeof d.email === 'string' && d.email.includes('@') && d.email.length <= 254 ? d.email.trim().toLowerCase() : null;
  const statements = [];
  if (email) {
    const existing = await c.db.prepare('SELECT * FROM users WHERE email = ?1').bind(email).first();
    if (existing?.email_verified) {
      // Già collegato a un altro Discord: non si sovrascrive.
      if (existing.discord_id) return { problem: 'discord_conflict' };
      await c.db.prepare('UPDATE users SET discord_id = ?2, discord_username = ?3, updated_at = ?4 WHERE id = ?1').bind(existing.id, d.id, username, now).run();
      return { user: { ...existing, discord_id: d.id, discord_username: username } };
    }
    if (existing) {
      // Un account con questa email mai confermato: la password l'ha scelta qualcuno che non ha dimostrato di avere
      // la casella. Non si collega: si toglie, e l'email va a chi l'ha dimostrata adesso.
      statements.push(
        c.db.prepare('DELETE FROM email_codes WHERE user_id = ?1').bind(existing.id),
        c.db.prepare('DELETE FROM users WHERE id = ?1 AND email_verified = 0').bind(existing.id),
      );
    }
  }

  const handle = placeholderHandle();
  const user = {
    id: crypto.randomUUID(), email, email_verified: 1, password_hash: null, handle, display_name: displayNameFrom(d, handle),
    language: languageOf(c.request), discord_id: d.id, discord_username: username, needs_handle_review: 1, share_taste: 1, created_at: now,
  };
  // share_taste = 1: «Share my taste» accesa di base per gli account nuovi, come in src/accounts.js.
  statements.push(
    c.db
      .prepare(
        `INSERT INTO users (id, email, email_verified, password_hash, handle, display_name, name_key, language, discord_id, discord_username,
           needs_handle_review, share_taste, created_at, updated_at)
         VALUES (?1, ?2, 1, NULL, ?3, ?4, ?5, ?6, ?7, ?8, 1, 1, ?9, ?9)`,
      )
      .bind(user.id, email, handle, user.display_name, user.display_name.toLowerCase(), user.language, d.id, username, now),
    // Un account nato così è già confermato: conta fra i primi come gli altri.
    ...earlySupporterStatements(c.db, user.id, earlySupporters(c.env), now),
  );
  try {
    await c.db.batch(statements);
  } catch (err) {
    // Due ritorni insieme per lo stesso Discord: l'account l'ha creato l'altro.
    if (isUniqueError(err, 'users.discord_id')) {
      const again = await c.db.prepare('SELECT * FROM users WHERE discord_id = ?1').bind(d.id).first();
      if (again) return { user: again };
    }
    if (isUniqueError(err, 'users.handle') || isUniqueError(err, 'users.email')) return { problem: 'try_again' };
    throw err;
  }
  await applyPendingSupports(c.db, user.id, email, now);
  return { user };
}

// GET /v1/auth/discord/callback?code=&state=
export async function callback(c) {
  requireConfigured(c.env);
  const lang = languageOf(c.request);
  const now = Date.now();
  const state = await verifyState(c.env, c.url.searchParams.get('state'), now);
  if (!state) return page(c.env, lang, 400, 'invalid_state');
  // Con il ricevitore dell'app anche un accesso andato male torna lì: l'app smette di aspettare e dice perché.
  const fallito = (status, problem) => (state.p ? backToApp(state.p, { error: problem }) : page(c.env, lang, status, problem));
  const code = c.url.searchParams.get('code') || '';
  // Chi preme «Annulla» su Discord torna qui senza codice.
  if (!code || code.length > 512) return fallito(400, 'discord_denied');

  let d = null;
  try {
    d = await discordUser(c.env, code);
  } catch (err) {
    console.error('discord: non raggiungibile', String(err?.message || err));
    return fallito(502, 'discord_unavailable');
  }
  if (!d) return fallito(400, 'discord_denied');
  const scheme = appScheme(c.env);

  if (typeof state.c !== 'string' || !CHALLENGE_RE.test(state.c)) return page(c.env, lang, 400, 'invalid_state');

  // Collegamento chiesto da chi è già entrato: lo state porta il suo id. Qui non si collega niente: nasce solo un
  // biglietto con dentro chi ha cominciato e il Discord appena letto. Lo chiude l'app, con la sua sessione.
  if (state.u) {
    const owner = await c.db.prepare('SELECT id FROM users WHERE discord_id = ?1').bind(d.id).first();
    if (owner && owner.id !== state.u) return fallito(409, 'discord_taken');
    const ticket = `atk_${auth.randomBase32(32)}`;
    await c.db.batch([
      c.db.prepare('DELETE FROM auth_tickets WHERE expires_at <= ?1').bind(now),
      c.db
        .prepare(`INSERT INTO auth_tickets (hash, kind, user_id, challenge, discord_id, discord_username, expires_at) VALUES (?1, 'link', ?2, ?3, ?4, ?5, ?6)`)
        .bind(await auth.sha256Hex(ticket), state.u, state.c, d.id, String(d.username || '').slice(0, 64), now + TICKET_MS),
    ]);
    if (state.p) return backToApp(state.p, { ticket, link: 'discord' });
    return page(c.env, lang, 200, 'link_ready', `${scheme}://discord?ticket=${ticket}`);
  }

  const { user, problem } = await accountFor(c, d, now);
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
  return page(c.env, lang, 200, 'signed_in', `${scheme}://accesso?ticket=${ticket}`);
}

// Confronto a tempo costante di due testi.
function sameText(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

// Spende un biglietto e ne restituisce la riga, o null se non vale: mai visto, scaduto, di un altro tipo, o
// presentato con un segreto che non è quello della challenge. Si consuma nella stessa istruzione che lo legge,
// qualunque cosa succeda dopo: un biglietto ha un tentativo solo.
export async function spendTicket(db, ticket, verifier, kind, now) {
  const row = await db
    .prepare('DELETE FROM auth_tickets WHERE hash = ?1 RETURNING kind, user_id, challenge, device, discord_id, discord_username, google_sub, expires_at')
    .bind(await auth.sha256Hex(ticket))
    .first();
  if (!row || row.kind !== kind || row.expires_at <= now) return null;
  const challenge = b64url(new Uint8Array(await crypto.subtle.digest('SHA-256', encoder.encode(verifier))));
  return sameText(challenge, row.challenge) ? row : null;
}

// POST /v1/me/discord/link/finish { ticket, verifier }: chiude il collegamento. Vale solo se la sessione è
// dell'account che ha cominciato il giro e se il segreto è quello della challenge.
export async function linkFinish(c) {
  requireConfigured(c.env);
  const body = await readJson(c.request);
  // 400 e non 401: la sessione è buona, è il biglietto che non vale.
  const refused = () => fail(400, 'invalid_ticket', 'Missing, used or expired ticket.');
  const ticket = typeof body.ticket === 'string' ? body.ticket : '';
  const verifier = typeof body.verifier === 'string' ? body.verifier : '';
  if (!TICKET_RE.test(ticket) || !VERIFIER_RE.test(verifier)) refused();
  const now = Date.now();
  const row = await spendTicket(c.db, ticket, verifier, 'link', now);
  if (!row || row.user_id !== c.me.id || !row.discord_id) refused();

  const taken = () => fail(409, 'discord_taken', 'This Discord account is connected to another account.');
  const owner = await c.db.prepare('SELECT id FROM users WHERE discord_id = ?1').bind(row.discord_id).first();
  if (owner && owner.id !== c.me.id) taken();
  try {
    await c.db
      .prepare('UPDATE users SET discord_id = ?2, discord_username = ?3, updated_at = ?4 WHERE id = ?1')
      .bind(c.me.id, row.discord_id, row.discord_username, now)
      .run();
  } catch (err) {
    if (isUniqueError(err, 'users.discord_id')) taken();
    throw err;
  }
  return json({ discord: { username: row.discord_username ?? '' } });
}

// POST /v1/auth/exchange { ticket, verifier, device? }: il biglietto diventa una sessione, una volta sola, e solo
// per chi conosce il segreto di cui la challenge era lo SHA-256.
export async function exchange(c) {
  const body = await readJson(c.request);
  const refused = () => fail(401, 'invalid_ticket', 'Missing, used or expired ticket.');
  const ticket = typeof body.ticket === 'string' ? body.ticket : '';
  const verifier = typeof body.verifier === 'string' ? body.verifier : '';
  const device = body.device == null ? undefined : optDevice(body.device);
  if (!TICKET_RE.test(ticket) || !VERIFIER_RE.test(verifier)) refused();
  const now = Date.now();
  const row = await spendTicket(c.db, ticket, verifier, 'signin', now);
  if (!row) refused();
  const user = await c.db.prepare('SELECT * FROM users WHERE id = ?1 AND email_verified = 1').bind(row.user_id).first();
  if (!user) refused();
  const session = await newSession(c.db, user.id, device === undefined ? row.device : device);
  await c.db.batch(session.statements);
  return json({
    session_token: session.token,
    user: privateUser(user, now, await profileExtras(c.db, user, now)),
    needs_handle_review: Boolean(user.needs_handle_review),
  });
}

// ---------- La paginetta di ritorno ----------
// Niente da fuori: nessuna immagine, nessun carattere, nessuno script. Prova ad aprire l'app da sola e lascia un
// pulsante per farlo a mano. In italiano o in inglese secondo il browser.

const esc = (s) => String(s).replace(/[&<>"']/g, (ch) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[ch]);

const TEXTS = {
  en: {
    signed_in: ['You are in', (name) => `Go back to ${name} to continue.`],
    link_ready: ['Almost done', (name) => `Go back to ${name} to finish connecting your account.`],
    google_taken: ['Already connected elsewhere', () => 'This Google account is connected to another account.'],
    open: (name) => `Open ${name}`,
    invalid_state: ['This sign-in expired', (name) => `Start again from ${name}.`],
    discord_denied: ['Sign-in was not completed', (name) => `Discord did not confirm the sign-in. Start again from ${name}.`],
    discord_unavailable: ['Discord is not answering', () => 'Try again in a moment.'],
    discord_taken: ['Already connected elsewhere', () => 'This Discord account is connected to another account.'],
    discord_conflict: ['Email already in use', () => 'An account with this email is connected to a different Discord account. Sign in with your password.'],
    google_denied: ['Sign-in was not completed', (name) => `Google did not confirm the sign-in. Start again from ${name}.`],
    google_unavailable: ['Google is not answering', () => 'Try again in a moment.'],
    google_conflict: ['Email already in use', () => 'An account with this email is connected to a different Google account. Sign in with your password.'],
    try_again: ['Something went wrong', () => 'Try again in a moment.'],
  },
  it: {
    signed_in: ['Sei dentro', (name) => `Torna a ${name} per continuare.`],
    link_ready: ['Quasi fatto', (name) => `Torna a ${name} per finire di collegare l’account.`],
    google_taken: ['Già collegato altrove', () => 'Questo account Google è collegato a un altro account.'],
    open: (name) => `Apri ${name}`,
    invalid_state: ['Questo accesso è scaduto', (name) => `Ricomincia da ${name}.`],
    discord_denied: ['Accesso non completato', (name) => `Discord non ha confermato l’accesso. Ricomincia da ${name}.`],
    discord_unavailable: ['Discord non risponde', () => 'Riprova fra un momento.'],
    discord_taken: ['Già collegato altrove', () => 'Questo account Discord è collegato a un altro account.'],
    discord_conflict: ['Email già in uso', () => 'Un account con questa email è collegato a un altro Discord. Entra con la password.'],
    google_denied: ['Accesso non completato', (name) => `Google non ha confermato l’accesso. Ricomincia da ${name}.`],
    google_unavailable: ['Google non risponde', () => 'Riprova fra un momento.'],
    google_conflict: ['Email già in uso', () => 'Un account con questa email è collegato a un altro account Google. Entra con la password.'],
    try_again: ['Qualcosa è andato storto', () => 'Riprova fra un momento.'],
  },
};

export function page(env, lang, status, code, link = null) {
  const name = appName(env);
  const t = TEXTS[lang] ?? TEXTS.en;
  const [title, line] = t[code] ?? t.try_again;
  const font = "-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif";
  const html = `<!doctype html>
<html lang="${lang}" data-result="${esc(code)}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<meta name="robots" content="noindex">
${link ? `<meta http-equiv="refresh" content="0;url=${esc(link)}">\n` : ''}<title>${esc(title)}</title>
<style>
body { margin: 0; min-height: 100vh; display: flex; align-items: center; justify-content: center; font-family: ${font}; }
main { max-width: 360px; padding: 32px 24px; text-align: center; }
h1 { font-size: 22px; line-height: 28px; margin: 0 0 8px; }
p { font-size: 15px; line-height: 22px; margin: 0; opacity: 0.75; }
a { display: inline-block; margin-top: 24px; padding: 12px 20px; border-radius: 12px; border: 1px solid rgba(128, 128, 128, 0.45); font-size: 15px; font-weight: 600; color: inherit; text-decoration: none; }
</style>
</head>
<body>
<main>
<h1>${esc(title)}</h1>
<p>${esc(line(name))}</p>
${link ? `<a href="${esc(link)}">${esc(t.open(name))}</a>` : ''}
</main>
</body>
</html>`;
  return new Response(html, {
    status,
    headers: {
      'content-type': 'text/html; charset=utf-8',
      'cache-control': 'no-store',
      'referrer-policy': 'no-referrer',
      'x-content-type-options': 'nosniff',
      'content-security-policy': "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'",
    },
  });
}
