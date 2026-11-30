// Account: registrazione con codice per email, accesso, sessioni, password dimenticata, eliminazione.
// Un account si può usare solo dopo che l'indirizzo è stato confermato con un codice di 6 cifre.

import * as auth from './auth.js';
import { appName } from './brand.js';
import { codeEmail } from './emails.js';
import { clientIp, hit, waitFor } from './limits.js';
import { sendMail, mailReady } from './mail.js';
import {
  fail, json, noContent, notFound, readJson, countOrFail, tooManyRequests, checkText, checkChoice, optDevice,
  isUniqueError, charLength, EMAIL_RE, HOUR_MS, DAY_MS,
} from './http.js';
import { checkHandle, handleTaken, handleTakenError, HANDLE_RE, UNVERIFIED_HOLD_MS } from './handles.js';
import { privateUser, mediaKey } from './users.js';
import { deleteObjects } from './media.js';
import { roomStub } from './jams.js';
import { profileExtras, earlySupporterStatements, earlySupporters } from './badges.js';
import { applyPendingSupports } from './support.js';
import { wipeStatements } from './follows.js';
import { wipeRecapStatements } from './recaps.js';

export const LANGUAGES = ['en', 'it'];
const MIN_PASSWORD = 8;
const MAX_PASSWORD = 256;
const MAX_SESSIONS = 50;
const SESSION_TOUCH_MS = 5 * 60 * 1000;
// Una sessione ferma da 90 giorni scade; ogni uso sposta la scadenza.
export const SESSION_TTL_MS = 90 * DAY_MS;
// Errori di accesso prima del blocco di 15 minuti: sulla coppia account e rete, sull'account da reti diverse,
// da una stessa rete su account diversi.
const LOCK_AFTER = 5;
const ACCOUNT_LOCK_AFTER = 20;
const IP_LOCK_AFTER = 30;
const LOCK_MS = 15 * 60 * 1000;
// Codici di 6 cifre: validi 15 minuti, 5 tentativi per codice, uno nuovo al massimo ogni minuto e 8 al giorno per
// indirizzo. Quindi al massimo 40 tentativi al giorno su un account, e solo mentre c'è un codice attivo.
const CODE_TTL_MS = 15 * 60 * 1000;
const CODE_RESEND_MS = 60 * 1000;
const CODE_MAX_ATTEMPTS = 5;
const CODES_PER_ADDRESS_DAY = 8;
// Finestre fisse per rete (tabella rate_limits).
const SIGNUPS_PER_IP_DAY = 50;
const CODE_REQUESTS_PER_IP_HOUR = 10;
const CODE_TRIES_PER_IP_HOUR = 30;

// ---------- Codici per email ----------

// Modalità di prova in locale (DEV_RETURN_CODES = "1"): il codice torna nella risposta e si scrive nel registro,
// così l'app si prova senza un servizio di posta. Mai in nessun altro caso.
const devCodes = (env) => env.DEV_RETURN_CODES === '1';
const canDeliver = (env) => mailReady(env) || devCodes(env);

function emailUnavailable() {
  fail(503, 'email_unavailable', 'This server cannot send emails yet.');
}

// L'hash salvato lega il codice all'utente e allo scopo.
const codeHash = (purpose, userId, code) => auth.sha256Hex(`${purpose}:${userId}:${code}`);

// Crea (o rinnova) il codice dell'utente: { code }, oppure { wait } (millisecondi) se l'ultimo è di meno di un
// minuto fa o se l'indirizzo ha già avuto i suoi codici di oggi. Il conto del giorno è per indirizzo, non per
// account: sostituire un account mai verificato non lo azzera.
async function issueCode(db, purpose, user, now) {
  const last = await db.prepare('SELECT created_at FROM email_codes WHERE user_id = ?1 AND purpose = ?2').bind(user.id, purpose).first();
  if (last && now - last.created_at < CODE_RESEND_MS) return { wait: CODE_RESEND_MS - (now - last.created_at) };
  const budget = `codes:${await auth.sha256Hex(user.email)}`;
  if (!(await hit(db, budget, CODES_PER_ADDRESS_DAY, DAY_MS, now))) return { wait: await waitFor(db, budget, now) };
  const code = auth.newCode();
  await db
    .prepare(
      `INSERT INTO email_codes (user_id, purpose, code_hash, expires_at, attempts, created_at) VALUES (?1, ?2, ?3, ?4, 0, ?5)
       ON CONFLICT (user_id, purpose) DO UPDATE SET code_hash = ?3, expires_at = ?4, attempts = 0, created_at = ?5`,
    )
    .bind(user.id, purpose, await codeHash(purpose, user.id, code), now + CODE_TTL_MS, now)
    .run();
  return { code };
}

