// Gli @handle: regole di scrittura, parole riservate, unicità senza maiuscole, due cambi ogni 14 giorni e il
// vecchio handle che resta di chi lo aveva per 14 giorni.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, from, freshIp, PASSWORD } from './worker.mjs';
import NAME from '../src/brand.js';
import { handleProblem } from '../src/handles.js';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const check = async (handle) => (await w.call('GET', `/v1/handles/check?handle=${encodeURIComponent(handle)}`, null, null, from(freshIp()))).body;
const signup = (handle, email) => w.call('POST', '/v1/auth/signup', { email, password: PASSWORD, handle }, null, from(freshIp()));
const rename = (who, handle) => w.call('PATCH', '/v1/me', { handle }, who.token);
const DAY = 86_400_000;

test('regole di scrittura: da 3 a 24 fra a-z, 0-9, _ e punto; niente punto ai bordi o doppio', async () => {
  for (const good of ['abc', 'a.b', 'anna_rossi', 'x'.repeat(24), '123', '_sotto_', 'a.b.c', 'dj_2000']) {
    assert.deepEqual(await check(good), { available: true }, good);
  }
  for (const bad of ['x'.repeat(25), '.inizio', 'fine.', 'due..punti', 'con spazio', 'trattino-no', 'accénto', 'emoji🎧', 'a/b', '']) {
    assert.deepEqual(await check(bad), { available: false, reason: 'invalid' }, bad);
  }
  // Maiuscole e @ davanti si normalizzano: non sono un errore.
  assert.deepEqual(await check('@Anna.Rossi'), { available: true });
  assert.equal((await w.call('GET', '/v1/handles/check', null, null, from(freshIp()))).status, 400);
});

test('parole riservate, compreso il nome del prodotto (anche quello dato da APP_NAME)', async () => {
  const reserved = ['admin', 'support', 'help', 'official', 'staff', 'system', 'root', 'api', 'www', 'mail', 'about', 'settings',
    'null', 'undefined', 'everyone', 'here', 'search', 'moderator', 'security', NAME.toLowerCase()];
  for (const word of reserved) {
    assert.deepEqual(await check(word), { available: false, reason: 'reserved' }, word);
    assert.deepEqual(await check(word.toUpperCase()), { available: false, reason: 'reserved' }, word.toUpperCase());
  }
  // «me» è riservata ma è anche troppo corta: comunque non si può avere.
  assert.equal((await check('me')).available, false);
  const res = await signup('Admin', 'riservato@example.com');
  assert.equal(res.status, 400);
  assert.equal(res.body.error, 'handle_reserved');
  assert.equal((await signup('no.', 'corto@example.com')).body.error, 'invalid_handle');

  assert.equal(handleProblem({}, 'altronome'), null);
  assert.equal(handleProblem({ APP_NAME: 'Altro Nome' }, 'altronome'), 'reserved');
  assert.equal(handleProblem({ APP_NAME: 'Altro Nome' }, NAME.toLowerCase()), 'reserved', 'quello di base resta riservato');
});

test('unicità senza maiuscole: «Luna» e «luna» sono lo stesso handle', async () => {
  const luna = await w.account('luna');
  assert.equal(luna.user.handle, 'luna');
  assert.deepEqual(await check('LUNA'), { available: false, reason: 'taken' });
  assert.deepEqual(await check('@Luna'), { available: false, reason: 'taken' });
  const res = await signup('LuNa', 'altra-luna@example.com');
  assert.equal(res.status, 409);
  assert.equal(res.body.error, 'handle_taken');

  const sole = await w.account('sole');
  const stolen = await rename(sole, 'Luna');
  assert.equal(stolen.status, 409);
  assert.equal(stolen.body.error, 'handle_taken');
});

