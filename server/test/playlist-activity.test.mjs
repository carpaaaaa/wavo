// Il registro di una playlist a più mani: cosa viene scritto e quando, le righe che si uniscono, il tetto di 200,
// chi lo può leggere.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, track, at } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const T = Date.UTC(2031, 2, 10, 12);
const MIN = 60_000;
const create = async (who, body) => (await w.call('POST', '/v1/playlists', body, who.token)).body.playlist;
const add = (who, id, tracks, when = T) => w.call('POST', `/v1/playlists/${id}/items`, { tracks }, who.token, at(when));
const remove = (who, id, ids, when = T) => w.call('DELETE', `/v1/playlists/${id}/items`, { item_ids: ids }, who.token, at(when));
const move = (who, id, item, after, when = T) => w.call('POST', `/v1/playlists/${id}/items/move`, after === undefined ? { item_id: item } : { item_id: item, after_item: after }, who.token, at(when));
const items = async (who, id) => (await w.call('GET', `/v1/playlists/${id}`, null, who.token)).body.items;
const log = async (who, id, query = '') => (await w.call('GET', `/v1/playlists/${id}/activity${query}`, null, who.token)).body;
const summary = (entries) => entries.map((e) => [e.kind, e.user?.handle ?? null, e.count, e.target?.handle ?? null]);

async function shared(ownerName, guestName) {
  const owner = await w.account(ownerName, { display_name: ownerName });
  const guest = await w.account(guestName, { display_name: guestName });
  await w.befriend(owner, guest);
  const playlist = await create(owner, { name: 'A più mani', collaborative: true });
  return { owner, guest, playlist };
}

test('una playlist di una persona sola non scrive niente nel registro', async () => {
  const anna = await w.account('anna.sola');
  const p = await create(anna, { name: 'Mia' });
  await add(anna, p.id, [track(1), track(2), track(3)]);
  const [first] = await items(anna, p.id);
  await move(anna, p.id, first.id);
  await remove(anna, p.id, [first.id]);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM playlist_activity WHERE playlist_id = ?1').bind(p.id).first()).n, 0);
  const res = await w.call('GET', `/v1/playlists/${p.id}/activity`, null, anna.token);
  assert.equal(res.status, 200);
  assert.deepEqual(res.body, { items: [], next_cursor: null });
});

test('chi aggiunge, toglie e sposta, e chi entra e chi esce: righe in ordine dalla più recente', async () => {
  const { owner, guest, playlist } = await shared('anna.registro', 'bruno.registro');
  assert.deepEqual((await log(owner, playlist.id)).items, [], 'prima che entri qualcuno non c’è niente');
  await w.call('PUT', `/v1/playlists/${playlist.id}/collaborators/${guest.id}`, null, owner.token, at(T));
  await add(guest, playlist.id, [track(1), track(2)], T + MIN);
  const [one] = await items(owner, playlist.id);
  await move(owner, playlist.id, one.id, undefined, T + 2 * MIN);
  await remove(guest, playlist.id, [one.id], T + 3 * MIN);
  await w.call('DELETE', `/v1/playlists/${playlist.id}/collaborators/${guest.id}`, null, guest.token, at(T + 4 * MIN));

  const entries = (await log(owner, playlist.id)).items;
  assert.deepEqual(summary(entries), [
    ['leave', 'bruno.registro', 1, 'bruno.registro'],
    ['remove', 'bruno.registro', 1, null],
    ['move', 'anna.registro', 1, null],
    ['add', 'bruno.registro', 2, null],
    ['join', 'anna.registro', 1, 'bruno.registro'],
  ]);
  assert.deepEqual(Object.keys(entries[0]).sort(), ['count', 'created_at', 'id', 'kind', 'target', 'tracks', 'updated_at', 'user']);
  assert.deepEqual(entries[0].user, { id: guest.id, handle: 'bruno.registro', display_name: 'bruno.registro', avatar: null, accent: null });
  assert.deepEqual(entries[3].tracks, [
    { key: track(1).key, title: 'Brano 1', artist: 'Artista di prova' },
    { key: track(2).key, title: 'Brano 2', artist: 'Artista di prova' },
  ]);
  assert.deepEqual(entries[1].tracks.map((t) => t.title), ['Brano 1'], 'il brano tolto, con il titolo');
  assert.equal(entries[3].created_at, T + MIN);
  assert.deepEqual(entries.map((e) => e.id), [5, 4, 3, 2, 1], 'ogni riga ha il suo numero, in ordine');
  // Chi è uscito non vede più il registro.
  assert.equal((await w.call('GET', `/v1/playlists/${playlist.id}/activity`, null, guest.token)).status, 404, 'privata: nemmeno esiste');
});

