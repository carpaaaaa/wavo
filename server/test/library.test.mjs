// Libreria: brani piaciuti, album salvati, artisti seguiti. Mettere, togliere, elencare, importare.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, track } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const path = (kind, key) => `/v1/library/${kind}/${encodeURIComponent(key)}`;
const put = (who, kind, snapshot) => w.call('PUT', path(kind, snapshot.key), snapshot, who.token);
const list = async (who, query = '') => (await w.call('GET', `/v1/library${query}`, null, who.token)).body;
const album = (n) => ({ key: `h:album${n}`, title: `Album ${n}`, artists: [{ name: 'Artista' }] });
const artist = (n) => ({ key: `h:artista${n}`, name: `Artista ${n}` });

test('mettere e rileggere: l’istantanea torna uguale, per tipo', async () => {
  const anna = await w.account('anna');
  const snapshot = track(1, { refs: { catalogo: 'abc' }, artwork: 'https://example.com/a.jpg' });
  const saved = await put(anna, 'track', snapshot);
  assert.equal(saved.status, 200, saved.text);
  assert.deepEqual(saved.body.snapshot, snapshot);
  assert.equal(saved.body.kind, 'track');
  assert.equal(saved.body.key, snapshot.key);
  assert.equal(saved.body.added_at, saved.body.updated_at);
  await put(anna, 'album', album(1));
  await put(anna, 'artist', artist(1));

  const all = await list(anna);
  assert.equal(all.items.length, 3);
  assert.equal(all.next_cursor, null);
  assert.deepEqual(all.items.map((i) => i.kind), ['track', 'album', 'artist'], 'in ordine di modifica');
  assert.deepEqual(Object.keys(all.items[0]).sort(), ['added_at', 'key', 'kind', 'snapshot', 'updated_at']);
  assert.deepEqual((await list(anna, '?kind=album')).items.map((i) => i.snapshot), [album(1)]);
  assert.deepEqual((await list(anna, '?kind=artist')).items.map((i) => i.key), ['h:artista1']);
  assert.equal((await w.call('GET', '/v1/library?kind=video', null, anna.token)).body.error, 'invalid_kind');

  // La libreria è solo di chi l'ha fatta.
  const bruno = await w.account('bruno');
  assert.deepEqual((await list(bruno)).items, []);
});

test('rimettere la stessa cosa la aggiorna senza doppioni e senza spostarla', async () => {
  const anna = await w.account('aggiorna');
  const first = (await put(anna, 'track', track(1))).body;
  await put(anna, 'track', track(2));
  const richer = track(1, { artwork: 'https://example.com/nuova.jpg' });
  const again = (await put(anna, 'track', richer)).body;
  assert.equal(again.added_at, first.added_at, 'resta aggiunta quando era stata aggiunta');
  assert.ok(again.updated_at >= first.updated_at);
  const all = await list(anna, '?kind=track');
  assert.equal(all.items.length, 2);
  assert.deepEqual(all.items.find((i) => i.key === richer.key).snapshot, richer);
});

test('togliere: sparisce dall’elenco, e chi chiede «cosa è cambiato da» lo viene a sapere', async () => {
  const anna = await w.account('toglie');
  await put(anna, 'track', track(1));
  await put(anna, 'track', track(2));
  const mark = (await list(anna)).items.at(-1).updated_at;

  assert.equal((await w.call('DELETE', path('track', track(1).key), null, anna.token)).status, 204);
  assert.deepEqual((await list(anna)).items.map((i) => i.key), [track(2).key]);
  assert.equal((await w.call('DELETE', path('track', track(1).key), null, anna.token)).status, 204, 'togliere due volte non è un errore');
  assert.equal((await w.call('DELETE', path('track', 'mai-esistita'), null, anna.token)).status, 204);

  await w.db.prepare('UPDATE library SET updated_at = updated_at + 10 WHERE removed = 1').run();
  const changes = await list(anna, `?since=${mark}`);
  assert.equal(changes.items.length, 1);
  assert.deepEqual(Object.keys(changes.items[0]).sort(), ['key', 'kind', 'removed', 'updated_at']);
  assert.equal(changes.items[0].removed, true);
  assert.equal(changes.items[0].key, track(1).key);
  const row = await w.db.prepare('SELECT data FROM library WHERE removed = 1').first();
  assert.equal(row.data, '{}', 'del brano tolto non resta l’istantanea');

  // Rimessa dopo essere stata tolta: torna, come aggiunta adesso.
  const back = await put(anna, 'track', track(1));
  assert.equal(back.status, 200);
  assert.equal((await list(anna)).items.length, 2);
  assert.ok(back.body.added_at >= mark);
});

