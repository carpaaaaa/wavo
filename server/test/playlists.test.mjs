// Playlist: crearle e cambiarle, chi le vede (privata 404, col link solo per id, pubblica in elenco), collaboratori,
// brani in ordine (aggiungere, togliere, spostare), seguire, copiare, limiti.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, track } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const create = async (who, body) => (await w.call('POST', '/v1/playlists', body, who.token)).body.playlist;
const get = (who, id, query = '') => w.call('GET', `/v1/playlists/${id}${query}`, null, who.token);
const add = (who, id, tracks, extra = {}) => w.call('POST', `/v1/playlists/${id}/items`, { tracks, ...extra }, who.token);
const titles = async (who, id) => (await get(who, id, '?limit=1000')).body.items.map((i) => i.track.title);
const move = (who, id, item, after) => w.call('POST', `/v1/playlists/${id}/items/move`, after === undefined ? { item_id: item } : { item_id: item, after_item: after }, who.token);
const mine = async (who) => (await w.call('GET', '/v1/playlists', null, who.token)).body.items;
const profileLists = async (viewer, owner) => (await w.call('GET', `/v1/users/${owner.handle}/playlists`, null, viewer.token)).body.items;
const names = (n, from = 1) => Array.from({ length: n }, (_, i) => `Brano ${from + i}`);

test('creare, leggere, cambiare, eliminare', async () => {
  const anna = await w.account('anna', { display_name: 'Anna' });
  const res = await w.call('POST', '/v1/playlists', { name: '  Mattina  ', description: 'Per svegliarsi', accent: '#ffaa00' }, anna.token);
  assert.equal(res.status, 201, res.text);
  const p = res.body.playlist;
  assert.match(p.id, /^[0-9a-f-]{36}$/);
  assert.deepEqual(p, {
    id: p.id, name: 'Mattina', description: 'Per svegliarsi', visibility: 'private', collaborative: false, accent: '#FFAA00',
    cover: null, owner: { id: anna.id, handle: 'anna', display_name: 'Anna', avatar: null, accent: null },
    item_count: 0, followers: 0, role: 'owner', pinned: false, created_at: p.created_at, updated_at: p.updated_at, collaborators: [],
  });

  const read = await get(anna, p.id);
  assert.equal(read.status, 200);
  assert.deepEqual(read.body.playlist, p);
  assert.deepEqual(read.body.items, []);
  assert.equal(read.body.next_cursor, null);

  const patched = await w.call('PATCH', `/v1/playlists/${p.id}`, { name: 'Sera', description: '', visibility: 'public', collaborative: true, accent: null, pinned: true }, anna.token);
  assert.equal(patched.status, 200, patched.text);
  assert.equal(patched.body.playlist.name, 'Sera');
  assert.equal(patched.body.playlist.description, '');
  assert.equal(patched.body.playlist.visibility, 'public');
  assert.equal(patched.body.playlist.collaborative, true);
  assert.equal(patched.body.playlist.accent, null);
  assert.equal(patched.body.playlist.pinned, true);
  assert.equal((await mine(anna))[0].pinned, true);
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.counts.playlists, 1);

  for (const [body, error] of [
    [{ name: '' }, 'invalid_name'], [{ name: 'x'.repeat(101) }, 'invalid_name'], [{ description: 'x'.repeat(301) }, 'invalid_description'],
    [{ visibility: 'segreta' }, 'invalid_visibility'], [{ collaborative: 'sì' }, 'invalid_collaborative'], [{ accent: 'blu' }, 'invalid_accent'],
    [{ pinned: 1 }, 'invalid_pinned'],
  ]) {
    assert.equal((await w.call('PATCH', `/v1/playlists/${p.id}`, body, anna.token)).body.error, error);
  }
  assert.equal((await w.call('POST', '/v1/playlists', {}, anna.token)).body.error, 'invalid_name');

  await add(anna, p.id, [track(1), track(2)]);
  assert.equal((await w.call('DELETE', `/v1/playlists/${p.id}`, null, anna.token)).status, 204);
  assert.equal((await get(anna, p.id)).status, 404);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM playlist_items WHERE playlist_id = ?1').bind(p.id).first()).n, 0);
  assert.deepEqual(await mine(anna), []);
});

