// Scoperta delle playlist pubbliche: ricerca per nome e descrizione, ordine (più seguite, poi più aggiornate),
// pagine, ruolo di chi cerca, privacy (show_playlists, blocchi), figura del primo brano, le più seguite.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, track } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const create = async (who, body) => {
  const res = await w.call('POST', '/v1/playlists', body, who.token);
  assert.equal(res.status, 201, res.text);
  return res.body.playlist;
};
const search = (who, q, extra = '') => w.call('GET', `/v1/playlists/search?q=${encodeURIComponent(q)}${extra}`, null, who.token);
const found = async (who, q) => {
  const res = await search(who, q, '&limit=50');
  assert.equal(res.status, 200, res.text);
  return res.body.items;
};
const ids = (items) => items.map((p) => p.id);
// Il numero di chi segue, scritto a mano: creare decine di account per seguirle davvero non serve a niente qui.
const setFollowers = (id, n, updatedAt = null) =>
  w.db.prepare('UPDATE playlists SET followers = ?2, updated_at = coalesce(?3, updated_at) WHERE id = ?1').bind(id, n, updatedAt).run();
// Una parola che vale solo per una prova: le prove dello stesso file condividono il database.
let words = 0;
const word = () => `zq${(++words).toString(36)}x${Date.now().toString(36).slice(-3)}`;

test('per nome e per descrizione, senza maiuscole; mai le private né quelle col link', async () => {
  const anna = await w.account('anna', { display_name: 'Anna' });
  const ben = await w.account('ben');
  const k = word();
  const byName = await create(anna, { name: `Notte ${k.toUpperCase()}`, visibility: 'public' });
  const byText = await create(anna, { name: 'Sabato', description: `Per le sere ${k}`, visibility: 'public' });
  await create(anna, { name: `Privata ${k}`, visibility: 'private' });
  await create(anna, { name: `Col link ${k}`, visibility: 'link' });

  const items = await found(ben, k);
  assert.deepEqual(new Set(ids(items)), new Set([byName.id, byText.id]));
  const item = items.find((p) => p.id === byName.id);
  // La stessa forma degli altri elenchi di playlist, con in più la figura del primo brano.
  assert.deepEqual(item, {
    id: byName.id, name: `Notte ${k.toUpperCase()}`, description: '', visibility: 'public', collaborative: false, accent: null, cover: null,
    owner: { id: anna.id, handle: 'anna', display_name: 'Anna', avatar: null, accent: null },
    item_count: 0, followers: 0, role: 'viewer', pinned: false, created_at: item.created_at, updated_at: item.updated_at, artwork: null,
  });
  assert.equal((await search(ben, k)).body.next_cursor, null);
  // Spazi in più e maiuscole non contano.
  assert.equal((await found(ben, `  ${k.toUpperCase()}  `)).length, 2);
  assert.deepEqual(ids(await found(ben, `notte ${k}`)), [byName.id]);
  assert.deepEqual(ids(await found(ben, `notte   ${k}`)), [byName.id]);
});

test('meno di 2 caratteri o più di 100: elenco vuoto, senza errore; i caratteri jolly valgono per sé', async () => {
  const cara = await w.account('cara');
  await create(cara, { name: 'a%b_c\\d', visibility: 'public' });
  await create(cara, { name: 'axbyc', visibility: 'public' });
  for (const q of ['', ' ', 'a', ' a ', 'x'.repeat(101)]) {
    const res = await search(cara, q);
    assert.equal(res.status, 200, res.text);
    assert.deepEqual(res.body, { items: [], next_cursor: null });
  }
  assert.equal((await w.call('GET', '/v1/playlists/search', null, cara.token)).body.items.length, 0);
  // % e _ non sono jolly: "a%b" trova solo la playlist che li contiene davvero.
  assert.deepEqual((await found(cara, 'a%b_c')).map((p) => p.name), ['a%b_c\\d']);
  assert.deepEqual((await found(cara, '_c\\')).map((p) => p.name), ['a%b_c\\d']);
  // Una domanda lunga, con lettere accentate (oltre i 50 byte di un LIKE), funziona.
  const long = `èèèèèèèèèèèèèèèèèèèèèèèèèèèèèèèè ${word()}`;
  const p = await create(cara, { name: long, visibility: 'public' });
  assert.deepEqual(ids(await found(cara, long)), [p.id]);
  // Le maiuscole accentate: SQLite non le abbassa, quindi il nome scritto com'è si trova (e le lettere ASCII
  // continuano a non badare alle maiuscole).
  const k = word();
  const summer = await create(cara, { name: `Été à Paris ${k}`, visibility: 'public' });
  assert.deepEqual(ids(await found(cara, `Été à Paris ${k}`)), [summer.id]);
  assert.deepEqual(ids(await found(cara, `Été à PARIS ${k.toUpperCase()}`)), [summer.id]);
  assert.deepEqual(ids(await found(cara, `à paris ${k}`)), [summer.id]);
});

