// Lavori periodici senza cron: le pulizie partono con una richiesta, al massimo una volta l'ora in tutto.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { startWorker, from, freshIp, PASSWORD } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const has = async (sql, ...values) => Boolean(await w.db.prepare(sql).bind(...values).first());

test('nessun cron nella configurazione e nessun handler scheduled nel Worker', async () => {
  const config = await readFile(new URL('../wrangler.jsonc', import.meta.url), 'utf8');
  const withoutComments = config.replace(/^\s*\/\/.*$/gm, '');
  assert.doesNotMatch(withoutComments, /"triggers"|"crons"/);
  const index = await readFile(new URL('../src/index.js', import.meta.url), 'utf8');
  assert.doesNotMatch(index, /scheduled\s*\(/);
});

test('le pulizie tolgono quello che è scaduto e lasciano il resto', async () => {
  const anna = await w.account('pulita');
  const now = Date.now();
  const DAY = 86_400_000;
  await w.db.batch([
    w.db.prepare("INSERT INTO login_attempts (key, failures, locked_until, updated_at) VALUES ('login:vecchia', 3, NULL, ?1)").bind(now - 25 * 3_600_000),
    w.db.prepare("INSERT INTO login_attempts (key, failures, locked_until, updated_at) VALUES ('login:recente', 1, NULL, ?1)").bind(now - 60_000),
    w.db.prepare("INSERT INTO rate_limits (key, count, reset_at) VALUES ('finita', 5, ?1)").bind(now - 1),
    w.db.prepare("INSERT INTO rate_limits (key, count, reset_at) VALUES ('in.corso', 5, ?1)").bind(now + 60_000),
    w.db.prepare("INSERT INTO email_codes (user_id, purpose, code_hash, expires_at, attempts, created_at) VALUES ('u1', 'verify', 'h', ?1, 0, 1)").bind(now - 1000),
    w.db.prepare("INSERT INTO email_codes (user_id, purpose, code_hash, expires_at, attempts, created_at) VALUES ('u2', 'verify', 'h', ?1, 0, 1)").bind(now + 60_000),
    w.db.prepare("INSERT INTO sessions (id, user_id, token_hash, created_at, last_used_at, expires_at) VALUES ('scaduta', ?1, 'hash-1', 1, 1, ?2)").bind(anna.id, now - 1),
    w.db.prepare("INSERT INTO jam_tickets (hash, code, user_id, expires_at) VALUES ('t-scaduto', 'ABCDEF', ?1, ?2)").bind(anna.id, now - 1),
    w.db.prepare("INSERT INTO auth_tickets (hash, user_id, challenge, expires_at) VALUES ('a-scaduto', ?1, 'c', ?2)").bind(anna.id, now - 1),
    w.db.prepare("INSERT INTO handle_holds (handle, user_id, until) VALUES ('lasciato.da.tempo', ?1, ?2)").bind(anna.id, now - 1),
    w.db.prepare("INSERT INTO handle_holds (handle, user_id, until) VALUES ('lasciato.ieri', ?1, ?2)").bind(anna.id, now + 13 * DAY),
    w.db.prepare("INSERT INTO library (user_id, kind, key, data, added_at, updated_at, removed) VALUES (?1, 'track', 'tolta.da.tanto', '{}', 1, ?2, 1)").bind(anna.id, now - 91 * DAY),
    w.db.prepare("INSERT INTO library (user_id, kind, key, data, added_at, updated_at, removed) VALUES (?1, 'track', 'tolta.da.poco', '{}', 1, ?2, 1)").bind(anna.id, now - 89 * DAY),
    w.db.prepare("UPDATE users SET status = ?2, private_until = ?3 WHERE id = ?1").bind(anna.id, JSON.stringify({ text: 'scaduto', expires_at: now - 1000 }), now - 1000),
  ]);
  // Due registrazioni mai confermate: una di otto giorni fa, una di ieri.
  for (const [email, handle, age] of [['otto.giorni@example.com', 'otto.giorni', 8], ['ieri@example.com', 'solo.ieri', 1]]) {
    await w.call('POST', '/v1/auth/signup', { email, password: PASSWORD, handle }, null, from(freshIp()));
    await w.db.prepare('UPDATE users SET created_at = ?2 WHERE email = ?1').bind(email, now - age * DAY).run();
  }

  await w.cleanup(anna.token);

  assert.equal(await has("SELECT 1 FROM login_attempts WHERE key = 'login:vecchia'"), false);
  assert.equal(await has("SELECT 1 FROM login_attempts WHERE key = 'login:recente'"), true);
  assert.equal(await has("SELECT 1 FROM rate_limits WHERE key = 'finita'"), false);
  assert.equal(await has("SELECT 1 FROM rate_limits WHERE key = 'in.corso'"), true);
  assert.equal(await has("SELECT 1 FROM email_codes WHERE user_id = 'u1'"), false);
  assert.equal(await has("SELECT 1 FROM email_codes WHERE user_id = 'u2'"), true);
  assert.equal(await has("SELECT 1 FROM sessions WHERE id = 'scaduta'"), false);
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).status, 200, 'la sessione viva resta');
  assert.equal(await has("SELECT 1 FROM jam_tickets WHERE hash = 't-scaduto'"), false);
  assert.equal(await has("SELECT 1 FROM auth_tickets WHERE hash = 'a-scaduto'"), false);
  assert.equal(await has("SELECT 1 FROM handle_holds WHERE handle = 'lasciato.da.tempo'"), false);
  assert.equal(await has("SELECT 1 FROM handle_holds WHERE handle = 'lasciato.ieri'"), true);
  assert.equal(await has("SELECT 1 FROM library WHERE key = 'tolta.da.tanto'"), false);
  assert.equal(await has("SELECT 1 FROM library WHERE key = 'tolta.da.poco'"), true);
  const row = await w.db.prepare('SELECT status, private_until FROM users WHERE id = ?1').bind(anna.id).first();
  assert.deepEqual(row, { status: null, private_until: null }, 'lo stato scaduto e la sessione privata finita non restano nemmeno nel database');
  assert.equal(await has("SELECT 1 FROM users WHERE email = 'otto.giorni@example.com'"), false, 'mai confermato da più di 7 giorni');
  assert.equal(await has("SELECT 1 FROM users WHERE email = 'ieri@example.com'"), true);
  assert.equal(await has('SELECT 1 FROM users WHERE id = ?1', anna.id), true, 'un account confermato non si tocca');
});

