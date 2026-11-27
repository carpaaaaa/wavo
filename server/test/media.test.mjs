// Immagini: foto del profilo, banner e copertine. PNG, JPEG, WebP e GIF riconosciuti dai primi byte, tetti di
// peso, R2 sotto una chiave casuale, un anno di cache, e l'oggetto vecchio che sparisce quando arriva il nuovo.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker } from './worker.mjs';
import { sniffImage } from '../src/media.js';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const MB = 1024 * 1024;
const bytes = (...parts) => Uint8Array.from(parts.flatMap((p) => (typeof p === 'string' ? [...p].map((ch) => ch.charCodeAt(0)) : p)));

// Un GIF vero di 1 pixel: intestazione, tavolozza di due colori e `frames` immagini (più di una: è animato).
function gif(frames = 1) {
  const frame = [0x21, 0xf9, 0x04, 0x00, 0x0a, 0x00, 0x00, 0x00, 0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0x00, 0x02, 0x02, 0x44, 0x01, 0x00];
  const loop = [0x21, 0xff, 0x0b, ...bytes('NETSCAPE2.0'), 0x03, 0x01, 0x00, 0x00, 0x00];
  return bytes('GIF89a', [1, 0, 1, 0, 0x80, 0, 0], [0, 0, 0, 0xff, 0xff, 0xff], frames > 1 ? loop : [], ...Array.from({ length: frames }, () => frame), [0x3b]);
}
// Un PNG vero di 1 pixel.
const png = () => Uint8Array.from(Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64'));
// Inizio di un JPEG seguito da riempimento: per provare i pesi.
function jpeg(size = 2000, fill = 7) {
  const out = new Uint8Array(size).fill(fill);
  out.set([0xff, 0xd8, 0xff, 0xe0]);
  return out;
}
const webp = (animated = false) => bytes('RIFF', [0x1a, 0, 0, 0], 'WEBP', animated ? 'VP8X' : 'VP8 ', [0x0a, 0, 0, 0], [animated ? 0x02 : 0x30, 1, 0, 0, 0, 0, 0, 0, 0, 0]);

const put = (path, token, body, type = 'application/octet-stream') =>
  w.raw(path, { method: 'PUT', headers: { authorization: `Bearer ${token}`, 'content-type': type }, body });
const keyOf = (image) => image.url.split('/').pop();
const stored = async () => (await w.bucket.list()).objects.map((o) => o.key).sort();

test('foto del profilo: un GIF animato vero si carica, si rilegge uguale, col tipo giusto e un anno di cache', async () => {
  const anna = await w.account('anna');
  const image = gif(3);
  const res = await put('/v1/me/avatar', anna.token, image, 'image/png');
  assert.equal(res.status, 200, await res.clone().text());
  const { avatar } = await res.json();
  assert.match(avatar.url, /^\/v1\/media\/[a-z2-7]{32}$/);
  assert.equal(avatar.type, 'image/gif', 'il tipo è quello dei byte, non quello dichiarato');
  assert.equal(avatar.animated, true);

  const me = await w.call('GET', '/v1/me', null, anna.token);
  assert.deepEqual(me.body.user.avatar, avatar);
  assert.equal(me.body.counts.media_bytes, image.byteLength);

  // L'immagine si legge senza accesso, da qualunque origine, e resta in cache un anno.
  const got = await w.raw(avatar.url);
  assert.equal(got.status, 200);
  assert.equal(got.headers.get('content-type'), 'image/gif');
  assert.equal(got.headers.get('cache-control'), 'public, max-age=31536000, immutable');
  assert.equal(got.headers.get('x-content-type-options'), 'nosniff');
  assert.equal(got.headers.get('access-control-allow-origin'), '*');
  assert.deepEqual(new Uint8Array(await got.arrayBuffer()), image);
  const again = await w.raw(avatar.url, { headers: { 'if-none-match': got.headers.get('etag') } });
  assert.equal(again.status, 304);

  // Gli altri la vedono nel profilo.
  const bruno = await w.account('bruno');
  assert.deepEqual((await w.call('GET', '/v1/users/anna', null, bruno.token)).body.user.avatar, avatar);
});

test('ogni formato dai suoi primi byte; animato solo se lo è davvero', async () => {
  assert.deepEqual(sniffImage(gif(1)), { type: 'image/gif', animated: false });
  assert.deepEqual(sniffImage(gif(2)), { type: 'image/gif', animated: true });
  assert.deepEqual(sniffImage(png()), { type: 'image/png', animated: false });
  assert.deepEqual(sniffImage(jpeg()), { type: 'image/jpeg', animated: false });
  assert.deepEqual(sniffImage(webp()), { type: 'image/webp', animated: false });
  assert.deepEqual(sniffImage(webp(true)), { type: 'image/webp', animated: true });
  assert.equal(sniffImage(bytes('<svg xmlns="http://www.w3.org/2000/svg"/>')), null);
  assert.equal(sniffImage(bytes('GIF89a')), null, 'solo l’intestazione non è un’immagine');
  assert.equal(sniffImage(new Uint8Array(0)), null);

  const anna = await w.account('formati');
  for (const [image, type] of [[png(), 'image/png'], [jpeg(), 'image/jpeg'], [webp(), 'image/webp'], [gif(), 'image/gif']]) {
    const res = await put('/v1/me/banner', anna.token, image);
    assert.equal(res.status, 200);
    const { banner } = await res.json();
    assert.equal(banner.type, type);
    assert.equal(banner.animated, false);
    assert.equal((await w.raw(banner.url)).headers.get('content-type'), type);
  }
});

test('una finta immagine si rifiuta anche se il Content-Type dice image', async () => {
  const anna = await w.account('finta');
  const fakes = [
    bytes('<script>alert(1)</script>'),
    bytes('<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>'),
    bytes('%PDF-1.7 non sono una foto'),
    bytes('GIF89'),
    bytes([0xff, 0xd8]),
    new Uint8Array(0),
  ];
  for (const fake of fakes) {
    for (const path of ['/v1/me/avatar', '/v1/me/banner']) {
      const res = await put(path, anna.token, fake, 'image/png');
      assert.equal(res.status, 400);
      assert.equal((await res.json()).error, 'invalid_image');
    }
  }
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.user.avatar, null);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM media WHERE user_id = ?1').bind(anna.id).first()).n, 0);
  assert.equal((await put('/v1/me/avatar', null, png())).status, 401, 'senza sessione no');
});