test('ordine: più seguite prima, poi le più aggiornate; pagine col cursore fino in fondo', async () => {
  const dani = await w.account('dani');
  const eva = await w.account('eva');
  const k = word();
  const made = [];
  for (let i = 0; i < 7; i++) made.push(await create(dani, { name: `${k} ${i}`, visibility: 'public' }));
  // Seguaci: 5, 3, 3, 3, 0, 0, 0. A parità, la più aggiornata prima; a parità anche di data, l'id.
  await setFollowers(made[0].id, 3, 1000);
  await setFollowers(made[1].id, 5, 500);
  await setFollowers(made[2].id, 3, 2000);
  await setFollowers(made[3].id, 3, 2000);
  await setFollowers(made[4].id, 0, 3000);
  await setFollowers(made[5].id, 0, 4000);
  await setFollowers(made[6].id, 0, 4000);
  const tie = (a, b) => (a.id < b.id ? [a.id, b.id] : [b.id, a.id]);
  const expected = [made[1].id, ...tie(made[2], made[3]), made[0].id, ...tie(made[5], made[6]), made[4].id];
  assert.deepEqual(ids(await found(eva, k)), expected);

  const seen = [];
  let cursor = null;
  let pages = 0;
  do {
    const res = await search(eva, k, `&limit=3${cursor ? `&cursor=${cursor}` : ''}`);
    assert.equal(res.status, 200, res.text);
    assert.ok(res.body.items.length <= 3);
    seen.push(...ids(res.body.items));
    cursor = res.body.next_cursor;
    pages += 1;
  } while (cursor && pages < 10);
  assert.deepEqual(seen, expected);
  assert.equal(pages, 3);

  assert.equal((await search(eva, k, '&cursor=nonvalido')).body.error, 'invalid_cursor');
  assert.equal((await search(eva, k, '&limit=0')).body.error, 'invalid_limit');
  // Oltre il massimo si ferma a 50.
  assert.equal((await search(eva, k, '&limit=500')).status, 200);
});

test('il ruolo di chi cerca: proprietario, collaboratore, chi la segue, chi la guarda', async () => {
  const fede = await w.account('fede');
  const gio = await w.account('gio');
  const ugo = await w.account('ugo');
  await w.befriend(fede, gio);
  const k = word();
  const p = await create(fede, { name: `Insieme ${k}`, visibility: 'public', collaborative: true });
  assert.equal((await w.call('PUT', `/v1/playlists/${p.id}/collaborators/${gio.id}`, null, fede.token)).status, 204);

  assert.equal((await found(fede, k))[0].role, 'owner');
  assert.equal((await found(gio, k))[0].role, 'collaborator');
  assert.equal((await found(ugo, k))[0].role, 'viewer');
  assert.equal((await w.call('PUT', `/v1/playlists/${p.id}/follow`, null, ugo.token)).status, 204);
  const followed = (await found(ugo, k))[0];
  assert.equal(followed.role, 'follower');
  assert.equal(followed.followers, 1);
  // Chi la segue la trova anche fra le sue.
  assert.ok(ids((await w.call('GET', '/v1/playlists', null, ugo.token)).body.items).includes(p.id));
});

test('privacy: chi non mostra le playlist sul profilo non compare (tranne a se stesso); i blocchi nascondono nei due versi', async () => {
  const ivo = await w.account('ivo');
  const lea = await w.account('lea');
  const max = await w.account('max');
  const k = word();
  const p = await create(ivo, { name: `Nascosta ${k}`, visibility: 'public' });
  assert.deepEqual(ids(await found(lea, k)), [p.id]);

  const hide = await w.call('PATCH', '/v1/me', { privacy: { show_playlists: false } }, ivo.token);
  assert.equal(hide.status, 200, hide.text);
  assert.deepEqual(await found(lea, k), []);
  assert.deepEqual(ids(await found(ivo, k)), [p.id]);
  await w.call('PATCH', '/v1/me', { privacy: { show_playlists: true } }, ivo.token);
  assert.deepEqual(ids(await found(lea, k)), [p.id]);

  // Chi blocca non vede più le playlist dell'altro, e l'altro non vede le sue.
  const q = await create(max, { name: `Di max ${k}`, visibility: 'public' });
  assert.equal((await w.call('POST', '/v1/blocks', { user_id: max.id }, ivo.token)).status, 204);
  assert.deepEqual(ids(await found(ivo, k)), [p.id]);
  assert.deepEqual(ids(await found(max, k)), [q.id]);
  assert.deepEqual(new Set(ids(await found(lea, k))), new Set([p.id, q.id]));
  await w.call('DELETE', `/v1/blocks/${max.id}`, null, ivo.token);
  assert.deepEqual(new Set(ids(await found(max, k))), new Set([p.id, q.id]));

  // Quando smette di essere pubblica non si trova più.
  await w.call('PATCH', `/v1/playlists/${p.id}`, { visibility: 'link' }, ivo.token);
  assert.deepEqual(ids(await found(lea, k)), [q.id]);
});