// Consuma un tentativo sul codice attivo dell'utente e dice se il codice è quello giusto. Il tentativo si conta
// nella stessa istruzione che controlla il limite: anche con richieste in parallelo restano 5 per codice.
async function tryCode(db, purpose, userId, code, now) {
  const row = await db
    .prepare(
      `UPDATE email_codes SET attempts = attempts + 1
       WHERE user_id = ?1 AND purpose = ?2 AND expires_at >= ?3 AND attempts < ?4 RETURNING code_hash`,
    )
    .bind(userId, purpose, now, CODE_MAX_ATTEMPTS)
    .first();
  return Boolean(row) && row.code_hash === (await codeHash(purpose, userId, code));
}

// Manda il codice (o, in prova, lo scrive solo nel registro). True se chi l'ha chiesto può riceverlo.
async function deliverCode(c, purpose, user, code) {
  if (devCodes(c.env)) console.log(`dev: codice ${purpose} per ${user.email}: ${code}`);
  if (!mailReady(c.env)) return devCodes(c.env);
  const res = await sendMail(c.env, user.email, codeEmail(purpose, code, user.language, appName(c.env)));
  if (!res?.ok) console.error('email: codice non partito', purpose, res?.status ?? 'nessun servizio');
  return Boolean(res?.ok) || devCodes(c.env);
}

const dropCode = (db, purpose, userId) => db.prepare('DELETE FROM email_codes WHERE user_id = ?1 AND purpose = ?2').bind(userId, purpose).run();

// ---------- Controlli ----------

function checkEmail(raw) {
  const email = typeof raw === 'string' ? raw.trim().toLowerCase() : '';
  if (!EMAIL_RE.test(email) || email.length > 254) fail(400, 'invalid_email', 'This email address is not valid.');
  return email;
}

function checkNewPassword(raw) {
  if (typeof raw !== 'string' || charLength(raw) < MIN_PASSWORD) fail(400, 'weak_password', `The password must be at least ${MIN_PASSWORD} characters.`);
  if (charLength(raw) > MAX_PASSWORD) fail(400, 'invalid_password', `The password is at most ${MAX_PASSWORD} characters.`);
  return raw;
}

export const checkDisplayName = (raw) => checkText(raw, 'display_name', 1, 32);
export const checkLanguage = (raw) => checkChoice(raw, 'language', LANGUAGES);

const wrongCode = () => fail(400, 'invalid_code', 'Wrong or expired code: ask for a new one.');

// ---------- Sessioni ----------

export async function authenticate(c) {
  const header = c.request.headers.get('authorization') || '';
  const token = /^Bearer\s+(\S+)\s*$/i.exec(header)?.[1] || '';
  let row = null;
  if (auth.SESSION_RE.test(token)) {
    const now = Date.now();
    row = await c.db
      .prepare(
        `SELECT u.*, s.id AS session_id, s.last_used_at AS session_used
         FROM sessions s JOIN users u ON u.id = s.user_id
         WHERE s.token_hash = ?1 AND s.expires_at > ?2 AND u.email_verified = 1`,
      )
      .bind(await auth.sha256Hex(token), now)
      .first();
    if (row && now - row.session_used > SESSION_TOUCH_MS) {
      c.waitUntil(
        c.db
          .prepare('UPDATE sessions SET last_used_at = ?2, expires_at = ?2 + ?3 WHERE id = ?1')
          .bind(row.session_id, now, SESSION_TTL_MS)
          .run()
          .catch(() => {}),
      );
    }
  }
  if (!row) fail(401, 'unauthorized', 'Missing, expired or invalid session token.');
  return row;
}