test('tetti di peso: 4 MB la foto, 8 MB il banner', async () => {
  const anna = await w.account('pesante');
  const tooBig = await put('/v1/me/avatar', anna.token, jpeg(4 * MB + 1));
  assert.equal(tooBig.status, 413);
  assert.equal((await tooBig.json()).error, 'too_large');
  assert.equal((await put('/v1/me/avatar', anna.token, jpeg(4 * MB))).status, 200, '4 MB esatti passano');

  assert.equal((await put('/v1/me/banner', anna.token, jpeg(8 * MB + 1))).status, 413);
  assert.equal((await put('/v1/me/banner', anna.token, jpeg(8 * MB))).status, 200, '8 MB esatti passano');
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.counts.media_bytes, 12 * MB);
});

test('un’immagine nuova prende il posto della vecchia: in R2 l’oggetto di prima non c’è più', async () => {
  const anna = await w.account('cambia');
  const first = (await (await put('/v1/me/avatar', anna.token, jpeg(500, 1))).json()).avatar;
  assert.ok((await stored()).includes(keyOf(first)));

  const second = (await (await put('/v1/me/avatar', anna.token, png())).json()).avatar;
  assert.notEqual(second.url, first.url, 'chiave nuova: l’indirizzo in cache non mostra mai un’immagine diversa');
  const objects = await stored();
  assert.ok(objects.includes(keyOf(second)));
  assert.ok(!objects.includes(keyOf(first)), 'l’oggetto vecchio è stato cancellato');
  assert.equal((await w.raw(first.url)).status, 404);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM media WHERE user_id = ?1').bind(anna.id).first()).n, 1);
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.counts.media_bytes, png().byteLength);

  // Toglierla cancella anche l'oggetto; toglierla due volte non è un errore.
  assert.equal((await w.call('DELETE', '/v1/me/avatar', null, anna.token)).status, 204);
  assert.ok(!(await stored()).includes(keyOf(second)));
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.user.avatar, null);
  assert.equal((await w.call('DELETE', '/v1/me/avatar', null, anna.token)).status, 204);
  assert.equal((await w.raw(second.url)).status, 404);
});

