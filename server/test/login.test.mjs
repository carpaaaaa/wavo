// Accesso, sessioni e tentativi falliti: blocco di 15 minuti per account e rete, per account da tante reti e per
// rete su tanti account. Nel database non resta mai in chiaro quello che scrive chi non è entrato.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, from, freshIp, PASSWORD } from './worker.mjs';
import { clientIp } from '../src/limits.js';
import { hashPassword, verifyPassword, needsRehash, passwordIterations, newCode, newRoomCode, ROOM_CODE_RE } from '../src/auth.js';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const login = (who, password, ip, device) => w.call('POST', '/v1/auth/login', { login: who, password, device }, null, from(ip));
const attempts = async () => (await w.db.prepare('SELECT * FROM login_attempts ORDER BY key').all()).results;

test('si entra con l’email o con l’handle, maiuscole comprese', async () => {
  const anna = await w.account('anna');
  for (const who of [anna.email, anna.email.toUpperCase(), 'anna', '@Anna', '  anna  ']) {
    const res = await login(who, PASSWORD, freshIp(), 'Mac di prova');
    assert.equal(res.status, 200, who);
    assert.match(res.body.session_token, /^ses_[a-z2-7]{40}$/);
    assert.equal(res.body.user.id, anna.id);
  }
  const wrong = await login('anna', 'password-sbagliata', freshIp());
  assert.equal(wrong.status, 401);
  assert.equal(wrong.body.error, 'invalid_credentials');
  assert.equal((await w.call('POST', '/v1/auth/login', { login: 'anna' }, null, from(freshIp()))).status, 400);
});

test('sessioni: elenco dei dispositivi, revoca di una, uscita', async () => {
  const anna = await w.account('dispositivi');
  const second = (await login('dispositivi', PASSWORD, freshIp(), 'Telefono')).body.session_token;
  const list = await w.call('GET', '/v1/auth/sessions', null, anna.token);
  assert.equal(list.status, 200);
  assert.equal(list.body.sessions.length, 2);
  assert.deepEqual(list.body.sessions.map((s) => s.device).sort(), ['Telefono', 'Test']);
  assert.equal(list.body.sessions.filter((s) => s.current).length, 1);
  assert.ok(!JSON.stringify(list.body).includes('token'), 'nessun token nell’elenco');

  const other = list.body.sessions.find((s) => !s.current);
  assert.equal((await w.call('DELETE', `/v1/auth/sessions/${other.id}`, null, anna.token)).status, 204);
  assert.equal((await w.call('GET', '/v1/me', null, second)).status, 401, 'la sessione revocata non vale più');
  assert.equal((await w.call('DELETE', `/v1/auth/sessions/${other.id}`, null, anna.token)).status, 404);

  // La sessione di un altro non si tocca.
  const bruno = await w.account('estraneo');
  const mine = (await w.call('GET', '/v1/auth/sessions', null, anna.token)).body.sessions[0].id;
  assert.equal((await w.call('DELETE', `/v1/auth/sessions/${mine}`, null, bruno.token)).status, 404);

  assert.equal((await w.call('POST', '/v1/auth/logout', null, anna.token)).status, 204);
  const out = await w.call('GET', '/v1/me', null, anna.token);
  assert.equal(out.status, 401);
  assert.equal(out.body.error, 'unauthorized');
});

test('token mancante, malformato o scaduto: 401', async () => {
  const anna = await w.account('scadenza');
  for (const token of [null, 'ses_troppo_corto', `ses_${'a'.repeat(40)}`, 'Bearer']) {
    assert.equal((await w.call('GET', '/v1/me', null, token)).status, 401);
  }
  // Ferma da 90 giorni: scaduta.
  await w.db.prepare('UPDATE sessions SET expires_at = ?2 WHERE user_id = ?1').bind(anna.id, Date.now() - 1).run();
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).status, 401);
});

test('una sessione usata sposta la sua scadenza di 90 giorni', async () => {
  const anna = await w.account('rinnovo');
  const old = Date.now() - 10 * 60_000;
  await w.db.prepare('UPDATE sessions SET last_used_at = ?2, expires_at = ?3 WHERE user_id = ?1').bind(anna.id, old, Date.now() + 60_000).run();
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).status, 200);
  const row = await w.db.prepare('SELECT last_used_at, expires_at FROM sessions WHERE user_id = ?1').bind(anna.id).first();
  assert.ok(row.last_used_at > old);
  assert.ok(row.expires_at - row.last_used_at === 90 * 86_400_000);
});