// Nuova sessione: token in chiaro (da restituire una sola volta) e istruzioni per il batch.
export async function newSession(db, userId, device) {
  const token = auth.newSessionToken();
  const now = Date.now();
  return {
    token,
    statements: [
      db
        .prepare(
          `INSERT INTO sessions (id, user_id, token_hash, device, created_at, last_used_at, expires_at)
           VALUES (?1, ?2, ?3, ?4, ?5, ?5, ?5 + ?6)`,
        )
        .bind(crypto.randomUUID(), userId, await auth.sha256Hex(token), device, now, SESSION_TTL_MS),
      db
        .prepare(
          `DELETE FROM sessions WHERE user_id = ?1 AND id NOT IN
             (SELECT id FROM sessions WHERE user_id = ?1 ORDER BY last_used_at DESC LIMIT ?2)`,
        )
        .bind(userId, MAX_SESSIONS),
    ],
  };
}

// ---------- Registrazione e verifica ----------

export async function signup(c) {
  const body = await readJson(c.request);
  const email = checkEmail(body.email);
  const password = checkNewPassword(body.password);
  const handle = checkHandle(c.env, body.handle);
  const displayName = body.display_name == null ? handle : checkDisplayName(body.display_name);
  const language = body.language == null ? 'en' : checkLanguage(body.language);
  if (!canDeliver(c.env)) emailUnavailable();

  const now = Date.now();
  // Account nuovi per rete al giorno: finché l'email non è verificata se ne potrebbero creare all'infinito.
  await countOrFail(c.db, `signup:${clientIp(c.request)}`, SIGNUPS_PER_IP_DAY, DAY_MS, now);

  // Chi ha già questa email o questo handle. Un account verificato, o uno in attesa da meno di 24 ore, li tiene;
  // uno mai verificato e più vecchio si toglie e lascia il posto.
  const { results: holders } = await c.db
    .prepare('SELECT id, email, email_verified, created_at FROM users WHERE email = ?1 OR handle = ?2')
    .bind(email, handle)
    .all();
  const holds = (holder) => holder.email_verified || now - holder.created_at < UNVERIFIED_HOLD_MS;
  if (holders.some((holder) => holder.email === email && holds(holder))) {
    fail(409, 'email_taken', 'An account with this email already exists: sign in.');
  }
  if (holders.some(holds)) handleTakenError();
  const stale = holders.map((holder) => holder.id);
  if (await handleTaken(c.db, handle, null, now)) handleTakenError();

  const user = {
    id: crypto.randomUUID(), email, email_verified: 0, handle, display_name: displayName, language,
    share_listening: 'friends', private_until: null, friend_requests: 'everyone', discoverable: 1, show_playlists: 1,
    share_taste: 1, created_at: now,
  };
  const statements = [];
  for (const id of stale) {
    statements.push(c.db.prepare('DELETE FROM email_codes WHERE user_id = ?1').bind(id));
    statements.push(c.db.prepare('DELETE FROM users WHERE id = ?1 AND email_verified = 0').bind(id));
  }
  // share_taste = 1: «Share my taste» è accesa di base per gli account nuovi (dal 30 novembre 2026); la colonna resta di
  // base 0, così gli account di prima restano come sono (src/taste.js).
  statements.push(
    c.db
      .prepare(
        `INSERT INTO users (id, email, email_verified, password_hash, handle, display_name, name_key, language, share_taste, created_at, updated_at)
         VALUES (?1, ?2, 0, ?3, ?4, ?5, ?6, ?7, 1, ?8, ?8)`,
      )
      .bind(user.id, email, await auth.hashPassword(password, auth.passwordIterations(c.env)), handle, displayName, displayName.toLowerCase(), language, now),
  );
  try {
    await c.db.batch(statements);
  } catch (err) {
    if (isUniqueError(err, 'users.email')) fail(409, 'email_taken', 'An account with this email already exists: sign in.');
    if (isUniqueError(err, 'users.handle')) handleTakenError();
    throw err;
  }

  // Senza codice l'account non servirebbe a nessuno e terrebbe email e handle per 24 ore: si toglie.
  const undo = () => c.db.batch([
    c.db.prepare('DELETE FROM email_codes WHERE user_id = ?1').bind(user.id),
    c.db.prepare('DELETE FROM users WHERE id = ?1').bind(user.id),
  ]);
  const { code, wait } = await issueCode(c.db, 'verify', user, now);
  if (!code) {
    await undo();
    tooManyRequests(wait);
  }
  if (!(await deliverCode(c, 'verify', user, code))) {
    await undo();
    fail(502, 'email_failed', 'The email could not be sent: try again shortly.');
  }
  return json({ pending: true, email, ...(devCodes(c.env) && { dev_code: code }) }, 202);
}