test('privata: per chi non è proprietario o collaboratore è un 404, non un 403', async () => {
  const anna = await w.account('riservata');
  const bruno = await w.account('curioso');
  const p = await create(anna, { name: 'Solo mia' });
  await add(anna, p.id, [track(1)]);

  for (const res of [
    await get(bruno, p.id),
    await w.call('PATCH', `/v1/playlists/${p.id}`, { name: 'Presa' }, bruno.token),
    await w.call('DELETE', `/v1/playlists/${p.id}`, null, bruno.token),
    await add(bruno, p.id, [track(9)]),
    await w.call('DELETE', `/v1/playlists/${p.id}/items`, { item_ids: ['x'] }, bruno.token),
    await move(bruno, p.id, 'x'),
    await w.call('PUT', `/v1/playlists/${p.id}/follow`, null, bruno.token),
    await w.call('POST', `/v1/playlists/${p.id}/copy`, null, bruno.token),
    await w.call('PUT', `/v1/playlists/${p.id}/collaborators/${bruno.id}`, null, bruno.token),
    await w.raw(`/v1/playlists/${p.id}/cover`, { method: 'PUT', headers: { authorization: `Bearer ${bruno.token}` }, body: new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1]) })
      .then(async (raw) => ({ status: raw.status, body: await raw.json() })),
  ]) {
    assert.equal(res.status, 404);
    if (res.body) assert.equal(res.body.error, 'not_found');
  }
  assert.equal((await get(bruno, crypto.randomUUID())).status, 404, 'uguale a una che non esiste');
  assert.deepEqual(await profileLists(bruno, anna), []);
  assert.deepEqual(await mine(bruno), []);
  assert.deepEqual(await titles(anna, p.id), ['Brano 1'], 'niente è cambiato');
});

test('col link: si legge con l’id ma non compare in nessun elenco; pubblica: sul profilo', async () => {
  const anna = await w.account('condivide');
  const bruno = await w.account('riceve');
  const link = await create(anna, { name: 'Col link', visibility: 'link' });
  const pub = await create(anna, { name: 'Pubblica', visibility: 'public' });
  await create(anna, { name: 'Privata' });
  await add(anna, link.id, [track(1)]);

  const read = await get(bruno, link.id);
  assert.equal(read.status, 200);
  assert.equal(read.body.playlist.role, 'viewer');
  assert.equal(read.body.playlist.pinned, false);
  assert.deepEqual(read.body.items.map((i) => i.track.title), ['Brano 1']);

  assert.deepEqual((await profileLists(bruno, anna)).map((p) => p.name), ['Pubblica'], 'sul profilo solo quella pubblica');
  assert.deepEqual((await profileLists(anna, anna)).map((p) => p.name), ['Pubblica'], 'anche per chi la possiede: il profilo è la vista pubblica');
  assert.equal((await mine(anna)).length, 3);

  // Quella col link non si segue; quella pubblica sì. Chi la vede soltanto non la cambia.
  assert.equal((await w.call('PUT', `/v1/playlists/${link.id}/follow`, null, bruno.token)).body.error, 'not_public');
  assert.equal((await w.call('PATCH', `/v1/playlists/${link.id}`, { name: 'Presa' }, bruno.token)).status, 403);
  assert.equal((await add(bruno, pub.id, [track(5)])).status, 403);
  assert.equal((await w.call('DELETE', `/v1/playlists/${pub.id}`, null, bruno.token)).status, 403);

  // show_playlists spento: sul profilo non compaiono, ma con l'id si leggono ancora.
  await w.call('PATCH', '/v1/me', { privacy: { show_playlists: false } }, anna.token);
  assert.deepEqual(await profileLists(bruno, anna), []);
  assert.equal((await get(bruno, pub.id)).status, 200);
  assert.deepEqual((await profileLists(anna, anna)).map((p) => p.name), ['Pubblica'], 'le proprie si vedono sempre');

  // Tornata privata: chi aveva il link non la vede più.
  await w.call('PATCH', `/v1/playlists/${link.id}`, { visibility: 'private' }, anna.token);
  assert.equal((await get(bruno, link.id)).status, 404);
});

