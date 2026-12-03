// Il controllo periodico dell'app (GET /v1/me/pulse) e i tempi regolabili dal server (src/cadence.js).
import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, at, track } from './worker.mjs';
import { pulseSeconds, presenceSeconds, creditCapMs, presenceFreshMs } from '../src/cadence.js';

const workers = [];
after(async () => { for (const w of workers) await w.dispose(); });
const start = async (bindings = {}) => { const w = await startWorker({ bindings }); workers.push(w); return w; };

test('i tempi: di base 120 e 300 secondi, dentro i limiti anche se scritti male', () => {
  assert.equal(pulseSeconds({}), 120);
  assert.equal(presenceSeconds({}), 300);
  assert.equal(pulseSeconds({ PULSE_SECONDS: '5' }), 20, 'mai meno di 20 secondi');
  assert.equal(pulseSeconds({ PULSE_SECONDS: '99999' }), 900);
  assert.equal(presenceSeconds({ PRESENCE_SECONDS: 'tanti' }), 300);
  assert.equal(creditCapMs({}), 360_000, 'un intervallo e un minuto');
  assert.equal(creditCapMs({ PRESENCE_SECONDS: '30' }), 90_000, 'con la cadenza di prima i 90 secondi di sempre');
  assert.equal(presenceFreshMs({ PRESENCE_SECONDS: '30' }), 120_000, 'mai meno di 2 minuti');
  assert.equal(presenceFreshMs({}), 360_000);
});

test('pulse: notifiche, amici in ascolto e tempi in una richiesta sola', async () => {
  const w = await start({ PULSE_SECONDS: '120', PRESENCE_SECONDS: '300' });
  const anna = await w.account('anna.pulse');
  const bruno = await w.account('bruno.pulse');
  await w.befriend(anna, bruno);
  await w.call('PUT', '/v1/me/presence', { track: track(1), playing: true }, bruno.token);
  const res = await w.call('GET', '/v1/me/pulse?limit=20', null, anna.token);
  assert.equal(res.status, 200, res.text);
  assert.deepEqual(Object.keys(res.body).sort(), ['activity', 'listeners', 'notifications', 'presence_seconds', 'pulse_seconds', 'reactions']);
  assert.equal(res.body.pulse_seconds, 120);
  assert.equal(res.body.presence_seconds, 300);
  assert.ok(Array.isArray(res.body.notifications.items));
  assert.equal(typeof res.body.notifications.unread, 'number');
  assert.equal(res.body.activity.items.length, 1);
  assert.equal(res.body.activity.items[0].user.handle, 'bruno.pulse');
  assert.equal(res.body.activity.items[0].playing, true);
  assert.equal((await w.call('GET', '/v1/me/pulse', null, null)).status, 401);
});

test('con la cadenza di base una chiamata ogni 5 minuti conta tutta, e oltre i 6 minuti si ferma', async () => {
  const w = await start({ PRESENCE_SECONDS: undefined });
  const anna = await w.account('anna.lenta');
  const T0 = Date.UTC(2031, 2, 10, 12);
  const beat = (t) => w.call('PUT', '/v1/me/presence', { track: track(1), playing: true }, anna.token, at(t));
  await beat(T0);
  await beat(T0 + 300_000);
  await beat(T0 + 300_000 + 600_000);
  const total = (await w.db.prepare('SELECT total_seconds FROM user_stats WHERE user_id = ?1').bind(anna.id).first()).total_seconds;
  assert.equal(total, 300 + 360, '5 minuti interi, poi al massimo 6');
});

test('con MEDIA_PUBLIC_URL le immagini si scaricano direttamente dallo spazio R2, con la cache di un anno', async () => {
  const w = await start({ MEDIA_PUBLIC_URL: 'https://media.example.com/' });
  const anna = await w.account('anna.foto');
  const png = Uint8Array.from(Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'base64'));
  const res = await w.raw('/v1/me/avatar', { method: 'PUT', headers: { authorization: `Bearer ${anna.token}`, 'content-type': 'image/png' }, body: png });
  const up = { status: res.status, body: await res.json() };
  assert.equal(up.status, 200, JSON.stringify(up.body));
  assert.match(up.body.avatar.url, /^https:\/\/media\.example\.com\/[A-Za-z0-9_-]+$/);
  const key = up.body.avatar.url.split('/').pop();
  const object = await w.bucket.head(key);
  assert.equal(object.httpMetadata.cacheControl, 'public, max-age=31536000, immutable');
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.user.avatar.url, up.body.avatar.url);
  // Il vecchio indirizzo sul server funziona ancora, per chi l'ha già in memoria.
  assert.equal((await w.raw(`/v1/media/${key}`)).status, 200);
});

test('presenza: una chiamata identica entro 4 secondi non scrive niente; un brano nuovo sì', async () => {
  const w = await start();
  const anna = await w.account('anna.martella');
  const T0 = Date.UTC(2031, 2, 10, 12);
  const beat = (t, n = 1) => w.call('PUT', '/v1/me/presence', { track: track(n), playing: true }, anna.token, at(t));
  await beat(T0);
  const lastAt = async () => (await w.db.prepare('SELECT last_at FROM user_stats WHERE user_id = ?1').bind(anna.id).first()).last_at;
  for (let i = 1; i <= 5; i++) assert.equal((await beat(T0 + i * 500)).status, 200);
  assert.equal(await lastAt(), T0, 'cinque chiamate uguali in 2,5 secondi: nessuna scrittura');
  await beat(T0 + 3000, 2);
  assert.equal(await lastAt(), T0 + 3000, 'un brano nuovo si scrive subito');
  await beat(T0 + 8000, 2);
  assert.equal(await lastAt(), T0 + 8000, 'oltre i 4 secondi si scrive');
});
