// Registrazione: account, codice per email, verifica, sessione. Il Worker vero in Miniflare; nessuna email esce davvero.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, from, freshIp, PASSWORD } from './worker.mjs';
import NAME from '../src/brand.js';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const signup = (body, ip = freshIp()) => w.call('POST', '/v1/auth/signup', { password: PASSWORD, ...body }, null, from(ip));
const verify = (email, code, ip = freshIp()) => w.call('POST', '/v1/auth/verify', { email, code }, null, from(ip));
const login = (who, password = PASSWORD, ip = freshIp()) => w.call('POST', '/v1/auth/login', { login: who, password }, null, from(ip));
const mailsTo = (email) => w.mails.filter((m) => m.to[0] === email);
const wrongOf = (code) => (code === '111111' ? '222222' : '111111');
// Fa passare il minuto di attesa fra un codice e l'altro.
const minuteLater = (email) => w.db
  .prepare('UPDATE email_codes SET created_at = created_at - 61000 WHERE user_id = (SELECT id FROM users WHERE email = ?1)')
  .bind(email)
  .run();

test('registrazione, codice per email, verifica, sessione', async () => {
  const email = 'anna@example.com';
  const res = await signup({ email: ' Anna@Example.com ', handle: '@Anna.Rossi', display_name: 'Anna Rossi', language: 'it' });
  assert.equal(res.status, 202, res.text);
  assert.deepEqual(res.body, { pending: true, email }, 'niente dev_code senza DEV_RETURN_CODES');

  const [mail] = mailsTo(email);
  assert.match(mail.subject, new RegExp(`^\\d{6} è il tuo codice per ${NAME}$`));
  assert.match(mail.text, /\d{6}/);
  assert.match(mail.html, /<html lang="it">/);
  assert.ok(mail.html.includes(w.codeFor(email)), 'il codice è anche nell’HTML');
  assert.equal(mail.from, 'Prova <noreply@example.com>');
  assert.doesNotMatch(mail.subject + mail.text + mail.html, /[\u2013\u2014]/, 'niente trattini lunghi');
  const stored = await w.db.prepare('SELECT code_hash FROM email_codes').first();
  assert.ok(!stored.code_hash.includes(w.codeFor(email)), 'nel database c’è solo l’hash');

  const done = await verify(email, w.codeFor(email));
  assert.equal(done.status, 200, done.text);
  assert.match(done.body.session_token, /^ses_[a-z2-7]{40}$/);
  assert.equal(done.body.user.handle, 'anna.rossi');
  assert.equal(done.body.user.display_name, 'Anna Rossi');
  assert.equal(done.body.user.email, email);
  assert.equal(done.body.user.email_verified, true);
  assert.equal(done.body.user.language, 'it');
  assert.deepEqual(done.body.user.privacy, {
    share_listening: 'friends', private_until: null, friend_requests: 'everyone', discoverable: true, show_playlists: true,
    // «Share my taste» accesa di base per gli account nuovi (dal 30 novembre 2026)
    leaderboard: true, show_views: true, show_discord: false, share_taste: true,
    follow_policy: 'everyone', show_follow_counts: true, song_reactions: 'friends', listen_along: 'friends', taste_audience: 'friends',
  });
  assert.ok(!('password_hash' in done.body.user));

  // Il token è salvato solo come SHA-256.
  const session = await w.db.prepare('SELECT token_hash FROM sessions').first();
  assert.match(session.token_hash, /^[0-9a-f]{64}$/);
  assert.ok(!session.token_hash.includes(done.body.session_token.slice(4)));

  const me = await w.call('GET', '/v1/me', null, done.body.session_token);
  assert.equal(me.status, 200);
  assert.equal(me.body.user.id, done.body.user.id);
  assert.equal(await w.db.prepare('SELECT count(*) AS n FROM email_codes').first().then((r) => r.n), 0, 'codice consumato');

  // Lo stesso codice non vale due volte, e un account già verificato non si verifica di nuovo.
  assert.equal((await verify(email, w.codeFor(email))).status, 400);
});