test('copertina di una playlist: stesse regole, solo il proprietario', async () => {
  const anna = await w.account('copertina');
  const bruno = await w.account('ospite');
  const playlist = (await w.call('POST', '/v1/playlists', { name: 'Con copertina', visibility: 'public' }, anna.token)).body.playlist;
  assert.equal(playlist.cover, null);

  const res = await put(`/v1/playlists/${playlist.id}/cover`, anna.token, gif(2));
  assert.equal(res.status, 200);
  const { cover } = await res.json();
  assert.equal(cover.type, 'image/gif');
  assert.equal(cover.animated, true);
  assert.deepEqual((await w.call('GET', `/v1/playlists/${playlist.id}`, null, bruno.token)).body.playlist.cover, cover);

  assert.equal((await put(`/v1/playlists/${playlist.id}/cover`, bruno.token, png())).status, 403, 'chi la vede soltanto non la cambia');
  assert.equal((await put(`/v1/playlists/${playlist.id}/cover`, anna.token, bytes('non una foto'), 'image/gif')).status, 400);
  assert.equal((await put(`/v1/playlists/${playlist.id}/cover`, anna.token, jpeg(4 * MB + 1))).status, 413);

  // Sostituita: l'oggetto vecchio va via. Tolta la playlist: va via anche la copertina.
  const next = (await (await put(`/v1/playlists/${playlist.id}/cover`, anna.token, png())).json()).cover;
  assert.ok(!(await stored()).includes(keyOf(cover)));
  assert.equal((await w.call('DELETE', `/v1/playlists/${playlist.id}`, null, anna.token)).status, 204);
  assert.ok(!(await stored()).includes(keyOf(next)));
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM media WHERE user_id = ?1').bind(anna.id).first()).n, 0);

  const other = (await w.call('POST', '/v1/playlists', { name: 'Altra' }, anna.token)).body.playlist;
  const c2 = (await (await put(`/v1/playlists/${other.id}/cover`, anna.token, png())).json()).cover;
  assert.equal((await w.call('DELETE', `/v1/playlists/${other.id}/cover`, null, anna.token)).status, 204);
  assert.equal((await w.raw(c2.url)).status, 404);
});

test('64 MB per account fra tutte le immagini; sostituire non conta due volte', async () => {
  const anna = await w.account('piena');
  // Tante copertine già salvate (qui scritte a mano nel registro): restano liberi 100 byte.
  await w.db
    .prepare("INSERT INTO media (key, user_id, kind, type, size, created_at) VALUES ('riempimento', ?1, 'cover', 'image/png', ?2, 1)")
    .bind(anna.id, 64 * MB - 100)
    .run();
  const over = await put('/v1/me/avatar', anna.token, jpeg(101));
  assert.equal(over.status, 403);
  assert.equal((await over.json()).error, 'media_full');
  assert.equal((await put('/v1/me/avatar', anna.token, jpeg(100))).status, 200, 'fino all’ultimo byte');
  // Al posto di quella da 100 byte ne entra un'altra da 100: lo spazio della vecchia si libera.
  assert.equal((await put('/v1/me/avatar', anna.token, jpeg(100, 9))).status, 200);
  assert.equal((await put('/v1/me/banner', anna.token, jpeg(50))).status, 403);
  // Un altro account ha il suo spazio.
  const bruno = await w.account('vuota');
  assert.equal((await put('/v1/me/banner', bruno.token, jpeg(50))).status, 200);
});

test('chiavi sconosciute o malformate: 404', async () => {
  for (const key of ['a'.repeat(32), 'corta', '../etc/passwd', 'A'.repeat(32)]) {
    assert.equal((await w.raw(`/v1/media/${encodeURIComponent(key)}`)).status, 404, key);
  }
  assert.equal((await w.raw(`/v1/media/${'a'.repeat(32)}`, { method: 'DELETE' })).status, 405);
});
