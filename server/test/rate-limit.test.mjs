// Limitatore dei Worker sulle rotte: per account, per rete e più stretto sulle rotte di accesso. Qui con soglie
// piccole (in wrangler.jsonc sono 600, 1200 e 60 al minuto); senza binding non limita. E le intestazioni CORS.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { startWorker, from } from './worker.mjs';

let limited;
let free;
before(async () => {
  limited = await startWorker({ ratelimits: { RL_USER: { limit: 6 }, RL_AUTH: { limit: 3 }, RL_IP: { limit: 40 } } });
  free = await startWorker();
});
after(async () => {
  await limited?.dispose();
  await free?.dispose();
});

// Un account pronto senza passare dalle rotte di accesso (che qui hanno un limite di 3 al minuto per rete).
let made = 0;
async function account(worker, handle) {
  made += 1;
  const id = `00000000-0000-4000-8000-${String(made).padStart(12, '0')}`;
  const token = `ses_${'abcdefghijklmnopqrstuvwxyz234567'[made].repeat(40)}`;
  const hash = Buffer.from(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(token))).toString('hex');
  await worker.db.batch([
    worker.db
      .prepare('INSERT INTO users (id, email, email_verified, password_hash, handle, display_name, name_key, created_at, updated_at) VALUES (?1, ?2, 1, ?3, ?4, ?4, ?4, 1, 1)')
      .bind(id, `${handle}@example.com`, 'x', handle),
    worker.db
      .prepare('INSERT INTO sessions (id, user_id, token_hash, created_at, last_used_at, expires_at) VALUES (?1, ?2, ?3, ?4, ?4, ?5)')
      .bind(`s-${made}`, id, hash, Date.now(), Date.now() + 86_400_000),
  ]);
  return token;
}

test('i tre limitatori sono nella configurazione con i numeri riservati al progetto', async () => {
  const config = await readFile(new URL('../wrangler.jsonc', import.meta.url), 'utf8');
  for (const [name, id] of [['RL_AUTH', '6001'], ['RL_USER', '6002'], ['RL_IP', '6003']]) {
    assert.match(config, new RegExp(`"name": "${name}", "namespace_id": "${id}"`));
  }
});

test('per account: oltre la soglia 429 con Retry-After, e gli altri account non ne risentono', async () => {
  const a = await account(limited, 'limitato');
  const b = await account(limited, 'tranquillo');
  const net = from('203.0.113.10');
  for (let i = 0; i < 6; i++) assert.equal((await limited.call('GET', '/v1/friends', null, a, net)).status, 200, `richiesta ${i + 1}`);
  const over = await limited.call('GET', '/v1/friends', null, a, net);
  assert.equal(over.status, 429);
  assert.deepEqual(over.body, { error: 'rate_limited', message: 'Too many requests: try again shortly.' });
  assert.equal(over.headers.get('retry-after'), '60');
  assert.equal(over.headers.get('access-control-allow-origin'), '*', 'anche un 429 si legge da un’altra origine');
  assert.equal((await limited.call('GET', '/v1/playlists', null, a, net)).status, 429, 'vale per tutte le rotte dell’account');
  assert.equal((await limited.call('POST', '/v1/auth/logout', null, a, net)).status, 429, 'anche l’uscita conta sull’account');
  assert.equal((await limited.call('GET', '/v1/friends', null, b, from('203.0.113.11'))).status, 200);
});

test('rotte di accesso: più strette, per rete; le altre reti e le altre rotte non contano', async () => {
  const net = from('203.0.113.20');
  const body = { login: 'nessuno@example.com', password: 'password-sbagliata' };
  for (let i = 0; i < 3; i++) assert.equal((await limited.call('POST', '/v1/auth/login', body, null, net)).status, 401);
  const over = await limited.call('POST', '/v1/auth/login', body, null, net);
  assert.equal(over.status, 429);
  assert.equal(over.body.error, 'rate_limited');
  for (const [method, path] of [
    ['POST', '/v1/auth/signup'], ['POST', '/v1/auth/verify'], ['POST', '/v1/auth/resend'], ['POST', '/v1/auth/password/forgot'],
    ['POST', '/v1/auth/password/reset'], ['POST', '/v1/auth/exchange'], ['GET', '/v1/auth/discord/start'], ['GET', '/v1/handles/check?handle=libero'],
    ['GET', '/v1/jams/ABCDEF/ws?ticket=x'],
  ]) {
    assert.equal((await limited.call(method, path, method === 'POST' ? {} : null, null, net)).status, 429, path);
  }
  assert.equal((await limited.call('POST', '/v1/auth/login', body, null, from('203.0.113.21'))).status, 401, 'un’altra rete passa');
  assert.equal((await limited.call('GET', '/v1/health', null, null, net)).status, 200, 'health non si limita');
  // Le rotte con token non contano sul limitatore di accesso: stessa rete, account suo.
  const s = await account(limited, 'dentro');
  assert.equal((await limited.call('GET', '/v1/friends', null, s, net)).status, 200);
  assert.equal((await limited.call('GET', '/v1/auth/sessions', null, s, net)).status, 200);
});

