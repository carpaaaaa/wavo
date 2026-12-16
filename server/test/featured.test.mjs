// Brani in evidenza: la lista pubblica com'è una fotografia per le app, l'audio servito intero o a pezzi (Range),
// i brani tolti dall'evidenza che restano ascoltabili.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, BASE } from './worker.mjs';
import { parseRange } from '../src/featured.js';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

// Un finto m4a: l'intestazione ftyp e poi byte che contano da 0 a 255, così ogni pezzo si riconosce.
const audio = Uint8Array.from({ length: 1000 }, (_, i) => i % 256);
audio.set([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70]);

async function addTrack({ id, title, rank, cover = true, album = null, explicit = 0 }) {
  const audioKey = `${id}aaaaaaaaaaaaaaaa`;
  const coverKey = cover ? `${id}cccccccccccccccc` : null;
  await w.bucket.put(audioKey, audio, { httpMetadata: { contentType: 'audio/mp4' } });
  if (coverKey) await w.bucket.put(coverKey, Uint8Array.from([0xff, 0xd8, 0xff, 0xe0]), { httpMetadata: { contentType: 'image/jpeg' } });
  await w.db
    .prepare(`INSERT INTO featured_tracks (id, title, artists, album, duration_ms, explicit, audio_key, audio_type, cover_key, rank, created_at)
              VALUES (?1, ?2, ?3, ?4, 132000, ?5, ?6, 'audio/mp4', ?7, ?8, ?9)`)
    .bind(id, title, JSON.stringify([{ name: 'Artista' }, { name: 'Ospite' }]), album, explicit, audioKey, coverKey, rank, Date.now())
    .run();
  return { audioKey, coverKey };
}

test('senza brani la lista è vuota, si legge senza accesso e resta in cache cinque minuti', async () => {
  const res = await w.call('GET', '/v1/featured');
  assert.equal(res.status, 200);
  assert.deepEqual(res.body, { tracks: [] });
  assert.equal(res.headers.get('cache-control'), 'public, max-age=300');
  assert.equal(res.headers.get('access-control-allow-origin'), '*');
});

test('la lista: in ordine di rank, fotografie con key wv:, copertina con indirizzo intero; i non in evidenza no', async () => {
  const secondo = await addTrack({ id: 'bbbbbbbbbbbbbbbb', title: 'Secondo', rank: 2 });
  await addTrack({ id: 'aaaaaaaaaaaaaaaa', title: 'Primo', rank: 1, album: 'Disco', explicit: 1 });
  await addTrack({ id: 'zzzzzzzzzzzzzzzz', title: 'Fuori', rank: null, cover: false });

  const { body } = await w.call('GET', '/v1/featured');
  assert.deepEqual(body.tracks.map((t) => t.title), ['Primo', 'Secondo']);
  const [primo, dopo] = body.tracks;
  assert.equal(primo.key, 'wv:aaaaaaaaaaaaaaaa');
  assert.deepEqual(primo.artists, [{ name: 'Artista' }, { name: 'Ospite' }]);
  assert.deepEqual(primo.album, { title: 'Disco' });
  assert.equal(primo.duration_ms, 132000);
  assert.equal(primo.explicit, true);
  assert.deepEqual(primo.refs, { wavo: 'aaaaaaaaaaaaaaaa' });
  assert.equal(dopo.album, undefined);
  assert.equal(dopo.explicit, false);
  assert.equal(dopo.artwork, `${BASE}/v1/media/${secondo.coverKey}`);
  // la copertina si legge davvero da lì
  const cover = await w.raw(new URL(dopo.artwork).pathname);
  assert.equal(cover.status, 200);
  assert.equal(cover.headers.get('content-type'), 'image/jpeg');
  // la fotografia sta nei 2 kB che il server accetta nelle playlist
  assert.ok(JSON.stringify(primo).length < 2048);
});