export async function verify(c) {
  const body = await readJson(c.request);
  const email = typeof body.email === 'string' ? body.email.trim().toLowerCase() : '';
  const code = typeof body.code === 'string' ? body.code.trim() : '';
  const device = optDevice(body.device);
  // I codici scritti male non consumano tentativi.
  if (!EMAIL_RE.test(email) || email.length > 254 || !/^\d{6}$/.test(code)) wrongCode();
  const now = Date.now();
  await countOrFail(c.db, `codetry:${clientIp(c.request)}`, CODE_TRIES_PER_IP_HOUR, HOUR_MS, now);
  const user = await c.db.prepare('SELECT * FROM users WHERE email = ?1').bind(email).first();
  if (!user || user.email_verified) wrongCode();
  if (!(await tryCode(c.db, 'verify', user.id, code, now))) wrongCode();

  const session = await newSession(c.db, user.id, device);
  await c.db.batch([
    c.db.prepare('UPDATE users SET email_verified = 1, updated_at = ?2 WHERE id = ?1').bind(user.id, now),
    c.db.prepare('DELETE FROM email_codes WHERE user_id = ?1').bind(user.id),
    ...session.statements,
    // I primi a confermare l'email ricevono il badge, nella stessa transazione che li conta.
    ...earlySupporterStatements(c.db, user.id, earlySupporters(c.env), now),
  ]);
  // Sostegni arrivati per questa email prima che avesse un account: ora sono suoi.
  await applyPendingSupports(c.db, user.id, user.email, now);
  return json({ session_token: session.token, user: privateUser({ ...user, email_verified: 1 }, now, await profileExtras(c.db, user, now)) });
}

// La risposta è sempre la stessa, che l'indirizzo abbia un account in attesa o no: non dice chi è registrato.
export async function resend(c) {
  const body = await readJson(c.request);
  const email = checkEmail(body.email);
  if (!canDeliver(c.env)) emailUnavailable();
  const now = Date.now();
  await countOrFail(c.db, `codereq:${clientIp(c.request)}`, CODE_REQUESTS_PER_IP_HOUR, HOUR_MS, now);
  const user = await c.db.prepare('SELECT id, email, email_verified, language FROM users WHERE email = ?1').bind(email).first();
  let sent = null;
  if (user && !user.email_verified) {
    const { code } = await issueCode(c.db, 'verify', user, now);
    if (code) {
      // Se l'email non parte il codice si toglie: così si può chiederne subito un altro.
      if (await deliverCode(c, 'verify', user, code)) sent = code;
      else await dropCode(c.db, 'verify', user.id);
    }
  }
  return json(devCodes(c.env) && sent ? { dev_code: sent } : {}, 202);
}

// ---------- Accesso ----------

// Millisecondi di blocco che restano alla più bloccata delle chiavi (0 = nessuna bloccata).
async function lockedFor(db, keys, now) {
  const row = await db
    .prepare('SELECT max(locked_until) AS until FROM login_attempts WHERE key IN (SELECT value FROM json_each(?1))')
    .bind(JSON.stringify([keys].flat()))
    .first();
  return row?.until > now ? row.until - now : 0;
}

function tooManyAttempts(ms) {
  const minutes = Math.max(1, Math.ceil(ms / 60000));
  fail(429, 'too_many_attempts', `Too many failed attempts: try again in ${minutes} ${minutes === 1 ? 'minute' : 'minutes'}.`);
}

