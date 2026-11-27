// Da dove partono le email: il binding EMAIL di Cloudflare se c'è, Resend come riserva, altrimenti niente.
// E le email coi codici: oggetto, testo e HTML nelle due lingue, col nome del prodotto preso da brand.js.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { sendMail, mailReady, parseAddress } from '../src/mail.js';
import { codeEmail } from '../src/emails.js';
import NAME, { appName, appScheme } from '../src/brand.js';

const message = { subject: 'Ciao', html: '<p>Ciao</p>', text: 'Ciao' };
const FROM = 'Prova <noreply@example.com>';

function fakeFetch(calls, status = 200) {
  return async (url, init) => {
    calls.push({ url, body: JSON.parse(init.body), headers: init.headers });
    return new Response('{"id":"re_1"}', { status });
  };
}
async function withFetch(fake, run) {
  const original = globalThis.fetch;
  globalThis.fetch = fake;
  try {
    return await run();
  } finally {
    globalThis.fetch = original;
  }
}

test('parseAddress: nome e indirizzo, o solo indirizzo', () => {
  assert.deepEqual(parseAddress(FROM), { name: 'Prova', email: 'noreply@example.com' });
  assert.deepEqual(parseAddress('noreply@example.com'), { email: 'noreply@example.com' });
});

test('mailReady: serve un mittente e uno dei due servizi', () => {
  assert.equal(mailReady({}), false);
  assert.equal(mailReady({ RESEND_API_KEY: 'k' }), false, 'senza MAIL_FROM no');
  assert.equal(mailReady({ MAIL_FROM: FROM }), false, 'senza servizio no');
  assert.equal(mailReady({ MAIL_FROM: FROM, RESEND_API_KEY: 'k' }), true);
  assert.equal(mailReady({ MAIL_FROM: FROM, EMAIL: { send() {} } }), true);
});

test('col binding parte da Cloudflare, con mittente e risposta', async () => {
  const sent = [];
  const env = { MAIL_FROM: FROM, MAIL_REPLY_TO: 'aiuto@example.com', EMAIL: { send: async (m) => { sent.push(m); return { messageId: 'cf_1' }; } }, RESEND_API_KEY: 'k' };
  const calls = [];
  const res = await withFetch(fakeFetch(calls), () => sendMail(env, 'a@b.it', message, 'chiave'));
  assert.equal(res.ok, true);
  assert.equal(calls.length, 0, 'Resend non si usa');
  assert.equal(sent[0].to, 'a@b.it');
  assert.deepEqual(sent[0].from, { name: 'Prova', email: 'noreply@example.com' });
  assert.equal(sent[0].replyTo, 'aiuto@example.com');
  assert.deepEqual([sent[0].subject, sent[0].text, sent[0].html], ['Ciao', 'Ciao', '<p>Ciao</p>']);
});

test('senza binding parte da Resend, col mittente di MAIL_FROM', async () => {
  const calls = [];
  const res = await withFetch(fakeFetch(calls), () => sendMail({ MAIL_FROM: FROM, RESEND_API_KEY: 'chiave-segreta' }, 'a@b.it', message, 'idem'));
  assert.equal(res.ok, true);
  assert.equal(calls[0].url, 'https://api.resend.com/emails');
  assert.equal(calls[0].headers.authorization, 'Bearer chiave-segreta');
  assert.equal(calls[0].headers['idempotency-key'], 'idem');
  assert.deepEqual(calls[0].body, { from: FROM, to: ['a@b.it'], ...message });
});

test('tetto del giorno di Cloudflare: si passa a Resend', async () => {
  const env = { MAIL_FROM: FROM, EMAIL: { send: async () => { throw Object.assign(new Error('limite'), { code: 'E_DAILY_LIMIT_EXCEEDED' }); } }, RESEND_API_KEY: 'k' };
  const calls = [];
  const res = await withFetch(fakeFetch(calls), () => sendMail(env, 'a@b.it', message));
  assert.equal(res.ok, true);
  assert.equal(calls.length, 1);
});