test('l’audio intero: tipo, lunghezza, Accept-Ranges e gli stessi byte', async () => {
  const res = await w.raw('/v1/tracks/aaaaaaaaaaaaaaaa/audio');
  assert.equal(res.status, 200);
  assert.equal(res.headers.get('content-type'), 'audio/mp4');
  assert.equal(res.headers.get('accept-ranges'), 'bytes');
  assert.equal(res.headers.get('content-length'), String(audio.length));
  assert.deepEqual(new Uint8Array(await res.arrayBuffer()), audio);
});

test('l’audio a pezzi: i primi due byte, dal 990 alla fine, gli ultimi cinque', async () => {
  const two = await w.raw('/v1/tracks/aaaaaaaaaaaaaaaa/audio', { headers: { range: 'bytes=0-1' } });
  assert.equal(two.status, 206);
  assert.equal(two.headers.get('content-range'), `bytes 0-1/${audio.length}`);
  assert.equal(two.headers.get('content-length'), '2');
  assert.deepEqual([...new Uint8Array(await two.arrayBuffer())], [...audio.slice(0, 2)]);

  const tail = await w.raw('/v1/tracks/aaaaaaaaaaaaaaaa/audio', { headers: { range: 'bytes=990-' } });
  assert.equal(tail.status, 206);
  assert.equal(tail.headers.get('content-range'), `bytes 990-999/${audio.length}`);
  assert.deepEqual([...new Uint8Array(await tail.arrayBuffer())], [...audio.slice(990)]);

  const last = await w.raw('/v1/tracks/aaaaaaaaaaaaaaaa/audio', { headers: { range: 'bytes=-5' } });
  assert.equal(last.status, 206);
  assert.equal(last.headers.get('content-range'), `bytes 995-999/${audio.length}`);
  assert.deepEqual([...new Uint8Array(await last.arrayBuffer())], [...audio.slice(995)]);

  const beyond = await w.raw('/v1/tracks/aaaaaaaaaaaaaaaa/audio', { headers: { range: `bytes=${audio.length}-` } });
  assert.equal(beyond.status, 416);
  assert.equal(beyond.headers.get('content-range'), `bytes */${audio.length}`);
});

test('HEAD dice la lunghezza senza corpo; un brano tolto dall’evidenza resta ascoltabile', async () => {
  const head = await w.raw('/v1/tracks/aaaaaaaaaaaaaaaa/audio', { method: 'HEAD' });
  assert.equal(head.status, 200);
  assert.equal(head.headers.get('content-length'), String(audio.length));
  assert.equal((await head.arrayBuffer()).byteLength, 0);

  const fuori = await w.raw('/v1/tracks/zzzzzzzzzzzzzzzz/audio', { headers: { range: 'bytes=0-1' } });
  assert.equal(fuori.status, 206);
});

test('un brano che non c’è, un id sbagliato o un metodo che non va', async () => {
  assert.equal((await w.raw('/v1/tracks/qqqqqqqqqqqqqqqq/audio')).status, 404);
  assert.equal((await w.raw('/v1/tracks/NON-VA/audio')).status, 404);
  assert.equal((await w.raw('/v1/tracks/aaaaaaaaaaaaaaaa/audio', { method: 'POST' })).status, 405);
  assert.equal((await w.raw('/v1/featured', { method: 'POST' })).status, 405);
});

test('parseRange: intervalli normali, aperti, finali, fuori dal file e incomprensibili', () => {
  assert.deepEqual(parseRange('bytes=0-1', 10), { offset: 0, length: 2 });
  assert.deepEqual(parseRange('bytes=4-', 10), { offset: 4, length: 6 });
  assert.deepEqual(parseRange('bytes=8-100', 10), { offset: 8, length: 2 });
  assert.deepEqual(parseRange('bytes=-3', 10), { offset: 7, length: 3 });
  assert.deepEqual(parseRange('bytes=-30', 10), { offset: 0, length: 10 });
  assert.equal(parseRange('bytes=10-', 10), false);
  assert.equal(parseRange('bytes=-0', 10), false);
  assert.equal(parseRange(null, 10), null);
  assert.equal(parseRange('bytes=5-2', 10), null);
  assert.equal(parseRange('bytes=0-1,4-5', 10), null);
  assert.equal(parseRange('items=0-1', 10), null);
});