// Conta un errore; al quinto (o a lockAfter) entro 15 minuti blocca la chiave per 15 minuti e azzera il conteggio.
// Una chiave già bloccata non si conta e non restituisce righe: è così che `claimAttempts` vede il blocco nella
// stessa istruzione che conta, anche con richieste in parallelo.
function failureStatements(db, key, now, lockAfter = LOCK_AFTER) {
  return [
    db
      .prepare(
        `INSERT INTO login_attempts (key, failures, locked_until, updated_at) VALUES (?1, 1, NULL, ?2)
         ON CONFLICT (key) DO UPDATE SET
           failures = CASE WHEN ?2 - login_attempts.updated_at < ?3 THEN login_attempts.failures + 1 ELSE 1 END,
           updated_at = ?2
         WHERE login_attempts.locked_until IS NULL OR login_attempts.locked_until <= ?2
         RETURNING failures`,
      )
      .bind(key, now, LOCK_MS),
    db
      .prepare('UPDATE login_attempts SET locked_until = ?2 + ?3, failures = 0 WHERE key = ?1 AND failures >= ?4')
      .bind(key, now, LOCK_MS, lockAfter),
  ];
}

// Prenota un tentativo di accesso prima di controllare la password, con istruzioni che contano e guardano il
// blocco insieme: tante richieste in parallelo non hanno tutte un controllo vero. In due passi: prima la coppia
// account e rete, poi (solo per chi l'ha passata) l'account e la rete. Così i tentativi che trovano già bloccata
// la coppia non contano contro l'account: una sola rete non blocca l'account per tutti.
// Restituisce false se una chiave era già bloccata: quel tentativo non va controllato.
async function claimAttempts(db, keys, now) {
  const counted = (result) => (result?.results ?? []).length > 0;
  const [pair] = await db.batch(failureStatements(db, keys.pair, now));
  if (!counted(pair)) return false;
  const wider = await db.batch([
    ...failureStatements(db, keys.account, now, ACCOUNT_LOCK_AFTER),
    ...failureStatements(db, keys.ip, now, IP_LOCK_AFTER),
  ]);
  return counted(wider[0]) && counted(wider[2]);
}

// Chiavi dei tentativi di accesso. Di quello che scrive chi prova a entrare (email o handle) resta solo lo
// SHA-256: nel database non entra mai testo scelto da chi non ha un account.
async function loginKeys(identifier, request) {
  const hash = await auth.sha256Hex(identifier);
  const ip = clientIp(request);
  return { pair: `login:${hash}:${ip}`, account: `login:${hash}`, ip: `ip:${ip}` };
}

// Le righe di login_attempts di un'email o di un handle: "login:<hash>" e "login:<hash>:<rete>" (";" viene subito dopo ":").
export async function clearLoginAttempts(db, identifier) {
  const prefix = `login:${await auth.sha256Hex(identifier)}`;
  return db.prepare('DELETE FROM login_attempts WHERE key >= ?1 AND key < ?2').bind(prefix, `${prefix};`);
}

export async function login(c) {
  const body = await readJson(c.request);
  if (typeof body.login !== 'string' || typeof body.password !== 'string') {
    fail(400, 'invalid_credentials', 'An email or handle and a password are required.');
  }
  const wrong = () => fail(401, 'invalid_credentials', 'Wrong email, handle or password.');
  const device = optDevice(body.device);
  // Con la chiocciola in mezzo è un'email, altrimenti un handle (anche scritto con @ davanti).
  let identifier = body.login.trim().toLowerCase();
  if (identifier.startsWith('@')) identifier = identifier.slice(1);
  const byEmail = identifier.includes('@');
  // Un testo che non è né un indirizzo né un handle non può avere un account: si rifiuta prima di leggere o scrivere.
  if (byEmail ? !EMAIL_RE.test(identifier) || identifier.length > 254 : !HANDLE_RE.test(identifier)) wrong();
  const keys = await loginKeys(identifier, c.request);
  const now = Date.now();

  const wait = await lockedFor(c.db, [keys.pair, keys.account, keys.ip], now);
  if (wait) tooManyAttempts(wait);
  // Il tentativo si conta adesso, come se fosse sbagliato: se va bene si toglie qui sotto.
  if (!(await claimAttempts(c.db, keys, now))) {
    tooManyAttempts((await lockedFor(c.db, [keys.pair, keys.account, keys.ip], now)) || LOCK_MS);
  }

  const user = await c.db.prepare(`SELECT * FROM users WHERE ${byEmail ? 'email' : 'handle'} = ?1`).bind(identifier).first();
  const ok = user && body.password.length <= 1024 ? await auth.verifyPassword(body.password, user.password_hash) : false;
  if (!ok) wrong();

  const statements = [
    c.db.prepare('DELETE FROM login_attempts WHERE key IN (?1, ?2)').bind(keys.pair, keys.account),
    // La rete conta gli errori su qualunque account: questo non lo era, si toglie il tentativo prenotato.
    c.db.prepare('UPDATE login_attempts SET failures = max(failures - 1, 0) WHERE key = ?1 AND (locked_until IS NULL OR locked_until <= ?2)').bind(keys.ip, now),
  ];

  // Password giusta ma indirizzo mai confermato: non si entra. Parte un codice nuovo, se l'ultimo ha più di un
  // minuto. L'email torna nella risposta perché chi è entrato con l'handle ne ha bisogno per mandare il codice.
  if (!user.email_verified) {
    await c.db.batch(statements);
    if (canDeliver(c.env)) {
      const { code } = await issueCode(c.db, 'verify', user, now);
      if (code && !(await deliverCode(c, 'verify', user, code))) await dropCode(c.db, 'verify', user.id);
    }
    fail(403, 'email_not_verified', 'Confirm your email address first: we sent you a code.', { email: user.email });
  }

  const session = await newSession(c.db, user.id, device);
  statements.push(...session.statements);
  // Hash fatto con meno iterazioni di quelle di oggi: si rifà ora che la password è qui, senza che l'utente se ne accorga.
  const iterations = auth.passwordIterations(c.env);
  if (auth.needsRehash(user.password_hash, iterations)) {
    statements.push(
      c.db
        .prepare('UPDATE users SET password_hash = ?2 WHERE id = ?1 AND password_hash = ?3')
        .bind(user.id, await auth.hashPassword(body.password, iterations), user.password_hash),
    );
  }
  await c.db.batch(statements);
  return json({ session_token: session.token, user: privateUser(user, now, await profileExtras(c.db, user, now)) });
}

