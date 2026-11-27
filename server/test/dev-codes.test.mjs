// Modalità di prova in locale: con DEV_RETURN_CODES = "1" il codice torna nella risposta (e basta quello, senza un
// servizio di posta). In ogni altro caso il codice non esce mai da una risposta.
import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, from, freshIp, PASSWORD } from './worker.mjs';

const workers = [];
const start = async (options) => {
  const w = await startWorker(options);
  workers.push(w);
  return w;
};
after(async () => { for (const w of workers) await w.dispose(); });

const post = (w, path, body) => w.call('POST', path, body, null, from(freshIp()));
const hasCode = (res) => 'dev_code' in (res.body ?? {}) || /\b\d{6}\b/.test(res.text);

test('con DEV_RETURN_CODES=1 e nessun servizio di posta: il codice è nella risposta e il giro si chiude', async () => {
  const w = await start({ bindings: { DEV_RETURN_CODES: '1', RESEND_API_KEY: undefined, MAIL_FROM: undefined } });
  const email = 'locale@example.com';
  const signup = await post(w, '/v1/auth/signup', { email, password: PASSWORD, handle: 'locale' });
  assert.equal(signup.status, 202, signup.text);
  assert.match(signup.body.dev_code, /^\d{6}$/);
  assert.equal(w.mails.length, 0, 'nessuna email parte');

  const verified = await post(w, '/v1/auth/verify', { email, code: signup.body.dev_code });
  assert.equal(verified.status, 200);

  const forgot = await post(w, '/v1/auth/password/forgot', { email });
  assert.equal(forgot.status, 202);
  assert.match(forgot.body.dev_code, /^\d{6}$/);
  assert.equal((await post(w, '/v1/auth/password/reset', { email, code: forgot.body.dev_code, password: 'password-nuova-di-zecca' })).status, 204);

  // Resend: il codice torna solo se ne è nato davvero uno (un account in attesa, passato il minuto).
  const second = 'seconda@example.com';
  await post(w, '/v1/auth/signup', { email: second, password: PASSWORD, handle: 'seconda' });
  assert.deepEqual((await post(w, '/v1/auth/resend', { email: second })).body, {}, 'entro un minuto: nessun codice nuovo');
  await w.db.prepare('UPDATE email_codes SET created_at = created_at - 61000').run();
  const resent = await post(w, '/v1/auth/resend', { email: second });
  assert.match(resent.body.dev_code, /^\d{6}$/);
  assert.equal((await post(w, '/v1/auth/verify', { email: second, code: resent.body.dev_code })).status, 200);
  assert.deepEqual((await post(w, '/v1/auth/resend', { email: 'nessuno@example.com' })).body, {});
});

test('senza la variabile il codice non esce mai da una risposta', async () => {
  for (const value of [undefined, '0', 'true', 'yes', ' 1']) {
    const w = await start({ bindings: { DEV_RETURN_CODES: value } });
    const email = 'vera@example.com';
    const signup = await post(w, '/v1/auth/signup', { email, password: PASSWORD, handle: 'vera' });
    assert.equal(signup.status, 202);
    assert.equal(hasCode(signup), false, `signup con DEV_RETURN_CODES=${value}`);
    assert.deepEqual(signup.body, { pending: true, email });

    await w.db.prepare('UPDATE email_codes SET created_at = created_at - 61000').run();
    const resent = await post(w, '/v1/auth/resend', { email });
    assert.deepEqual(resent.body, {});
    assert.equal(hasCode(resent), false);

    // L'accesso prima della verifica manda un codice ma non lo restituisce.
    await w.db.prepare('UPDATE email_codes SET created_at = created_at - 61000').run();
    const early = await post(w, '/v1/auth/login', { login: email, password: PASSWORD });
    assert.equal(early.status, 403);
    assert.equal(hasCode(early), false);

    assert.equal((await post(w, '/v1/auth/verify', { email, code: w.codeFor(email) })).status, 200, 'il codice arriva solo per email');
    const forgot = await post(w, '/v1/auth/password/forgot', { email });
    assert.deepEqual(forgot.body, {});
    assert.equal(hasCode(forgot), false);
    assert.ok(w.mails.length >= 3);
  }
});

test('con la variabile e il servizio di posta insieme: l’email parte e il codice è lo stesso', async () => {
  const w = await start({ bindings: { DEV_RETURN_CODES: '1' } });
  const email = 'entrambi@example.com';
  const signup = await post(w, '/v1/auth/signup', { email, password: PASSWORD, handle: 'entrambi' });
  assert.equal(signup.body.dev_code, w.codeFor(email));
});