test('rete del client: IPv4 intero, IPv6 solo il /64, senza intestazione un secchio solo', () => {
  const ip = (value) => clientIp(new Request('https://x.test', { headers: value == null ? {} : { 'cf-connecting-ip': value } }));
  assert.equal(ip('203.0.113.7'), '203.0.113.7');
  assert.equal(ip('2001:db8:1:2:aaaa:bbbb:cccc:dddd'), '2001:db8:1:2::/64');
  assert.equal(ip('2001:db8:1:2::1'), '2001:db8:1:2::/64', 'stessa rete di sopra');
  assert.equal(ip('::ffff:203.0.113.7'), '203.0.113.7', 'IPv4 scritto come IPv6');
  assert.equal(ip(null), '-');
  assert.equal(ip('non un indirizzo'), '-');
});

test('testo che non è né email né handle: 401 senza scrivere nulla', async () => {
  const before = await attempts();
  for (const who of [`${'a'.repeat(200_000)}@example.com`, 'due@@example.com', 'con spazi', 'x.', '', 'handle..doppio']) {
    const res = await login(who, 'qualcosa-di-lungo', '203.0.113.50');
    assert.equal(res.status, 401, who.slice(0, 30));
    assert.equal(res.body.error, 'invalid_credentials');
  }
  assert.deepEqual(await attempts(), before, 'nessuna riga in login_attempts');
});

test('account sconosciuto: si conta, ma nel database resta solo l’hash', async () => {
  const res = await login('Sconosciuta@Example.com', 'qualcosa-di-lungo', '203.0.113.51');
  assert.equal(res.status, 401);
  const rows = (await attempts()).filter((r) => r.key.includes('203.0.113.51') || /^login:[0-9a-f]{64}$/.test(r.key));
  assert.ok(rows.some((r) => r.key === 'ip:203.0.113.51'));
  assert.ok(rows.some((r) => /^login:[0-9a-f]{64}:203\.0\.113\.51$/.test(r.key)));
  assert.ok(!JSON.stringify(await attempts()).toLowerCase().includes('sconosciuta'), 'l’email non è in chiaro');
});

test('5 errori da una rete: quella rete aspetta 15 minuti, il proprietario entra dalla sua', async () => {
  const anna = await w.account('vittima');
  for (let i = 0; i < 5; i++) assert.equal((await login(anna.email, `sbagliata-${i}`, '203.0.113.60')).status, 401);
  const blocked = await login(anna.email, PASSWORD, '203.0.113.60');
  assert.equal(blocked.status, 429, 'bloccata anche con la password giusta');
  assert.equal(blocked.body.error, 'too_many_attempts');
  assert.match(blocked.body.message, /try again in 15 minutes/);
  // I tentativi bloccati non scrivono: il conteggio resta fermo.
  const before = await attempts();
  await login(anna.email, 'ancora', '203.0.113.60');
  assert.deepEqual(await attempts(), before);

  assert.equal((await login(anna.email, PASSWORD, '198.51.100.220')).status, 200, 'da un’altra rete l’account non è bloccato');
  // Passati i 15 minuti si riparte.
  await w.db.prepare("UPDATE login_attempts SET locked_until = 1, updated_at = 1 WHERE key LIKE '%203.0.113.60'").run();
  assert.equal((await login(anna.email, PASSWORD, '203.0.113.60')).status, 200);
});

test('il blocco vale per l’identificativo usato: 5 errori sull’handle non bloccano chi entra con l’email da un’altra rete', async () => {
  const anna = await w.account('doppia');
  for (let i = 0; i < 5; i++) assert.equal((await login('doppia', 'sbagliata', '203.0.113.61')).status, 401);
  assert.equal((await login('doppia', PASSWORD, '203.0.113.61')).status, 429);
  assert.equal((await login(anna.email, PASSWORD, '198.51.100.221')).status, 200);
});

test('20 errori sullo stesso account da reti diverse: si blocca per tutti', async () => {
  const anna = await w.account('distribuita');
  for (let i = 0; i < 20; i++) {
    assert.equal((await login(anna.email, 'sbagliata', `192.0.2.${10 + Math.floor(i / 4)}`)).status, 401, `tentativo ${i + 1}`);
  }
  const res = await login(anna.email, PASSWORD, '198.51.100.222');
  assert.equal(res.status, 429);
  assert.equal(res.body.error, 'too_many_attempts');
});