export async function logout(c) {
  await c.db.prepare('DELETE FROM sessions WHERE id = ?1').bind(c.me.session_id).run();
  return noContent();
}

export async function listSessions(c) {
  const { results } = await c.db
    .prepare('SELECT id, device, created_at, last_used_at FROM sessions WHERE user_id = ?1 ORDER BY last_used_at DESC, id')
    .bind(c.me.id)
    .all();
  return json({ sessions: results.map((s) => ({ ...s, current: s.id === c.me.session_id })) });
}

export async function revokeSession(c, rawId) {
  const id = String(rawId || '').toLowerCase();
  const result = await c.db.prepare('DELETE FROM sessions WHERE id = ?1 AND user_id = ?2').bind(id, c.me.id).run();
  if (result.meta.changes === 0) notFound('Session not found.');
  return noContent();
}

// ---------- Password dimenticata ----------
// La risposta a "forgot" è sempre la stessa, che l'email abbia un account o no.

export async function forgotPassword(c) {
  const body = await readJson(c.request);
  const email = checkEmail(body.email);
  if (!canDeliver(c.env)) emailUnavailable();
  const now = Date.now();
  await countOrFail(c.db, `codereq:${clientIp(c.request)}`, CODE_REQUESTS_PER_IP_HOUR, HOUR_MS, now);
  const user = await c.db.prepare('SELECT id, email, language FROM users WHERE email = ?1').bind(email).first();
  let sent = null;
  if (user) {
    const { code } = await issueCode(c.db, 'reset', user, now);
    if (code) {
      if (await deliverCode(c, 'reset', user, code)) sent = code;
      else await dropCode(c.db, 'reset', user.id);
    }
  }
  return json(devCodes(c.env) && sent ? { dev_code: sent } : {}, 202);
}