test('brani: aggiungere in fondo, in cima, dopo un brano; ogni brano dice chi l’ha aggiunto e quando', async () => {
  const anna = await w.account('ordine');
  const p = await create(anna, { name: 'Ordine' });
  const first = await add(anna, p.id, [track(1), track(2), track(3)]);
  assert.equal(first.status, 201, first.text);
  assert.equal(first.body.items.length, 3);
  const [i1, i2, i3] = first.body.items;
  assert.deepEqual(Object.keys(i1).sort(), ['added_at', 'added_by', 'id', 'track']);
  assert.equal(i1.added_by, anna.id);
  assert.ok(Date.now() - i1.added_at < 5000);
  assert.deepEqual(i1.track, track(1), 'l’istantanea torna uguale');

  await add(anna, p.id, [track(4)]);
  assert.deepEqual(await titles(anna, p.id), names(4), 'senza after_item: in fondo');
  await add(anna, p.id, [track(5), track(6)], { after_item: i1.id });
  assert.deepEqual(await titles(anna, p.id), ['Brano 1', 'Brano 5', 'Brano 6', 'Brano 2', 'Brano 3', 'Brano 4'], 'dopo un brano, nell’ordine dato');
  await add(anna, p.id, [track(7)], { after_item: null });
  assert.equal((await titles(anna, p.id))[0], 'Brano 7', 'after_item null: in cima');

  const read = await get(anna, p.id);
  assert.equal(read.body.playlist.item_count, 7);
  assert.deepEqual(read.body.items.find((i) => i.id === i2.id), i2);

  // Lo stesso brano due volte: due elementi distinti.
  await add(anna, p.id, [track(1)]);
  assert.equal((await titles(anna, p.id)).filter((t) => t === 'Brano 1').length, 2);

  const missing = await add(anna, p.id, [track(8)], { after_item: 'non-esiste' });
  assert.equal(missing.status, 404);
  assert.equal(missing.body.error, 'item_not_found');
  assert.equal((await add(anna, p.id, [])).body.error, 'invalid_tracks');
  assert.equal((await add(anna, p.id, [{ key: 'k' }])).body.error, 'invalid_track');
  assert.equal((await add(anna, p.id, [track(1)], { after_item: 5 })).body.error, 'invalid_after_item');
  assert.ok(i3.id !== i2.id);
});