test('azioni uguali della stessa persona a breve distanza sono una riga sola, finché nessun altro agisce', async () => {
  const { owner, guest, playlist } = await shared('anna.unisce', 'bruno.unisce');
  await w.call('PUT', `/v1/playlists/${playlist.id}/collaborators/${guest.id}`, null, owner.token, at(T));
  await add(guest, playlist.id, [track(1)], T + MIN);
  await add(guest, playlist.id, [track(2)], T + 3 * MIN);
  await add(guest, playlist.id, [track(3), track(4)], T + 9 * MIN);
  let entries = (await log(owner, playlist.id)).items;
  assert.deepEqual(summary(entries), [['add', 'bruno.unisce', 4, null], ['join', 'anna.unisce', 1, 'bruno.unisce']]);
  assert.deepEqual(entries[0].tracks.map((t) => t.title), ['Brano 1', 'Brano 2', 'Brano 3'], 'i primi tre titoli');
  assert.equal(entries[0].created_at, T + MIN);
  assert.equal(entries[0].updated_at, T + 9 * MIN);

  // Dieci minuti di silenzio: una riga nuova. Un altro che agisce nel mezzo: pure.
  await add(guest, playlist.id, [track(5)], T + 20 * MIN);
  await add(owner, playlist.id, [track(6)], T + 21 * MIN);
  await add(guest, playlist.id, [track(7)], T + 22 * MIN);
  entries = (await log(owner, playlist.id)).items;
  assert.deepEqual(summary(entries), [
    ['add', 'bruno.unisce', 1, null], ['add', 'anna.unisce', 1, null], ['add', 'bruno.unisce', 1, null],
    ['add', 'bruno.unisce', 4, null], ['join', 'anna.unisce', 1, 'bruno.unisce'],
  ]);
  // Tipi diversi non si uniscono; due spostamenti sì.
  const [first, second, third] = await items(owner, playlist.id);
  await move(owner, playlist.id, third.id, undefined, T + 30 * MIN);
  await move(owner, playlist.id, second.id, undefined, T + 31 * MIN);
  await remove(owner, playlist.id, [first.id], T + 32 * MIN);
  entries = (await log(owner, playlist.id, '?limit=3')).items;
  assert.deepEqual(summary(entries), [['remove', 'anna.unisce', 1, null], ['move', 'anna.unisce', 2, null], ['add', 'bruno.unisce', 1, null]]);
});

test('chi lo vede: proprietario e collaboratori; gli altri no, nemmeno su una playlist pubblica', async () => {
  const { owner, guest, playlist } = await shared('anna.vede', 'bruno.vede');
  const stranger = await w.account('estraneo.vede');
  await w.call('PUT', `/v1/playlists/${playlist.id}/collaborators/${guest.id}`, null, owner.token);
  await add(guest, playlist.id, [track(1)]);
  assert.equal((await w.call('GET', `/v1/playlists/${playlist.id}/activity`, null, guest.token)).body.items.length, 2);
  assert.equal((await w.call('GET', `/v1/playlists/${playlist.id}/activity`, null, stranger.token)).status, 404, 'privata: nemmeno esiste');
  assert.equal((await w.call('GET', `/v1/playlists/${playlist.id}/activity`, null, null)).status, 401);
  assert.equal((await w.call('POST', `/v1/playlists/${playlist.id}/activity`, {}, owner.token)).status, 405);
  assert.equal((await w.call('GET', '/v1/playlists/non-un-id/activity', null, owner.token)).status, 404);

  await w.call('PATCH', `/v1/playlists/${playlist.id}`, { visibility: 'public' }, owner.token);
  const denied = await w.call('GET', `/v1/playlists/${playlist.id}/activity`, null, stranger.token);
  assert.equal(denied.status, 403);
  assert.equal(denied.body.error, 'forbidden');
  await w.call('PUT', `/v1/playlists/${playlist.id}/follow`, null, stranger.token);
  assert.equal((await w.call('GET', `/v1/playlists/${playlist.id}/activity`, null, stranger.token)).status, 403, 'chi la segue non basta');
  // L'etichetta «aggiunto da» dei brani funziona come prima.
  assert.equal((await items(owner, playlist.id))[0].added_by, guest.id);
});