export async function resetPassword(c) {
  const body = await readJson(c.request);
  const email = typeof body.email === 'string' ? body.email.trim().toLowerCase() : '';
  const code = typeof body.code === 'string' ? body.code.trim() : '';
  const password = checkNewPassword(body.password);
  if (!EMAIL_RE.test(email) || email.length > 254 || !/^\d{6}$/.test(code)) wrongCode();
  const now = Date.now();
  await countOrFail(c.db, `codetry:${clientIp(c.request)}`, CODE_TRIES_PER_IP_HOUR, HOUR_MS, now);
  const user = await c.db.prepare('SELECT id, handle, email_verified FROM users WHERE email = ?1').bind(email).first();
  if (!user) wrongCode();
  if (!(await tryCode(c.db, 'reset', user.id, code, now))) wrongCode();
  // Password nuova, codici consumati, tutte le sessioni chiuse: si rientra con la password nuova.
  // Il codice è arrivato a quell'indirizzo: da qui l'email dell'account è confermata.
  await c.db.batch([
    c.db
      .prepare('UPDATE users SET password_hash = ?2, email_verified = 1, updated_at = ?3 WHERE id = ?1')
      .bind(user.id, await auth.hashPassword(password, auth.passwordIterations(c.env)), now),
    c.db.prepare('DELETE FROM email_codes WHERE user_id = ?1').bind(user.id),
    c.db.prepare('DELETE FROM sessions WHERE user_id = ?1').bind(user.id),
    c.db.prepare('DELETE FROM jam_tickets WHERE user_id = ?1').bind(user.id),
    c.db.prepare('DELETE FROM login_attempts WHERE key = ?1').bind(`user:${user.id}`),
    await clearLoginAttempts(c.db, email),
    await clearLoginAttempts(c.db, user.handle),
    // Chi conferma l'email da qui conta fra i verificati come chi lo fa col codice di registrazione.
    ...(user.email_verified ? [] : earlySupporterStatements(c.db, user.id, earlySupporters(c.env), now)),
  ]);
  if (!user.email_verified) await applyPendingSupports(c.db, user.id, email, now);
  return noContent();
}

// ---------- Eliminazione dell'account ----------
// Serve la password. Va via tutto: righe, sessioni, immagini in R2, playlist sue, il suo posto nelle playlist e
// nelle stanze degli altri. Dei brani che aveva aggiunto alle playlist degli altri resta il brano, non il suo nome.

export async function deleteMe(c) {
  const body = await readJson(c.request);
  // Chi è entrato solo con Discord non ha una password: conferma scrivendo il proprio handle.
  if (!c.me.password_hash) {
    if (typeof body.handle !== 'string' || body.handle.trim().replace(/^@/, '').toLowerCase() !== c.me.handle) {
      fail(400, 'handle_required', 'This account has no password: send your handle to confirm the deletion.');
    }
    await wipeAccount(c, c.me);
    return noContent();
  }
  if (typeof body.password !== 'string' || !body.password) fail(400, 'password_required', 'The password is required to delete the account.');
  const key = `user:${c.me.id}`;
  const now = Date.now();
  const wait = await lockedFor(c.db, key, now);
  if (wait) tooManyAttempts(wait);
  const ok = body.password.length <= 1024 && (await auth.verifyPassword(body.password, c.me.password_hash));
  if (!ok) {
    await c.db.batch(failureStatements(c.db, key, now));
    fail(403, 'wrong_password', 'The password is wrong.');
  }
  await wipeAccount(c, c.me);
  return noContent();
}