test('figura: la copertina scelta resta in cover; artwork è quella del primo brano che ne ha una sul web', async () => {
  const nico = await w.account('nico');
  const olga = await w.account('olga');
  const k = word();
  const p = await create(nico, { name: `Figure ${k}`, visibility: 'public' });
  await w.call('POST', `/v1/playlists/${p.id}/items`, {
    tracks: [
      track(1),
      track(2, { artwork: 'file:///Users/nico/copertina.jpg' }),
      track(3, { artwork: 'https://cdn.example.com/tre.jpg' }),
      track(4, { artwork: 'https://cdn.example.com/quattro.jpg' }),
    ],
  }, nico.token);
  const item = (await found(olga, k))[0];
  assert.equal(item.artwork, 'https://cdn.example.com/tre.jpg');
  assert.equal(item.item_count, 4);
  assert.equal(item.cover, null);
  // Spostato in cima il quarto brano, la figura segue l'ordine nuovo.
  const items = (await w.call('GET', `/v1/playlists/${p.id}`, null, nico.token)).body.items;
  await w.call('POST', `/v1/playlists/${p.id}/items/move`, { item_id: items[3].id, after_item: null }, nico.token);
  assert.equal((await found(olga, k))[0].artwork, 'https://cdn.example.com/quattro.jpg');
});

test('le più seguite: solo pubbliche degli altri, con almeno un brano, con lo stesso ordine e le pagine', async () => {
  const pia = await w.account('pia');
  const rob = await w.account('rob');
  const k = word();
  const top = await create(pia, { name: `Prima ${k}`, visibility: 'public' });
  const second = await create(pia, { name: `Seconda ${k}`, visibility: 'public' });
  const empty = await create(pia, { name: `Vuota ${k}`, visibility: 'public' });
  const hidden = await create(pia, { name: `Col link ${k}`, visibility: 'link' });
  const own = await create(rob, { name: `Mia ${k}`, visibility: 'public' });
  for (const p of [top, second, hidden, own]) await w.call('POST', `/v1/playlists/${p.id}/items`, { tracks: [track(1)] }, p === own ? rob.token : pia.token);
  await setFollowers(top.id, 900_000);
  await setFollowers(second.id, 800_000);
  await setFollowers(own.id, 950_000);
  await setFollowers(empty.id, 990_000);

  const res = await w.call('GET', '/v1/playlists/popular?limit=2', null, rob.token);
  assert.equal(res.status, 200, res.text);
  assert.deepEqual(ids(res.body.items), [top.id, second.id]);
  assert.equal(res.body.items[0].role, 'viewer');
  assert.ok(res.body.next_cursor);
  const rest = await w.call('GET', `/v1/playlists/popular?limit=50&cursor=${res.body.next_cursor}`, null, rob.token);
  const all = [...ids(res.body.items), ...ids(rest.body.items)];
  assert.ok(!all.includes(own.id) && !all.includes(empty.id) && !all.includes(hidden.id));
  assert.equal(new Set(all).size, all.length);
  // Per chi ha fatto «Mia» invece c'è, e la sua non ci finisce.
  assert.ok(ids((await w.call('GET', '/v1/playlists/popular?limit=50', null, pia.token)).body.items).includes(own.id));
});

test('serve una sessione; solo GET; non toglie nulla alle rotte della playlist sola', async () => {
  const sara = await w.account('sara');
  assert.equal((await w.call('GET', '/v1/playlists/search?q=ab')).status, 401);
  assert.equal((await w.call('GET', '/v1/playlists/popular')).status, 401);
  assert.equal((await w.call('POST', '/v1/playlists/search?q=ab', {}, sara.token)).status, 405);
  assert.equal((await w.call('DELETE', '/v1/playlists/popular', null, sara.token)).status, 405);
  const p = await create(sara, { name: 'Ancora qui' });
  assert.equal((await w.call('GET', `/v1/playlists/${p.id}`, null, sara.token)).status, 200);
});