test('email in inglese di base, col nome del prodotto preso da brand.js', async () => {
  await signup({ email: 'english@example.com', handle: 'english' });
  const [mail] = mailsTo('english@example.com');
  assert.match(mail.subject, new RegExp(`^\\d{6} is your ${NAME} code$`));
  assert.match(mail.html, /<html lang="en">/);
  assert.match(mail.html, /color-scheme/);
  assert.ok(mail.text.includes(NAME));
});

test('campi sbagliati: email, password, lingua, nome', async () => {
  const cases = [
    [{ email: 'non-una-email', handle: 'valido1' }, 'invalid_email'],
    [{ email: 'a@example.com', handle: 'valido1', password: 'corta' }, 'weak_password'],
    [{ email: 'a@example.com', handle: 'valido1', password: 'x'.repeat(257) }, 'invalid_password'],
    [{ email: 'a@example.com', handle: 'valido1', language: 'fr' }, 'invalid_language'],
    [{ email: 'a@example.com', handle: 'valido1', display_name: '   ' }, 'invalid_display_name'],
    [{ email: 'a@example.com', handle: 'valido1', display_name: 'x'.repeat(33) }, 'invalid_display_name'],
    [{ email: 'a@example.com' }, 'invalid_handle'],
  ];
  for (const [body, error] of cases) {
    const res = await signup(body);
    assert.equal(res.status, 400, JSON.stringify(body));
    assert.equal(res.body.error, error);
    assert.equal(typeof res.body.message, 'string');
  }
  assert.equal((await signup({ email: 'b@example.com', handle: 'valido2', password: 'x'.repeat(256) })).status, 202, '256 caratteri passano');
});

test('codice sbagliato 5 volte: bruciato, non vale più nemmeno quello giusto', async () => {
  const email = 'tentativi@example.com';
  await signup({ email, handle: 'tentativi' });
  const code = w.codeFor(email);
  // I codici scritti male non consumano tentativi.
  for (const bad of ['12', 'abcdef', '', '1234567']) {
    const res = await verify(email, bad);
    assert.equal(res.status, 400);
    assert.equal(res.body.error, 'invalid_code');
  }
  for (let i = 0; i < 5; i++) assert.equal((await verify(email, wrongOf(code))).status, 400, `errore ${i + 1}`);
  const burned = await verify(email, code);
  assert.equal(burned.status, 400, 'dopo 5 errori il codice giusto non vale più');
  assert.equal(burned.body.error, 'invalid_code');

  // Un codice nuovo (dopo il minuto di attesa) funziona.
  await minuteLater(email);
  assert.equal((await w.call('POST', '/v1/auth/resend', { email }, null, from(freshIp()))).status, 202);
  assert.notEqual(w.codeFor(email), code);
  assert.equal((await verify(email, w.codeFor(email))).status, 200);
});

test('codice scaduto dopo 15 minuti', async () => {
  const email = 'scaduto@example.com';
  await signup({ email, handle: 'scaduto' });
  await w.db.prepare('UPDATE email_codes SET expires_at = ?1').bind(Date.now() - 1).run();
  assert.equal((await verify(email, w.codeFor(email))).status, 400);
});