export async function wipeAccount(c, user) {
  const id = user.id;
  const owned = '(SELECT id FROM playlists WHERE owner_id = ?1)';

  // Prima le stanze: quelle in cui è dentro e quelle di cui è l'ospite. Lo chiude fuori il Durable Object.
  const { results: rooms } = await c.db
    .prepare('SELECT code FROM jam_members WHERE user_id = ?1 UNION SELECT code FROM jams WHERE host_id = ?1')
    .bind(id)
    .all();
  for (const { code } of rooms) {
    try {
      await roomStub(c.env, code).fetch('https://room/purge', { method: 'POST', body: JSON.stringify({ user_id: id }) });
    } catch (err) {
      console.error('eliminazione: stanza non raggiungibile', code, String(err?.message || err));
    }
  }

  const { results: images } = await c.db.prepare('SELECT key FROM media WHERE user_id = ?1').bind(id).all();
  // Un account nato da Discord può non avere un'email: allora le righe legate all'email non esistono.
  const emailHash = user.email ? await auth.sha256Hex(user.email) : '-';
  const emailKeys = await clearLoginAttempts(c.db, user.email ?? `nessuna:${id}`);
  const handleKeys = await clearLoginAttempts(c.db, user.handle);
  await c.db.batch([
    // Chi seguiva chi, le reazioni e il registro delle playlist (src/follows.js): prima che le playlist spariscano.
    ...wipeStatements(c.db, id),
    c.db.prepare(`DELETE FROM playlist_items WHERE playlist_id IN ${owned}`).bind(id),
    c.db.prepare(`DELETE FROM playlist_collaborators WHERE user_id = ?1 OR playlist_id IN ${owned}`).bind(id),
    c.db.prepare('UPDATE playlists SET followers = max(followers - 1, 0) WHERE id IN (SELECT playlist_id FROM playlist_follows WHERE user_id = ?1)').bind(id),
    c.db.prepare(`DELETE FROM playlist_follows WHERE user_id = ?1 OR playlist_id IN ${owned}`).bind(id),
    c.db.prepare(`DELETE FROM notifications WHERE user_id = ?1 OR from_id = ?1 OR ref IN ${owned}`).bind(id),
    c.db.prepare('DELETE FROM playlists WHERE owner_id = ?1').bind(id),
    c.db.prepare('UPDATE playlist_items SET added_by = NULL WHERE added_by = ?1').bind(id),
    c.db.prepare('DELETE FROM library WHERE user_id = ?1').bind(id),
    c.db.prepare('DELETE FROM presence WHERE user_id = ?1').bind(id),
    // Tempo di ascolto, classifiche (anche quelle già chiuse) e badge.
    c.db.prepare('DELETE FROM user_stats WHERE user_id = ?1').bind(id),
    c.db.prepare('DELETE FROM listen_days WHERE user_id = ?1').bind(id),
    c.db.prepare('DELETE FROM listen_seasons WHERE user_id = ?1').bind(id),
    c.db.prepare('DELETE FROM user_badges WHERE user_id = ?1').bind(id),
    // «Year in music» condiviso e il momento dell'ultimo avviso agli amici (src/recaps.js).
    ...wipeRecapStatements(c.db, id),
    c.db.prepare('DELETE FROM profile_views WHERE user_id = ?1').bind(id),
    c.db.prepare('DELETE FROM auth_tickets WHERE user_id = ?1').bind(id),
    c.db.prepare('DELETE FROM pending_supports WHERE email_hash = ?1').bind(emailHash),
    c.db.prepare('DELETE FROM support_events WHERE email_hash = ?1').bind(emailHash),
    c.db
      .prepare(
        `UPDATE seasons SET results = (SELECT json_group_array(json(j.value)) FROM json_each(seasons.results) j WHERE json_extract(j.value, '$.user_id') != ?1)
         WHERE instr(results, ?1) > 0`,
      )
      .bind(id),
    c.db.prepare('DELETE FROM friends WHERE user_id = ?1 OR friend_id = ?1').bind(id),
    c.db.prepare('DELETE FROM friend_requests WHERE from_id = ?1 OR to_id = ?1').bind(id),
    c.db.prepare('DELETE FROM blocks WHERE user_id = ?1 OR blocked_id = ?1').bind(id),
    c.db.prepare('DELETE FROM media WHERE user_id = ?1').bind(id),
    c.db.prepare('DELETE FROM sessions WHERE user_id = ?1').bind(id),
    c.db.prepare('DELETE FROM email_codes WHERE user_id = ?1').bind(id),
    c.db.prepare('DELETE FROM handle_holds WHERE user_id = ?1').bind(id),
    c.db.prepare('DELETE FROM jam_tickets WHERE user_id = ?1').bind(id),
    c.db.prepare('DELETE FROM jam_members WHERE user_id = ?1').bind(id),
    c.db.prepare('DELETE FROM jams WHERE host_id = ?1').bind(id),
    c.db.prepare('DELETE FROM login_attempts WHERE key = ?1').bind(`user:${id}`),
    c.db.prepare('DELETE FROM rate_limits WHERE key IN (?1, ?2)').bind(`handle:${id}`, `codes:${emailHash}`),
    emailKeys,
    handleKeys,
    c.db.prepare('DELETE FROM users WHERE id = ?1').bind(id),
  ]);
  // Le immagini per ultime: se qualcosa sopra fallisce, le righe che le indicano ci sono ancora.
  const keys = images.map((row) => row.key);
  for (const extra of [mediaKey(user.avatar), mediaKey(user.banner), mediaKey(user.background)]) if (extra && !keys.includes(extra)) keys.push(extra);
  if (keys.length) await deleteObjects(c.env, keys);
}