test('30 errori da una rete su account diversi: la rete si blocca anche su quelli nuovi', async () => {
  for (let i = 0; i < 30; i++) {
    assert.equal((await login(`elenco-${i}@example.com`, 'sbagliata', '203.0.113.70')).status, 401, `tentativo ${i + 1}`);
  }
  assert.equal((await login('mai-provata@example.com', 'sbagliata', '203.0.113.70')).status, 429);
  const count = (await attempts()).length;
  await login('altra-ancora@example.com', 'sbagliata', '203.0.113.70');
  assert.equal((await attempts()).length, count, 'da bloccata non scrive più righe');
});

test('accesso riuscito: azzera gli errori di quell’account, e non lascia errori contati sulla rete', async () => {
  const anna = await w.account('riuscito');
  for (let i = 0; i < 4; i++) await login(anna.email, 'sbagliata', '203.0.113.80');
  assert.equal((await login(anna.email, PASSWORD, '203.0.113.80')).status, 200);
  const keys = (await attempts()).map((r) => r.key).filter((k) => k.endsWith('203.0.113.80'));
  assert.deepEqual(keys, ['ip:203.0.113.80']);
  for (let i = 0; i < 4; i++) assert.equal((await login(anna.email, 'sbagliata', '203.0.113.80')).status, 401);
  assert.equal((await login(anna.email, PASSWORD, '203.0.113.80')).status, 200, 'il conteggio era ripartito da zero');

  for (let i = 0; i < 40; i++) assert.equal((await login(anna.email, PASSWORD, '203.0.113.81')).status, 200);
  const row = await w.db.prepare('SELECT failures, locked_until FROM login_attempts WHERE key = ?1').bind('ip:203.0.113.81').first();
  assert.ok(!row || (row.failures === 0 && !row.locked_until), JSON.stringify(row));
});

test('errori in parallelo dalla stessa rete: al massimo cinque hanno un controllo vero', async () => {
  const anna = await w.account('parallelo');
  const answers = await Promise.all(Array.from({ length: 40 }, (_, i) => login(anna.email, `sbagliata-${i}`, '203.0.113.90')));
  const checked = answers.filter((r) => r.status === 401).length;
  const refused = answers.filter((r) => r.status === 429).length;
  assert.equal(checked + refused, 40);
  assert.ok(checked >= 1 && checked <= 5, `controlli veri: ${checked}`);
  assert.equal((await login(anna.email, PASSWORD, '198.51.100.223')).status, 200, 'il blocco è della rete che ha sbagliato');
});

test('password: formato PBKDF2 con sale, verifica, hash da rifare quando le iterazioni salgono', async () => {
  const hash = await hashPassword('una password', 20_000);
  assert.match(hash, /^pbkdf2\$20000\$[A-Za-z0-9+/=]+\$[A-Za-z0-9+/=]+$/);
  assert.notEqual(hash, await hashPassword('una password', 20_000), 'sale diverso a ogni hash');
  assert.equal(await verifyPassword('una password', hash), true);
  assert.equal(await verifyPassword('un’altra', hash), false);
  assert.equal(await verifyPassword('una password', 'formato-sconosciuto'), false);
  assert.equal(needsRehash(hash, 20_000), false);
  assert.equal(needsRehash(hash, 50_000), true);
  assert.equal(passwordIterations({}), 20_000);
  assert.equal(passwordIterations({ PBKDF2_ITERATIONS: '50000' }), 50_000);
  assert.equal(passwordIterations({ PBKDF2_ITERATIONS: '10' }), 20_000, 'mai meno di 20.000');
  assert.equal(passwordIterations({ PBKDF2_ITERATIONS: '9000000' }), 100_000, 'mai più di quante ne accetta il Worker');
});

test('nel database la password è un hash PBKDF2, mai il testo', async () => {
  const anna = await w.account('segreta');
  const row = await w.db.prepare('SELECT password_hash FROM users WHERE id = ?1').bind(anna.id).first();
  assert.match(row.password_hash, /^pbkdf2\$20000\$/);
  assert.ok(!row.password_hash.includes(PASSWORD));
});

test('codici casuali: 6 cifre, e stanze di 6 caratteri senza quelli che si confondono', () => {
  for (let i = 0; i < 200; i++) {
    assert.match(newCode(), /^\d{6}$/);
    const code = newRoomCode();
    assert.match(code, ROOM_CODE_RE);
    assert.doesNotMatch(code, /[01ILO]/);
  }
});