test('cambio di handle: il profilo risponde al nuovo, il vecchio resta riservato a chi lo aveva per 14 giorni', async () => {
  const anna = await w.account('prima');
  const other = await w.account('curiosa');
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.handle_changes_left, 2);

  const changed = await rename(anna, 'Seconda');
  assert.equal(changed.status, 200, changed.text);
  assert.equal(changed.body.user.handle, 'seconda');
  assert.equal(changed.body.user.id, anna.id, 'l’identità non cambia');
  assert.equal(changed.body.handle_changes_left, 1);
  assert.equal((await w.call('GET', '/v1/users/seconda', null, other.token)).status, 200);
  assert.equal((await w.call('GET', '/v1/users/prima', null, other.token)).status, 404, 'il vecchio handle non porta più a nessuno');

  // Per gli altri il vecchio è preso; per chi lo aveva è ancora suo.
  assert.deepEqual(await check('prima'), { available: false, reason: 'taken' });
  assert.equal((await signup('prima', 'ladra@example.com')).body.error, 'handle_taken');
  assert.equal((await rename(other, 'prima')).body.error, 'handle_taken');

  // Si entra con l'handle nuovo, non col vecchio.
  const login = (who) => w.call('POST', '/v1/auth/login', { login: who, password: PASSWORD }, null, from(freshIp()));
  assert.equal((await login('seconda')).status, 200);
  assert.equal((await login('prima')).status, 401);

  // Passati 14 giorni torna libero per tutti.
  await w.db.prepare('UPDATE handle_holds SET until = ?1 WHERE handle = ?2').bind(Date.now() - 1, 'prima').run();
  assert.deepEqual(await check('prima'), { available: true });
  assert.equal((await rename(other, 'prima')).status, 200);
});

test('chi ha lasciato un handle può riprenderselo entro i 14 giorni', async () => {
  const anna = await w.account('andata');
  assert.equal((await rename(anna, 'ritorno')).status, 200);
  const back = await rename(anna, 'andata');
  assert.equal(back.status, 200, back.text);
  assert.equal(back.body.user.handle, 'andata');
  // Ora è «ritorno» a essere riservato a lei, e «andata» non ha più una riserva (è il suo handle).
  const holds = (await w.db.prepare('SELECT handle FROM handle_holds WHERE user_id = ?1').bind(anna.id).all()).results.map((r) => r.handle);
  assert.deepEqual(holds, ['ritorno']);
});

test('al massimo 2 cambi ogni 14 giorni', async () => {
  const anna = await w.account('uno.zero');
  assert.equal((await rename(anna, 'uno.uno')).status, 200);
  assert.equal((await rename(anna, 'uno.due')).status, 200);
  const third = await rename(anna, 'uno.tre');
  assert.equal(third.status, 429);
  assert.equal(third.body.error, 'handle_change_limit');
  assert.match(third.body.message, /try again in 14 days/);
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.user.handle, 'uno.due');
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.handle_changes_left, 0);

  // Riscrivere lo stesso handle non è un cambio, e un handle rifiutato non consuma un cambio.
  assert.equal((await rename(anna, 'UNO.DUE')).status, 200);

  // Finita la finestra di 14 giorni si può di nuovo.
  await w.db.prepare('UPDATE rate_limits SET reset_at = ?1 WHERE key = ?2').bind(Date.now() - 1, `handle:${anna.id}`).run();
  assert.equal((await rename(anna, 'uno.tre')).status, 200);
});

test('un handle non valido, riservato o preso non consuma un cambio', async () => {
  const anna = await w.account('prudente');
  await w.account('occupato');
  assert.equal((await rename(anna, '.no')).body.error, 'invalid_handle');
  assert.equal((await rename(anna, 'admin')).body.error, 'handle_reserved');
  assert.equal((await rename(anna, 'occupato')).body.error, 'handle_taken');
  assert.equal((await rename(anna, 42)).body.error, 'invalid_handle');
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.handle_changes_left, 2);
});

test('la riserva dura 14 giorni esatti dal cambio', async () => {
  const anna = await w.account('durata');
  const before = Date.now();
  await rename(anna, 'durata.nuova');
  const hold = await w.db.prepare('SELECT until FROM handle_holds WHERE handle = ?1').bind('durata').first();
  assert.ok(hold.until >= before + 14 * DAY && hold.until <= Date.now() + 14 * DAY);
});

test('niente minimo di 3 caratteri: anche un @nome da 1 o 2 caratteri va bene', async () => {
  for (const handle of ['q', 'z9', 'x_']) {
    const res = await w.call('GET', `/v1/handles/check?handle=${handle}`);
    assert.deepEqual(res.body, { available: true }, handle);
  }
  assert.deepEqual((await w.call('GET', '/v1/handles/check?handle=me')).body, { available: false, reason: 'reserved' }, 'le parole riservate restano riservate');
  assert.equal((await w.call('GET', '/v1/handles/check?handle=.')).body.reason, 'invalid');
});