test('since: solo quello che è cambiato dopo', async () => {
  const anna = await w.account('sincronizza');
  await put(anna, 'track', track(1));
  await w.db.prepare('UPDATE library SET updated_at = updated_at - 5000, added_at = added_at - 5000').run();
  const second = (await put(anna, 'album', album(2))).body;
  const changes = await list(anna, `?since=${second.updated_at - 1}`);
  assert.deepEqual(changes.items.map((i) => i.key), [album(2).key]);
  assert.deepEqual((await list(anna, `?since=${second.updated_at}`)).items, []);
  assert.equal((await w.call('GET', '/v1/library?since=ieri', null, anna.token)).body.error, 'invalid_since');
});

test('chiavi con caratteri particolari, e chiave dell’indirizzo diversa da quella dell’istantanea', async () => {
  const anna = await w.account('chiavi');
  const odd = track(1, { key: 'h:metà/strada?&#x y' });
  assert.equal((await put(anna, 'track', odd)).status, 200);
  assert.deepEqual((await list(anna)).items[0].snapshot, odd);
  assert.equal((await w.call('DELETE', path('track', odd.key), null, anna.token)).status, 204);
  assert.deepEqual((await list(anna)).items, []);

  const mismatch = await w.call('PUT', path('track', 'un-altra-chiave'), track(1), anna.token);
  assert.equal(mismatch.status, 400);
  assert.equal(mismatch.body.error, 'invalid_key');
  assert.equal((await w.call('PUT', path('video', 'k'), { key: 'k' }, anna.token)).body.error, 'invalid_kind');
  assert.equal((await w.call('PUT', path('track', 'k'), { key: 'k' }, anna.token)).body.error, 'invalid_track', 'un brano vuole un titolo');
  assert.equal((await w.call('PUT', path('album', 'k'), { key: 'k', note: 'x'.repeat(2100) }, anna.token)).body.error, 'snapshot_too_large');
  assert.equal((await w.call('PUT', path('artist', 'k'), { key: 'k', name: 'Solo il nome' }, anna.token)).status, 200, 'un artista non ha titolo');
});

test('pagine: cursore fino in fondo, senza doppioni né buchi', async () => {
  const anna = await w.account('pagine');
  await w.call('POST', '/v1/library/import', { tracks: Array.from({ length: 25 }, (_, i) => track(i)) }, anna.token);
  const seen = [];
  let cursor = null;
  let pages = 0;
  do {
    const res = await list(anna, `?limit=10${cursor ? `&cursor=${cursor}` : ''}`);
    seen.push(...res.items.map((i) => i.key));
    cursor = res.next_cursor;
    pages += 1;
  } while (cursor);
  assert.equal(pages, 3);
  assert.equal(seen.length, 25);
  assert.equal(new Set(seen).size, 25);
  assert.equal((await w.call('GET', '/v1/library?cursor=rotto', null, anna.token)).body.error, 'invalid_cursor');
  assert.equal((await w.call('GET', '/v1/library?limit=0', null, anna.token)).body.error, 'invalid_limit');
});