test('togliere e spostare tengono l’ordine giusto', async () => {
  const anna = await w.account('sposta');
  const p = await create(anna, { name: 'Sposta' });
  const items = (await add(anna, p.id, Array.from({ length: 6 }, (_, i) => track(i + 1)))).body.items;
  const id = (n) => items[n - 1].id;

  assert.equal((await move(anna, p.id, id(6), id(1))).status, 204);
  assert.deepEqual(await titles(anna, p.id), ['Brano 1', 'Brano 6', 'Brano 2', 'Brano 3', 'Brano 4', 'Brano 5']);
  assert.equal((await move(anna, p.id, id(3))).status, 204);
  assert.deepEqual(await titles(anna, p.id), ['Brano 3', 'Brano 1', 'Brano 6', 'Brano 2', 'Brano 4', 'Brano 5'], 'senza after_item: in cima');
  await move(anna, p.id, id(3), id(5));
  assert.deepEqual(await titles(anna, p.id), ['Brano 1', 'Brano 6', 'Brano 2', 'Brano 4', 'Brano 5', 'Brano 3'], 'in fondo');
  await move(anna, p.id, id(6), id(1));
  assert.deepEqual(await titles(anna, p.id), ['Brano 1', 'Brano 6', 'Brano 2', 'Brano 4', 'Brano 5', 'Brano 3'], 'già lì: non cambia');
  await move(anna, p.id, id(1), null);
  assert.equal((await titles(anna, p.id))[0], 'Brano 1');

  assert.equal((await move(anna, p.id, id(1), id(1))).body.error, 'invalid_after_item');
  assert.equal((await move(anna, p.id, 'non-esiste', id(1))).body.error, 'item_not_found');
  assert.equal((await move(anna, p.id, id(1), 'non-esiste')).body.error, 'item_not_found');

  const removed = await w.call('DELETE', `/v1/playlists/${p.id}/items`, { item_ids: [id(6), id(4), 'non-esiste'] }, anna.token);
  assert.equal(removed.status, 204);
  assert.deepEqual(await titles(anna, p.id), ['Brano 1', 'Brano 2', 'Brano 5', 'Brano 3']);
  assert.equal((await get(anna, p.id)).body.playlist.item_count, 4);
  assert.equal((await w.call('DELETE', `/v1/playlists/${p.id}/items`, { item_ids: [] }, anna.token)).body.error, 'invalid_item_ids');

  // Un brano di un'altra playlist non si tocca da qui.
  const other = await create(anna, { name: 'Altra' });
  const foreign = (await add(anna, other.id, [track(50)])).body.items[0];
  await w.call('DELETE', `/v1/playlists/${p.id}/items`, { item_ids: [foreign.id] }, anna.token);
  assert.deepEqual(await titles(anna, other.id), ['Brano 50']);
  assert.equal((await move(anna, p.id, foreign.id)).status, 404);
});

test('tanti inserimenti nello stesso punto: quando lo spazio fra due posizioni finisce la playlist si rinumera', async () => {
  const anna = await w.account('fitta');
  const p = await create(anna, { name: 'Fitta' });
  const [a, b] = (await add(anna, p.id, [track(1), track(2)])).body.items;
  // Ogni inserimento dopo il primo brano dimezza lo spazio: 70 volte lo esauriscono più di una volta.
  for (let i = 0; i < 70; i++) assert.equal((await add(anna, p.id, [track(100 + i)], { after_item: a.id })).status, 201);
  const order = await titles(anna, p.id);
  assert.equal(order.length, 72);
  assert.equal(order[0], 'Brano 1');
  assert.equal(order[71], 'Brano 2');
  assert.deepEqual(order.slice(1, 71), Array.from({ length: 70 }, (_, i) => `Brano ${169 - i}`), 'l’ultimo inserito sta subito dopo il primo');
  const positions = (await w.db.prepare('SELECT position FROM playlist_items WHERE playlist_id = ?1 ORDER BY position').bind(p.id).all()).results.map((r) => r.position);
  assert.equal(new Set(positions).size, 72, 'nessuna posizione doppia');
  assert.ok(b.id);
});

test('pagine dei brani: cursore fino in fondo nell’ordine giusto', async () => {
  const anna = await w.account('lunga');
  const p = await create(anna, { name: 'Lunga' });
  await add(anna, p.id, Array.from({ length: 25 }, (_, i) => track(i + 1)));
  const seen = [];
  let cursor = null;
  do {
    const res = (await get(anna, p.id, `?limit=10${cursor ? `&cursor=${cursor}` : ''}`)).body;
    assert.equal(res.playlist.item_count, 25);
    seen.push(...res.items.map((i) => i.track.title));
    cursor = res.next_cursor;
  } while (cursor);
  assert.deepEqual(seen, names(25));
});