test('per rete: tante richieste dalla stessa rete, anche senza token, si fermano', async () => {
  const net = from('203.0.113.30');
  let last;
  for (let i = 0; i < 41; i++) last = await limited.call('GET', '/v1/me', null, null, net);
  assert.equal(last.status, 429);
  assert.equal((await limited.call('GET', `/v1/media/${'a'.repeat(32)}`, null, null, net)).status, 429, 'anche le immagini');
  assert.equal((await limited.call('POST', '/v1/hooks/bmc', {}, null, net)).status, 429, 'anche il webhook');
  assert.equal((await limited.call('GET', '/v1/me', null, null, from('203.0.113.31'))).status, 401);
});

test('senza binding (test, locale): nessun limite', async () => {
  const s = await account(free, 'libero');
  for (let i = 0; i < 60; i++) assert.equal((await free.call('GET', '/v1/friends', null, s, from('203.0.113.60'))).status, 200);
});

test('CORS: ogni origine può chiamare l’API, col token nell’intestazione e mai con un cookie', async () => {
  const s = await account(free, 'da.un.sito');
  const preflight = await free.raw('/v1/playlists', {
    method: 'OPTIONS',
    headers: { origin: 'https://un-sito.example', 'access-control-request-method': 'POST', 'access-control-request-headers': 'authorization, content-type' },
  });
  assert.equal(preflight.status, 204);
  assert.equal(preflight.headers.get('access-control-allow-origin'), '*');
  assert.match(preflight.headers.get('access-control-allow-methods'), /GET, POST, PUT, PATCH, DELETE/);
  assert.match(preflight.headers.get('access-control-allow-headers'), /Authorization/);
  assert.match(preflight.headers.get('access-control-allow-headers'), /Content-Type/);
  assert.equal(preflight.headers.get('access-control-allow-credentials'), null, 'le credenziali non viaggiano mai per cookie');

  // Risposte riuscite, errori e immagini portano tutte l'intestazione.
  for (const res of [
    await free.raw('/v1/health', { headers: { origin: 'https://un-sito.example' } }),
    await free.raw('/v1/friends', { headers: { origin: 'https://un-sito.example', authorization: `Bearer ${s}` } }),
    await free.raw('/v1/friends', { headers: { origin: 'https://un-sito.example' } }),
    await free.raw('/v1/non-esiste'),
    await free.raw(`/v1/media/${'a'.repeat(32)}`),
  ]) {
    assert.equal(res.headers.get('access-control-allow-origin'), '*', String(res.status));
    assert.equal(res.headers.get('access-control-allow-credentials'), null);
    assert.equal(res.headers.get('set-cookie'), null, 'il server non usa cookie');
  }
  // Un cookie non apre niente: conta solo il token.
  const cookie = await free.raw('/v1/friends', { headers: { cookie: `session=${s}; token=${s}` } });
  assert.equal(cookie.status, 401);
});

test('errori: sempre { error, message } con lo stato giusto', async () => {
  const s = await account(free, 'sbaglia');
  const cases = [
    [await free.call('GET', '/v1/non-esiste', null, s), 404, 'not_found'],
    [await free.call('GET', '/altro', null, s), 404, 'not_found'],
    [await free.call('PUT', '/v1/friends', {}, s), 405, 'method_not_allowed'],
    [await free.call('DELETE', '/v1/health'), 405, 'method_not_allowed'],
    [await free.call('GET', '/v1/friends'), 401, 'unauthorized'],
    [await free.raw('/v1/playlists', { method: 'POST', headers: { authorization: `Bearer ${s}`, 'content-type': 'application/json' }, body: '{rotto' }).then(async (r) => ({ status: r.status, body: await r.json() })), 400, 'bad_json'],
    [await free.raw('/v1/playlists', { method: 'POST', headers: { authorization: `Bearer ${s}` }, body: '[1,2]' }).then(async (r) => ({ status: r.status, body: await r.json() })), 400, 'bad_json'],
    [await free.raw('/v1/playlists', { method: 'POST', headers: { authorization: `Bearer ${s}` }, body: JSON.stringify({ name: 'x'.repeat(300_000) }) }).then(async (r) => ({ status: r.status, body: await r.json() })), 413, 'too_large'],
  ];
  for (const [res, status, error] of cases) {
    assert.equal(res.status, status, error);
    assert.equal(res.body.error, error);
    assert.equal(typeof res.body.message, 'string');
    assert.doesNotMatch(res.body.message, /[\u2013\u2014]/);
  }
  assert.deepEqual((await free.call('GET', '/v1/health')).body, { ok: true });
});