test('resend: sempre 202, un codice al minuto, 8 al giorno per indirizzo', async () => {
  const email = 'ripeti@example.com';
  const resend = () => w.call('POST', '/v1/auth/resend', { email }, null, from(freshIp()));
  await signup({ email, handle: 'ripeti' });
  assert.equal(mailsTo(email).length, 1);

  // Subito dopo: risposta uguale, ma nessuna email nuova.
  const soon = await resend();
  assert.equal(soon.status, 202);
  assert.deepEqual(soon.body, {});
  assert.equal(mailsTo(email).length, 1, 'meno di un minuto: nessun codice nuovo');

  // Uno al minuto fino a 8 in tutto nel giorno (il primo è quello della registrazione).
  for (let i = 2; i <= 8; i++) {
    await minuteLater(email);
    assert.equal((await resend()).status, 202);
    assert.equal(mailsTo(email).length, i, `codice ${i}`);
  }
  await minuteLater(email);
  const over = await resend();
  assert.equal(over.status, 202, 'la risposta non cambia nemmeno oltre il tetto');
  assert.equal(mailsTo(email).length, 8, 'il nono non parte');

  // Un indirizzo senza account, o già verificato: stessa risposta, nessuna email.
  const before = w.mails.length;
  const unknown = await w.call('POST', '/v1/auth/resend', { email: 'nessuno@example.com' }, null, from(freshIp()));
  assert.equal(unknown.status, 202);
  assert.deepEqual(unknown.body, {});
  const anna = await w.account('verificata');
  const verified = await w.call('POST', '/v1/auth/resend', { email: anna.email }, null, from(freshIp()));
  assert.deepEqual(verified.body, {});
  assert.equal(w.mails.filter((m) => m.to[0] === 'nessuno@example.com').length, 0);
  assert.equal(w.mails.length, before + 1, 'solo l’email della registrazione di «verificata»');
});

test('accesso prima della verifica: rifiutato, e parte un codice nuovo', async () => {
  const email = 'presto@example.com';
  await signup({ email, handle: 'presto' });
  assert.equal(mailsTo(email).length, 1);

  // Password sbagliata: non dice che l'account è in attesa.
  const wrong = await login(email, 'password-sbagliata');
  assert.equal(wrong.status, 401);
  assert.equal(wrong.body.error, 'invalid_credentials');

  // Password giusta entro un minuto dal primo codice: rifiutato, ma nessuna email in più.
  const early = await login(email);
  assert.equal(early.status, 403);
  assert.equal(early.body.error, 'email_not_verified');
  assert.equal(early.body.email, email);
  assert.ok(!('session_token' in early.body));
  assert.equal(mailsTo(email).length, 1);

  // Passato il minuto, l'accesso (anche con l'handle) manda un codice fresco.
  await minuteLater(email);
  const first = w.codeFor(email);
  const later = await login('@presto');
  assert.equal(later.status, 403);
  assert.equal(later.body.email, email, 'chi entra con l’handle riceve l’email a cui è arrivato il codice');
  assert.equal(mailsTo(email).length, 2);
  assert.notEqual(w.codeFor(email), first);
  assert.equal(await w.db.prepare('SELECT count(*) AS n FROM sessions s JOIN users u ON u.id = s.user_id WHERE u.email = ?1').bind(email).first().then((r) => r.n), 0);

  const done = await verify(email, w.codeFor(email));
  assert.equal(done.status, 200);
  const ok = await login(email);
  assert.equal(ok.status, 200);
  assert.equal(ok.body.user.handle, 'presto');
});