test('collaboratori: solo fra amici, vedono la privata, cambiano i brani finché è a più mani', async () => {
  const anna = await w.account('capo');
  const bruno = await w.account('collabora');
  const carla = await w.account('non.amica');
  await w.befriend(anna, bruno);
  const p = await create(anna, { name: 'A più mani', collaborative: true });
  const [mineItem] = (await add(anna, p.id, [track(1)])).body.items;
  const col = (who, user, method = 'PUT') => w.call(method, `/v1/playlists/${p.id}/collaborators/${user.id}`, null, who.token);

  const notFriend = await col(anna, carla);
  assert.equal(notFriend.status, 403);
  assert.equal(notFriend.body.error, 'not_friends');
  assert.equal((await col(anna, anna)).body.error, 'self_collaborator');
  assert.equal((await get(bruno, p.id)).status, 404, 'prima di essere aggiunto non la vede');

  assert.equal((await col(anna, bruno)).status, 204);
  assert.equal((await col(anna, bruno)).status, 204, 'aggiungerlo due volte non cambia niente');
  const seen = await get(bruno, p.id);
  assert.equal(seen.status, 200);
  assert.equal(seen.body.playlist.role, 'collaborator');
  assert.deepEqual(seen.body.playlist.collaborators.map((u) => u.handle), ['collabora']);
  assert.deepEqual((await mine(bruno)).map((x) => [x.name, x.role]), [['A più mani', 'collaborator']]);

  // Aggiunge, sposta, toglie (anche i brani degli altri); ogni brano ricorda chi l'ha aggiunto.
  const added = await add(bruno, p.id, [track(2), track(3)]);
  assert.equal(added.status, 201);
  assert.equal(added.body.items[0].added_by, bruno.id);
  assert.equal((await move(bruno, p.id, added.body.items[1].id, null)).status, 204);
  assert.deepEqual(await titles(anna, p.id), ['Brano 3', 'Brano 1', 'Brano 2']);
  const who = (await get(anna, p.id)).body.items.map((i) => i.added_by);
  assert.deepEqual(who, [bruno.id, anna.id, bruno.id]);
  assert.equal((await w.call('DELETE', `/v1/playlists/${p.id}/items`, { item_ids: [mineItem.id] }, bruno.token)).status, 204);
  assert.deepEqual(await titles(anna, p.id), ['Brano 3', 'Brano 2']);

  // Ma non la rinomina, non la elimina, non cambia la copertina, non aggiunge altri collaboratori.
  assert.equal((await w.call('PATCH', `/v1/playlists/${p.id}`, { name: 'Mia' }, bruno.token)).status, 403);
  assert.equal((await w.call('DELETE', `/v1/playlists/${p.id}`, null, bruno.token)).status, 403);
  assert.equal((await col(bruno, carla)).status, 403);
  assert.equal((await w.call('PUT', `/v1/playlists/${p.id}/follow`, null, bruno.token)).body.error, 'own_playlist');

  // Spenta «a più mani»: la vede ancora, ma non cambia più i brani.
  await w.call('PATCH', `/v1/playlists/${p.id}`, { collaborative: false }, anna.token);
  assert.equal((await get(bruno, p.id)).status, 200);
  assert.equal((await add(bruno, p.id, [track(9)])).status, 403);
  assert.equal((await move(bruno, p.id, added.body.items[0].id, null)).status, 403);

  // Tolto dal proprietario: torna a non vederla.
  assert.equal((await col(carla, bruno, 'DELETE')).status, 404, 'un estraneo non può togliere nessuno');
  assert.equal((await col(anna, bruno, 'DELETE')).status, 204);
  assert.equal((await get(bruno, p.id)).status, 404);
  assert.deepEqual(await mine(bruno), []);
});

test('un collaboratore può andarsene da solo; finita l’amicizia finisce anche la collaborazione', async () => {
  const anna = await w.account('titolare');
  const bruno = await w.account('se.ne.va');
  const carla = await w.account('ex.amica');
  await w.befriend(anna, bruno);
  await w.befriend(anna, carla);
  const p = await create(anna, { name: 'Condivisa', collaborative: true });
  await w.call('PUT', `/v1/playlists/${p.id}/collaborators/${bruno.id}`, null, anna.token);
  await w.call('PUT', `/v1/playlists/${p.id}/collaborators/${carla.id}`, null, anna.token);

  assert.equal((await w.call('DELETE', `/v1/playlists/${p.id}/collaborators/${carla.id}`, null, bruno.token)).status, 403, 'non può togliere un altro');
  assert.equal((await w.call('DELETE', `/v1/playlists/${p.id}/collaborators/${bruno.id}`, null, bruno.token)).status, 204);
  assert.equal((await get(bruno, p.id)).status, 404);

  assert.equal((await get(carla, p.id)).status, 200);
  await w.call('DELETE', `/v1/friends/${carla.id}`, null, anna.token);
  assert.equal((await get(carla, p.id)).status, 404, 'si collabora solo fra amici');
  assert.deepEqual((await get(anna, p.id)).body.playlist.collaborators, []);
});