test('si tengono le ultime 200 righe; le pagine scorrono con il cursore', async () => {
  const { owner, guest, playlist } = await shared('anna.tetto.r', 'bruno.tetto.r');
  await w.call('PUT', `/v1/playlists/${playlist.id}/collaborators/${guest.id}`, null, owner.token);
  // Due persone che si alternano: nessuna riga si unisce all'altra.
  for (let i = 1; i <= 204; i++) await add(i % 2 ? guest : owner, playlist.id, [track(i)], T + i * MIN);
  const rows = (await w.db.prepare('SELECT seq FROM playlist_activity WHERE playlist_id = ?1 ORDER BY seq').bind(playlist.id).all()).results.map((r) => r.seq);
  assert.equal(rows.length, 200);
  assert.equal(rows.at(-1), 205, '204 aggiunte e l’ingresso: 205 righe in tutto');
  assert.equal(rows[0], 6, 'le prime cinque sono andate via');

  const first = await log(owner, playlist.id, '?limit=100');
  assert.equal(first.items.length, 100);
  assert.equal(first.items[0].id, 205);
  assert.equal(first.items[0].tracks[0].title, 'Brano 204');
  const second = await log(owner, playlist.id, `?limit=100&cursor=${first.next_cursor}`);
  assert.equal(second.items.length, 100);
  assert.equal(second.items.at(-1).id, 6);
  assert.equal(second.next_cursor, null);
  assert.equal((await log(owner, playlist.id, '?cursor=zz')).error, 'invalid_cursor');
  assert.equal((await log(owner, playlist.id, '?limit=500')).items.length, 100, 'al massimo 100 per pagina');
});

test('eliminare la playlist toglie il registro; il costo: una scrittura per riga, nessuna per chi lavora da solo', async () => {
  const { owner, guest, playlist } = await shared('anna.elimina.r', 'bruno.elimina.r');
  await w.call('PUT', `/v1/playlists/${playlist.id}/collaborators/${guest.id}`, null, owner.token);
  const many = Array.from({ length: 300 }, (_, i) => track(1000 + i));
  await add(guest, playlist.id, many);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM playlist_activity WHERE playlist_id = ?1').bind(playlist.id).first()).n, 2, '300 brani insieme: una riga, più quella dell’ingresso');
  assert.equal((await log(owner, playlist.id)).items[0].count, 300);
  assert.equal((await w.call('DELETE', `/v1/playlists/${playlist.id}`, null, owner.token)).status, 204);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM playlist_activity WHERE playlist_id = ?1').bind(playlist.id).first()).n, 0);
});

test('un errore nel registro non fa fallire la modifica', async () => {
  const { owner, guest, playlist } = await shared('anna.errore.r', 'bruno.errore.r');
  await w.call('PUT', `/v1/playlists/${playlist.id}/collaborators/${guest.id}`, null, owner.token);
  await w.db.prepare('DROP TABLE playlist_activity').run();
  try {
    assert.equal((await add(guest, playlist.id, [track(1)])).status, 201);
    assert.equal((await items(owner, playlist.id)).length, 1);
  } finally {
    // Rimette la tabella com'era per i test che seguono.
    await w.db.prepare(`CREATE TABLE playlist_activity (
      playlist_id TEXT NOT NULL, seq INTEGER NOT NULL, actor_id TEXT, kind TEXT NOT NULL, subject_id TEXT, data TEXT NOT NULL DEFAULT '{}',
      created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, PRIMARY KEY (playlist_id, seq)) WITHOUT ROWID`).run();
  }
});