test('email o handle già presi; un account mai verificato li tiene solo 24 ore', async () => {
  const anna = await w.account('titolare');
  const taken = await signup({ email: anna.email, handle: 'altro.handle' });
  assert.equal(taken.status, 409);
  assert.equal(taken.body.error, 'email_taken');
  const handleTaken = await signup({ email: 'nuova@example.com', handle: 'Titolare' });
  assert.equal(handleTaken.status, 409);
  assert.equal(handleTaken.body.error, 'handle_taken');

  // In attesa da meno di 24 ore: tiene sia l'email sia l'handle.
  await signup({ email: 'attesa@example.com', handle: 'in.attesa' });
  assert.equal((await signup({ email: 'attesa@example.com', handle: 'diverso' })).body.error, 'email_taken');
  assert.equal((await signup({ email: 'diversa@example.com', handle: 'in.attesa' })).body.error, 'handle_taken');

  // Dopo 24 ore senza verifica chi chiede la stessa email lo sostituisce: account nuovo, password nuova.
  const old = await w.db.prepare('SELECT id FROM users WHERE email = ?1').bind('attesa@example.com').first();
  const oldCode = w.codeFor('attesa@example.com');
  await w.db.prepare('UPDATE users SET created_at = created_at - ?2 WHERE id = ?1').bind(old.id, 25 * 3_600_000).run();
  const replaced = await signup({ email: 'attesa@example.com', handle: 'subentrata', password: 'un’altra-password' });
  assert.equal(replaced.status, 202, replaced.text);
  assert.equal(await w.db.prepare('SELECT 1 AS x FROM users WHERE id = ?1').bind(old.id).first(), null, 'il vecchio account non c’è più');
  assert.equal(await w.db.prepare('SELECT 1 AS x FROM email_codes WHERE user_id = ?1').bind(old.id).first(), null);
  const newCode = w.codeFor('attesa@example.com');
  if (newCode !== oldCode) assert.equal((await verify('attesa@example.com', oldCode)).status, 400, 'il codice del vecchio account non vale');
  const done = await verify('attesa@example.com', newCode);
  assert.equal(done.status, 200, done.text);
  assert.equal(done.body.user.handle, 'subentrata');
  assert.equal((await login('attesa@example.com', 'un’altra-password')).status, 200);
  assert.equal((await login('attesa@example.com', PASSWORD)).status, 401, 'la password del primo non vale');

  // E lo stesso per l'handle: «in.attesa» è tornato libero con l'account sostituito.
  assert.equal((await signup({ email: 'terza@example.com', handle: 'in.attesa' })).status, 202);
  const stale = await w.db.prepare('SELECT id FROM users WHERE handle = ?1').bind('in.attesa').first();
  await w.db.prepare('UPDATE users SET created_at = created_at - ?2 WHERE id = ?1').bind(stale.id, 25 * 3_600_000).run();
  assert.equal((await signup({ email: 'quarta@example.com', handle: 'in.attesa' })).status, 202, 'handle di un account mai verificato da più di 24 ore');
  assert.equal(await w.db.prepare('SELECT 1 AS x FROM users WHERE id = ?1').bind(stale.id).first(), null);
});

test('un account verificato non si sostituisce mai, nemmeno dopo anni', async () => {
  const anna = await w.account('storica');
  await w.db.prepare('UPDATE users SET created_at = 1 WHERE id = ?1').bind(anna.id).run();
  assert.equal((await signup({ email: anna.email, handle: 'nuovo.nome' })).status, 409);
  assert.equal((await signup({ email: 'fresca@example.com', handle: 'storica' })).status, 409);
});

test('senza servizio di posta la registrazione non crea nulla', async () => {
  const off = await startWorker({ bindings: { RESEND_API_KEY: undefined } });
  try {
    const res = await off.call('POST', '/v1/auth/signup', { email: 'x@example.com', password: PASSWORD, handle: 'senza.posta' });
    assert.equal(res.status, 503);
    assert.equal(res.body.error, 'email_unavailable');
    assert.equal((await off.db.prepare('SELECT count(*) AS n FROM users').first()).n, 0);
    assert.equal((await off.call('POST', '/v1/auth/resend', { email: 'x@example.com' })).status, 503);
    assert.equal((await off.call('POST', '/v1/auth/password/forgot', { email: 'x@example.com' })).status, 503);
  } finally {
    await off.dispose();
  }
});

test('se l’email non parte l’account non resta a metà', async () => {
  const broken = await startWorker({ outbound: async (request) => (new URL(request.url).hostname === 'api.resend.com' ? new Response('no', { status: 500 }) : null) });
  try {
    const res = await broken.call('POST', '/v1/auth/signup', { email: 'x@example.com', password: PASSWORD, handle: 'a.meta' });
    assert.equal(res.status, 502);
    assert.equal(res.body.error, 'email_failed');
    assert.equal((await broken.db.prepare('SELECT count(*) AS n FROM users').first()).n, 0);
    assert.equal((await broken.db.prepare('SELECT count(*) AS n FROM email_codes').first()).n, 0);
  } finally {
    await broken.dispose();
  }
});