test('seguire: solo le pubbliche; compaiono fra le mie; se smette di essere pubblica non la seguo più', async () => {
  const anna = await w.account('autrice');
  const bruno = await w.account('segue');
  const p = await create(anna, { name: 'Da seguire', visibility: 'public' });
  const follow = (who, method = 'PUT') => w.call(method, `/v1/playlists/${p.id}/follow`, null, who.token);

  assert.equal((await follow(anna)).body.error, 'own_playlist');
  assert.equal((await follow(bruno)).status, 204);
  assert.equal((await follow(bruno)).status, 204, 'due volte non conta due volte');
  const seen = (await get(bruno, p.id)).body.playlist;
  assert.equal(seen.role, 'follower');
  assert.equal(seen.followers, 1);
  assert.deepEqual((await mine(bruno)).map((x) => [x.name, x.role]), [['Da seguire', 'follower']]);
  assert.equal((await profileLists(bruno, anna))[0].role, 'follower');
  // Chi segue non cambia niente.
  assert.equal((await add(bruno, p.id, [track(1)])).status, 403);

  assert.equal((await follow(bruno, 'DELETE')).status, 204);
  assert.deepEqual(await mine(bruno), []);
  assert.equal((await get(anna, p.id)).body.playlist.followers, 0);

  await follow(bruno);
  await w.call('PATCH', `/v1/playlists/${p.id}`, { visibility: 'link' }, anna.token);
  assert.deepEqual(await mine(bruno), [], 'non è più pubblica: non la segue più');
  assert.equal((await get(bruno, p.id)).body.playlist.role, 'viewer');
  assert.equal((await get(anna, p.id)).body.playlist.followers, 0);
});

test('copiare: una copia privata, mia, con gli stessi brani nello stesso ordine', async () => {
  const anna = await w.account('originale');
  const bruno = await w.account('copia');
  const p = await create(anna, { name: 'Originale', description: 'Da copiare', visibility: 'link', accent: '#112233' });
  await add(anna, p.id, [track(3), track(1), track(2)]);

  const res = await w.call('POST', `/v1/playlists/${p.id}/copy`, null, bruno.token);
  assert.equal(res.status, 201, res.text);
  const copy = res.body.playlist;
  assert.notEqual(copy.id, p.id);
  assert.equal(copy.name, 'Originale');
  assert.equal(copy.description, 'Da copiare');
  assert.equal(copy.visibility, 'private');
  assert.equal(copy.collaborative, false);
  assert.equal(copy.owner.handle, 'copia');
  assert.equal(copy.role, 'owner');
  assert.equal(copy.item_count, 3);
  assert.equal(copy.cover, null);
  const items = (await get(bruno, copy.id)).body.items;
  assert.deepEqual(items.map((i) => i.track.title), ['Brano 3', 'Brano 1', 'Brano 2']);
  assert.ok(items.every((i) => i.added_by === bruno.id), 'nella copia i brani li ha aggiunti chi ha copiato');
  const originalIds = (await get(anna, p.id)).body.items.map((i) => i.id);
  assert.ok(items.every((i) => !originalIds.includes(i.id)), 'elementi nuovi, non gli stessi');
  assert.equal((await get(anna, copy.id)).status, 404, 'la copia è privata');

  // Cambiare la copia non tocca l'originale. Con un nome proprio.
  await add(bruno, copy.id, [track(9)]);
  assert.equal((await titles(anna, p.id)).length, 3);
  const named = await w.call('POST', `/v1/playlists/${p.id}/copy`, { name: 'La mia versione' }, bruno.token);
  assert.equal(named.body.playlist.name, 'La mia versione');
  // Anche una propria si può copiare.
  assert.equal((await w.call('POST', `/v1/playlists/${p.id}/copy`, null, anna.token)).status, 201);
});