test('senza Resend un rifiuto di Cloudflare diventa uno stato; un errore che non dipende dal servizio non va a Resend', async () => {
  const limit = { MAIL_FROM: FROM, EMAIL: { send: async () => { throw Object.assign(new Error('x'), { code: 'E_RATE_LIMIT_EXCEEDED' }); } } };
  assert.equal((await sendMail(limit, 'a@b.it', message)).status, 429);
  const wrong = { MAIL_FROM: FROM, EMAIL: { send: async () => { throw Object.assign(new Error('x'), { code: 'E_VALIDATION_ERROR' }); } }, RESEND_API_KEY: 'k' };
  const calls = [];
  const res = await withFetch(fakeFetch(calls), () => sendMail(wrong, 'a@b.it', message));
  assert.equal(res.ok, false);
  assert.equal(res.status, 400);
  assert.equal(calls.length, 0);
});

test('senza servizio, o senza mittente, non parte niente', async () => {
  assert.equal(await sendMail({}, 'a@b.it', message), null);
  assert.equal(await sendMail({ MAIL_FROM: FROM }, 'a@b.it', message), null);
  const calls = [];
  assert.equal(await withFetch(fakeFetch(calls), () => sendMail({ RESEND_API_KEY: 'k' }, 'a@b.it', message)), null);
  assert.equal(calls.length, 0);
});

test('il nome del prodotto: quello di brand.js, o la variabile APP_NAME', () => {
  assert.equal(appName({}), NAME);
  assert.equal(appName({ APP_NAME: '  Altro Nome ' }), 'Altro Nome');
  assert.equal(appName({ APP_NAME: '' }), NAME);
  assert.equal(appScheme({}), NAME.toLowerCase());
  assert.equal(appScheme({ APP_SCHEME: 'Mio-Schema' }), 'mio-schema');
});

test('email coi codici: oggetto che comincia col codice, testo e HTML, in italiano e in inglese', () => {
  for (const [purpose, lang, subject, word] of [
    ['verify', 'en', `123456 is your ${NAME} code`, 'confirm your email address'],
    ['reset', 'en', `123456 is your ${NAME} code`, 'new'],
    ['verify', 'it', `123456 è il tuo codice per ${NAME}`, 'confermare il tuo indirizzo email'],
    ['reset', 'it', `123456 è il tuo codice per ${NAME}`, 'nuova password'],
  ]) {
    const mail = codeEmail(purpose, '123456', lang, NAME);
    assert.equal(mail.subject, subject);
    assert.ok(mail.text.includes('123456') && mail.text.includes(word), mail.text);
    assert.ok(mail.text.includes(lang === 'it' ? '15 minuti' : '15 minutes'));
    assert.match(mail.html, new RegExp(`<html lang="${lang}">`));
    assert.match(mail.html, />123456</, 'il codice da solo, grande');
    assert.match(mail.html, /name="color-scheme" content="light dark"/, 'in chiaro e in scuro');
    assert.match(mail.html, /-apple-system/, 'caratteri di sistema');
    assert.doesNotMatch(mail.html, /https?:\/\/|<img|<script|<link|@font-face/, 'niente da fuori');
    assert.doesNotMatch(mail.html, /background(-color)?:|[^-]color:\s*#/, 'nessun colore imposto');
    assert.doesNotMatch(mail.subject + mail.text + mail.html, /[\u2013\u2014]/, 'niente trattini lunghi');
  }
  // Una lingua che non c'è vale inglese; il nome è quello che arriva, scritto senza rompere l'HTML.
  assert.equal(codeEmail('verify', '000000', 'fr', NAME).subject, `000000 is your ${NAME} code`);
  const odd = codeEmail('verify', '000000', 'en', 'Rock & <Roll>');
  assert.equal(odd.subject, '000000 is your Rock & <Roll> code');
  assert.ok(odd.html.includes('Rock &amp; &lt;Roll&gt;'));
  assert.ok(!odd.html.includes('<Roll>'));
});
