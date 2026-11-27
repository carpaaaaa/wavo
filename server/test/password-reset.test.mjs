// Password dimenticata: codice per email, password nuova, tutte le sessioni chiuse.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, from, freshIp, PASSWORD } from './worker.mjs';
import NAME from '../src/brand.js';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const forgot = (email, ip = freshIp()) => w.call('POST', '/v1/auth/password/forgot', { email }, null, from(ip));
const reset = (email, code, password, ip = freshIp()) => w.call('POST', '/v1/auth/password/reset', { email, code, password }, null, from(ip));
const login = (who, password, ip = freshIp()) => w.call('POST', '/v1/auth/login', { login: who, password }, null, from(ip));
const mailsTo = (email) => w.mails.filter((m) => m.to[0] === email);

test('codice per email, password nuova, e ogni sessione si chiude', async () => {
  const anna = await w.account('smemorata', { language: 'it' });
  const second = (await login(anna.email, PASSWORD)).body.session_token;
  const before = mailsTo(anna.email).length;

  const asked = await forgot(anna.email);
  assert.equal(asked.status, 202);
  assert.deepEqual(asked.body, {});
  const mail = mailsTo(anna.email).at(-1);
  assert.equal(mailsTo(anna.email).length, before + 1);
  assert.match(mail.subject, new RegExp(`^\\d{6} è il tuo codice per ${NAME}$`));
  assert.match(mail.text, /nuova password/);
  const code = w.codeFor(anna.email);

  assert.equal((await reset(anna.email, code, 'corta')).body.error, 'weak_password');
  const done = await reset(anna.email, code, 'password-nuova-di-zecca');
  assert.equal(done.status, 204);

  // Tutte le sessioni di prima sono chiuse, quella di chi ha chiesto il codice compresa.
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).status, 401);
  assert.equal((await w.call('GET', '/v1/me', null, second)).status, 401);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM sessions WHERE user_id = ?1').bind(anna.id).first()).n, 0);

  assert.equal((await login(anna.email, PASSWORD)).status, 401, 'la vecchia password non vale più');
  assert.equal((await login(anna.email, 'password-nuova-di-zecca')).status, 200);
  assert.equal((await reset(anna.email, code, 'un-altro-tentativo')).status, 400, 'il codice è consumato');
});

test('risposta uguale per chi non ha un account; codice sbagliato 5 volte e si brucia', async () => {
  const unknown = await forgot('mai-vista@example.com');
  assert.equal(unknown.status, 202);
  assert.deepEqual(unknown.body, {});
  assert.equal(mailsTo('mai-vista@example.com').length, 0);

  const anna = await w.account('insistente');
  await forgot(anna.email);
  const code = w.codeFor(anna.email);
  const wrong = code === '111111' ? '222222' : '111111';
  for (let i = 0; i < 5; i++) {
    const res = await reset(anna.email, wrong, 'password-nuova-di-zecca');
    assert.equal(res.status, 400);
    assert.equal(res.body.error, 'invalid_code');
  }
  assert.equal((await reset(anna.email, code, 'password-nuova-di-zecca')).status, 400, 'bruciato');
  assert.equal((await login(anna.email, PASSWORD)).status, 200, 'la password è rimasta quella di prima');
  assert.equal((await reset('mai-vista@example.com', '123456', 'password-nuova-di-zecca')).status, 400);
});

test('un codice al minuto anche qui, e il codice di verifica non vale per la password', async () => {
  const anna = await w.account('precisa');
  await forgot(anna.email);
  const count = mailsTo(anna.email).length;
  assert.equal((await forgot(anna.email)).status, 202);
  assert.equal(mailsTo(anna.email).length, count, 'entro un minuto non ne parte un altro');

  // Un account in attesa di verifica ha un codice «verify»: non apre il cambio di password.
  const email = 'in-attesa@example.com';
  await w.call('POST', '/v1/auth/signup', { email, password: PASSWORD, handle: 'attesa.reset' }, null, from(freshIp()));
  const verifyCode = w.codeFor(email);
  assert.equal((await reset(email, verifyCode, 'password-nuova-di-zecca')).status, 400);
});

test('il recupero conferma anche l’indirizzo: chi non aveva verificato entra con la password nuova', async () => {
  const email = 'recupera@example.com';
  await w.call('POST', '/v1/auth/signup', { email, password: PASSWORD, handle: 'recupera' }, null, from(freshIp()));
  await forgot(email);
  assert.equal((await reset(email, w.codeFor(email), 'password-nuova-di-zecca')).status, 204);
  const res = await login(email, 'password-nuova-di-zecca');
  assert.equal(res.status, 200);
  assert.equal(res.body.user.email_verified, true);
});

test('il blocco per troppi errori di accesso si toglie con la password nuova', async () => {
  const anna = await w.account('bloccata');
  for (let i = 0; i < 5; i++) await login(anna.email, 'sbagliata', '203.0.113.150');
  assert.equal((await login(anna.email, PASSWORD, '203.0.113.150')).status, 429);
  await forgot(anna.email);
  await reset(anna.email, w.codeFor(anna.email), 'password-nuova-di-zecca');
  assert.equal((await login(anna.email, 'password-nuova-di-zecca', '203.0.113.150')).status, 200);
});