test('limiti: 500 brani per richiesta, 10.000 per playlist, 2.000 playlist per account', async () => {
  const anna = await w.account('esagera');
  const p = await create(anna, { name: 'Grande' });
  const many = await add(anna, p.id, Array.from({ length: 501 }, (_, i) => track(i)));
  assert.equal(many.status, 400);
  assert.equal(many.body.error, 'too_many');

  // 500 brani vicini ai 2 kB l'uno: un corpo sopra i 256 kB, più di un parametro di D1.
  const big = Array.from({ length: 500 }, (_, i) => track(i, { note: 'n'.repeat(1700) }));
  const ok = await add(anna, p.id, big);
  assert.equal(ok.status, 201, ok.text.slice(0, 200));
  assert.equal(ok.body.items.length, 500);
  const back = (await get(anna, p.id, '?limit=1000')).body;
  assert.equal(back.playlist.item_count, 500);
  assert.deepEqual(back.items.map((i) => i.track), big);

  // Riempita a mano fino a 9.999: ne entra ancora uno, poi basta.
  await w.db
    .prepare(
      `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 9499)
       INSERT INTO playlist_items (id, playlist_id, position, track, added_by, added_at) SELECT 'riempi-' || i, ?1, 1000000 + i, '{"key":"k","title":"t"}', ?2, 1 FROM n`,
    )
    .bind(p.id, anna.id)
    .run();
  await w.db.prepare('UPDATE playlists SET item_count = 9999 WHERE id = ?1').bind(p.id).run();
  const two = await add(anna, p.id, [track(1), track(2)]);
  assert.equal(two.status, 403);
  assert.equal(two.body.error, 'playlist_full');
  assert.equal((await add(anna, p.id, [track(1)])).status, 201);
  assert.equal((await add(anna, p.id, [track(2)])).body.error, 'playlist_full');
  assert.equal((await get(anna, p.id)).body.playlist.item_count, 10_000);

  await w.db
    .prepare(
      `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1999)
       INSERT INTO playlists (id, owner_id, name, created_at, updated_at) SELECT 'riempi-' || i, ?1, 'Riempimento', 1, 1 FROM n`,
    )
    .bind(anna.id)
    .run();
  const full = await w.call('POST', '/v1/playlists', { name: 'Una di troppo' }, anna.token);
  assert.equal(full.status, 403);
  assert.equal(full.body.error, 'playlists_full');
  assert.equal((await w.call('POST', `/v1/playlists/${p.id}/copy`, null, anna.token)).body.error, 'playlists_full');
});

test('elenco delle mie: a pagine, dalla più aggiornata', async () => {
  const anna = await w.account('tante');
  for (let i = 1; i <= 5; i++) {
    const p = await create(anna, { name: `Lista ${i}` });
    await w.db.prepare('UPDATE playlists SET updated_at = ?2 WHERE id = ?1').bind(p.id, 1000 * i).run();
  }
  const first = (await w.call('GET', '/v1/playlists?limit=2', null, anna.token)).body;
  assert.deepEqual(first.items.map((p) => p.name), ['Lista 5', 'Lista 4']);
  const second = (await w.call('GET', `/v1/playlists?limit=2&cursor=${first.next_cursor}`, null, anna.token)).body;
  assert.deepEqual(second.items.map((p) => p.name), ['Lista 3', 'Lista 2']);
  const third = (await w.call('GET', `/v1/playlists?limit=2&cursor=${second.next_cursor}`, null, anna.token)).body;
  assert.deepEqual(third.items.map((p) => p.name), ['Lista 1']);
  assert.equal(third.next_cursor, null);
  assert.ok(!('collaborators' in first.items[0]), 'negli elenchi non ci sono i collaboratori');
});