test('import: fino a 500 insieme, l’ordine si conserva, quello che c’era resta com’era', async () => {
  const anna = await w.account('importa');
  const kept = (await put(anna, 'track', track(3))).body;
  await w.db.prepare('UPDATE library SET added_at = added_at - 60000, updated_at = updated_at - 60000').run();

  const res = await w.call('POST', '/v1/library/import', {
    tracks: Array.from({ length: 300 }, (_, i) => track(i)),
    albums: Array.from({ length: 150 }, (_, i) => album(i)),
    artists: Array.from({ length: 50 }, (_, i) => artist(i)),
  }, anna.token);
  assert.equal(res.status, 200, res.text);
  assert.deepEqual(res.body, { added: 499 }, 'una c’era già');

  const tracks = (await list(anna, '?kind=track&limit=1000')).items;
  assert.equal(tracks.length, 300);
  const existing = tracks.find((i) => i.key === track(3).key);
  assert.equal(existing.added_at, kept.added_at - 60000, 'quella che c’era non torna in cima');
  // L'ordine dell'elenco mandato è l'ordine di aggiunta: l'ultima è la più recente.
  const imported = tracks.filter((i) => i.key !== track(3).key).sort((a, b) => a.added_at - b.added_at).map((i) => i.key);
  assert.deepEqual(imported, Array.from({ length: 300 }, (_, i) => track(i).key).filter((k) => k !== track(3).key));
  assert.equal((await list(anna, '?kind=album&limit=1000')).items.length, 150);
  assert.equal((await list(anna, '?kind=artist&limit=1000')).items.length, 50);

  // Rifarlo uguale non aggiunge niente.
  const again = await w.call('POST', '/v1/library/import', { tracks: Array.from({ length: 300 }, (_, i) => track(i)) }, anna.token);
  assert.deepEqual(again.body, { added: 0 });
  // I doppioni dentro la stessa richiesta contano una volta.
  const dup = await w.call('POST', '/v1/library/import', { tracks: [track(900), track(900), track(901)] }, anna.token);
  assert.deepEqual(dup.body, { added: 2 });
});

test('import: 501 sono troppe, un’istantanea sbagliata ferma tutto, istantanee grandi passano', async () => {
  const anna = await w.account('importa.male');
  const many = await w.call('POST', '/v1/library/import', { tracks: Array.from({ length: 501 }, (_, i) => track(i)) }, anna.token);
  assert.equal(many.status, 400);
  assert.equal(many.body.error, 'too_many');
  const bad = await w.call('POST', '/v1/library/import', { tracks: [track(1), { key: 'senza-titolo' }] }, anna.token);
  assert.equal(bad.status, 400);
  assert.equal(bad.body.error, 'invalid_track');
  assert.equal((await w.call('POST', '/v1/library/import', { tracks: 'tutte' }, anna.token)).body.error, 'invalid_tracks');
  assert.deepEqual((await list(anna)).items, [], 'niente è entrato a metà');
  assert.deepEqual((await w.call('POST', '/v1/library/import', {}, anna.token)).body, { added: 0 });

  // 500 istantanee vicine ai 2 kB l'una: più di 256 kB di corpo, e più di un parametro di D1.
  const big = Array.from({ length: 500 }, (_, i) => track(i, { note: 'n'.repeat(1700) }));
  const res = await w.call('POST', '/v1/library/import', { tracks: big }, anna.token);
  assert.equal(res.status, 200, res.text);
  assert.deepEqual(res.body, { added: 500 });
  const back = (await list(anna, '?limit=1000')).items;
  assert.equal(back.length, 500);
  assert.deepEqual(back.find((i) => i.key === big[499].key).snapshot, big[499]);
});

test('limite della libreria: oltre, 403; aggiornare quello che c’è già resta possibile', async () => {
  const anna = await w.account('piena');
  await put(anna, 'track', track(1));
  // Si riempie a mano fino al limite: 50.000 cose.
  await w.db
    .prepare(
      `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 49999)
       INSERT INTO library (user_id, kind, key, data, added_at, updated_at, removed) SELECT ?1, 'album', 'riempi:' || i, '{}', 1, 1, 0 FROM n`,
    )
    .bind(anna.id)
    .run();
  const over = await put(anna, 'track', track(2));
  assert.equal(over.status, 403);
  assert.equal(over.body.error, 'library_full');
  assert.equal((await put(anna, 'track', track(1, { artwork: 'https://example.com/x.jpg' }))).status, 200);
  assert.equal((await w.call('POST', '/v1/library/import', { tracks: [track(1), track(5)] }, anna.token)).body.error, 'library_full');
  assert.deepEqual((await w.call('POST', '/v1/library/import', { tracks: [track(1)] }, anna.token)).body, { added: 0 });
});