test('una volta l’ora in tutto: una richiesta le fa partire, le altre dentro l’ora no', async () => {
  const anna = await w.account('una.volta');
  await w.cleanup(anna.token);
  const window = await w.db.prepare("SELECT count, reset_at FROM rate_limits WHERE key = 'maintenance:cleanup'").first();
  assert.equal(window.count, 1);
  assert.ok(window.reset_at > Date.now() + 59 * 60_000 && window.reset_at <= Date.now() + 60 * 60_000);

  // Qualcosa che scade adesso resta lì: le pulizie sono già passate in quest'ora.
  await w.db.prepare("INSERT INTO rate_limits (key, count, reset_at) VALUES ('scaduta.dopo', 1, ?1)").bind(Date.now() - 1).run();
  for (const path of ['/v1/me', '/v1/me/stats', '/v1/leaderboard', '/v1/seasons', '/v1/users/una.volta']) {
    assert.equal((await w.call('GET', path, null, anna.token)).status, 200);
  }
  assert.equal(await has("SELECT 1 FROM rate_limits WHERE key = 'scaduta.dopo'"), true);
  assert.equal((await w.db.prepare("SELECT count FROM rate_limits WHERE key = 'maintenance:cleanup'").first()).count, 1);

  // Passata l'ora, la prima richiesta le fa ripartire.
  await w.db.prepare("UPDATE rate_limits SET reset_at = ?1 WHERE key = 'maintenance:cleanup'").bind(Date.now() - 1).run();
  await w.call('GET', '/v1/me/stats', null, anna.token);
  assert.equal(await has("SELECT 1 FROM rate_limits WHERE key = 'scaduta.dopo'"), false);
});
