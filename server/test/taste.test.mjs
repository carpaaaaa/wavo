// I gusti condivisi: impostazione accesa di base per gli account nuovi (spenta per quelli di prima), controlli stretti
// sulla sintesi, visibile solo agli amici, cancellata quando si spegne, elenco paginato degli amici.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, at } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const patch = (who, body, headers) => w.call('PATCH', '/v1/me', body, who.token, headers);
const turnOn = (who) => patch(who, { privacy: { share_taste: true } });
const sample = () => ({
  top_artists: [{ name: 'Daft Punk', weight: 1 }, { name: 'Justice', weight: 0.6 }, { name: 'Moderat', weight: 0.25 }],
  top_genres: [{ name: 'Electro', weight: 1 }, { name: 'Pop', weight: 0.4 }],
});

test('un account nuovo nasce con la condivisione accesa, ma senza sintesi finché il client non la manda', async () => {
  const anna = await w.account('t_base');
  const me = await w.call('GET', '/v1/me', null, anna.token);
  assert.equal(me.body.user.privacy.share_taste, true);
  assert.equal(me.body.user.taste, null);
  assert.equal((await w.db.prepare('SELECT share_taste FROM users WHERE id = ?1').bind(anna.id).first()).share_taste, 1);
  // la sintesi si manda subito, senza accendere niente
  const sent = await patch(anna, { taste: sample() });
  assert.equal(sent.status, 200, sent.text);
  assert.equal(sent.body.user.taste.top_artists[0].name, 'Daft Punk');
});

test('un account di prima (la colonna di base) resta spento: niente si accende da solo', async () => {
  const now = Date.now();
  const id = crypto.randomUUID();
  // come gli account nati prima del cambio: la riga senza share_taste prende il valore di base della colonna, 0
  await w.db
    .prepare(`INSERT INTO users (id, email, email_verified, password_hash, handle, display_name, name_key, created_at, updated_at)
              VALUES (?1, ?2, 1, NULL, ?3, ?3, ?3, ?4, ?4)`)
    .bind(id, `vecchio${now}@example.com`, `vecchio${now % 100000}`, now)
    .run();
  assert.equal((await w.db.prepare('SELECT share_taste FROM users WHERE id = ?1').bind(id).first()).share_taste, 0);
});

test('senza la condivisione accesa la sintesi si rifiuta, e il resto della richiesta non passa', async () => {
  const anna = await w.account('t_spenta');
  assert.equal((await patch(anna, { privacy: { share_taste: false } })).status, 200);
  const res = await patch(anna, { bio: 'una frase', taste: sample() });
  assert.equal(res.status, 400);
  assert.equal(res.body.error, 'taste_not_shared');
  // tutto o niente: la bio non è cambiata
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.user.bio, '');
});

test('accesa nella stessa richiesta: si salva ordinata, arrotondata, con l’ora del server', async () => {
  const anna = await w.account('t_accesa');
  const when = 1_800_000_000_000;
  const res = await patch(anna, {
    privacy: { share_taste: true },
    taste: {
      top_artists: [{ name: '  Justice ', weight: 0.6004 }, { name: 'Daft Punk', weight: 1 }, { name: 'Pochissimo', weight: 0.0001 }],
      top_genres: [{ name: 'Pop', weight: 0.4 }, { name: 'Electro', weight: 1 }],
      updated_at: 5, // si ignora
    },
  }, at(when));
  assert.equal(res.status, 200, res.text);
  assert.equal(res.body.user.privacy.share_taste, true);
  assert.deepEqual(res.body.user.taste, {
    top_artists: [{ name: 'Daft Punk', weight: 1 }, { name: 'Justice', weight: 0.6 }, { name: 'Pochissimo', weight: 0.001 }],
    top_genres: [{ name: 'Electro', weight: 1 }, { name: 'Pop', weight: 0.4 }],
    updated_at: when,
  });
  // si rilegge uguale
  assert.deepEqual((await w.call('GET', '/v1/me', null, anna.token)).body.user.taste, res.body.user.taste);
});

test('si aggiorna dopo, a parte: sostituisce la sintesi di prima', async () => {
  const anna = await w.account('t_aggiorna');
  assert.equal((await turnOn(anna)).status, 200);
  assert.equal((await patch(anna, { taste: sample() }, at(1_800_000_000_000))).status, 200);
  const second = await patch(anna, { taste: { top_artists: [{ name: 'Moderat', weight: 1 }], top_genres: [] } }, at(1_800_086_400_000));
  assert.equal(second.status, 200);
  assert.deepEqual(second.body.user.taste, { top_artists: [{ name: 'Moderat', weight: 1 }], top_genres: [], updated_at: 1_800_086_400_000 });
});

test('controlli: forma, misure, pesi, doppioni, caratteri e grandezza', async () => {
  const anna = await w.account('t_limiti');
  assert.equal((await turnOn(anna)).status, 200);
  const artists = (n) => Array.from({ length: n }, (_, i) => ({ name: `Artista ${i}`, weight: 0.5 }));
  const genres = (n) => Array.from({ length: n }, (_, i) => ({ name: `Genere ${i}`, weight: 0.5 }));
  const cases = {
    'non è un oggetto': 'tanto',
    'un elenco': [],
    'chiave in più': { top_artists: [], top_genres: [], other: 1 },
    'artisti non è un elenco': { top_artists: 'Daft Punk' },
    'ventuno artisti': { top_artists: artists(21) },
    'nove generi': { top_genres: genres(9) },
    'voce non oggetto': { top_artists: ['Daft Punk'] },
    'chiave in più nella voce': { top_artists: [{ name: 'A', weight: 1, plays: 9 }] },
    'nome mancante': { top_artists: [{ weight: 1 }] },
    'nome vuoto': { top_artists: [{ name: '   ', weight: 1 }] },
    'nome troppo lungo': { top_artists: [{ name: 'x'.repeat(81), weight: 1 }] },
    'nome di genere troppo lungo': { top_genres: [{ name: 'x'.repeat(41), weight: 1 }] },
    'carattere di controllo': { top_artists: [{ name: 'a\u0000b', weight: 1 }] },
    'peso mancante': { top_artists: [{ name: 'A' }] },
    'peso zero': { top_artists: [{ name: 'A', weight: 0 }] },
    'peso negativo': { top_artists: [{ name: 'A', weight: -0.2 }] },
    'peso sopra uno': { top_artists: [{ name: 'A', weight: 1.01 }] },
    'peso come testo': { top_artists: [{ name: 'A', weight: '0.5' }] },
    'doppione': { top_artists: [{ name: 'Beyoncé', weight: 1 }, { name: ' beyonce ', weight: 0.5 }] },
    // 20 nomi da 80 emoji diverse fra loro: 320 byte l'uno, oltre i 4 KB tutti insieme
    'troppo grande': { top_artists: Array.from({ length: 20 }, (_, i) => ({ name: String.fromCodePoint(0x1f3a0 + i).repeat(80), weight: 0.5 })) },
  };
  for (const [label, taste] of Object.entries(cases)) {
    const res = await patch(anna, { taste });
    assert.equal(res.status, 400, `${label}: ${res.text}`);
    assert.equal(res.body.error, 'invalid_taste', label);
  }
  // nessuna delle prove ha lasciato niente
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.user.taste, null);
  // 20 artisti e 8 generi stanno dentro
  const full = await patch(anna, { taste: { top_artists: artists(20), top_genres: genres(8) } });
  assert.equal(full.status, 200, full.text);
  assert.equal(full.body.user.taste.top_artists.length, 20);
  assert.equal(full.body.user.taste.top_genres.length, 8);
});

test('una sintesi vuota non si conserva; taste null la toglie e lascia la condivisione accesa', async () => {
  const anna = await w.account('t_vuota');
  assert.equal((await turnOn(anna)).status, 200);
  assert.equal((await patch(anna, { taste: { top_artists: [], top_genres: [] } })).body.user.taste, null);
  assert.notEqual((await patch(anna, { taste: sample() })).body.user.taste, null);
  const cleared = await patch(anna, { taste: null });
  assert.equal(cleared.status, 200);
  assert.equal(cleared.body.user.taste, null);
  assert.equal(cleared.body.user.privacy.share_taste, true);
});

test('la vedono lei e i suoi amici; gli altri no; sparisce se l’amicizia finisce', async () => {
  const [anna, bruno, carla] = [await w.account('t_anna'), await w.account('t_bruno'), await w.account('t_carla')];
  await w.befriend(anna, bruno);
  assert.equal((await patch(anna, { privacy: { share_taste: true }, taste: sample() })).status, 200);

  const own = await w.call('GET', '/v1/users/t_anna', null, anna.token);
  assert.equal(own.body.user.relation, 'self');
  assert.equal(own.body.user.taste.top_artists[0].name, 'Daft Punk');

  const friend = await w.call('GET', '/v1/users/t_anna', null, bruno.token);
  assert.equal(friend.body.user.relation, 'friend');
  assert.deepEqual(friend.body.user.taste.top_genres.map((g) => g.name), ['Electro', 'Pop']);
  assert.ok(friend.body.user.taste.updated_at > 0);
  assert.equal('privacy' in friend.body.user, false, 'la vista pubblica non ha le impostazioni');

  const stranger = await w.call('GET', '/v1/users/t_anna', null, carla.token);
  assert.equal(stranger.body.user.relation, 'none');
  assert.equal(stranger.body.user.taste, null);

  assert.equal((await w.call('DELETE', `/v1/friends/${anna.id}`, null, bruno.token)).status, 204);
  assert.equal((await w.call('GET', '/v1/users/t_anna', null, bruno.token)).body.user.taste, null);
});

test('spegnere la condivisione cancella la sintesi, sul server e per gli amici', async () => {
  const [anna, bruno] = [await w.account('t_off_anna'), await w.account('t_off_bruno')];
  await w.befriend(anna, bruno);
  await patch(anna, { privacy: { share_taste: true }, taste: sample() });
  assert.notEqual((await w.call('GET', '/v1/users/t_off_anna', null, bruno.token)).body.user.taste, null);

  const off = await patch(anna, { privacy: { share_taste: false } });
  assert.equal(off.status, 200);
  assert.equal(off.body.user.taste, null);
  assert.equal(off.body.user.privacy.share_taste, false);
  const row = await w.db.prepare('SELECT share_taste, taste FROM users WHERE id = ?1').bind(anna.id).first();
  assert.equal(row.share_taste, 0);
  assert.equal(row.taste, null, 'la colonna è vuota davvero');
  assert.equal((await w.call('GET', '/v1/users/t_off_anna', null, bruno.token)).body.user.taste, null);
  // riaccendendo non torna quella di prima
  assert.equal((await turnOn(anna)).body.user.taste, null);
});

test('un valore non booleano per l’impostazione è un 400', async () => {
  const anna = await w.account('t_bool');
  const res = await patch(anna, { privacy: { share_taste: 'yes' } });
  assert.equal(res.status, 400);
  assert.equal(res.body.error, 'invalid_share_taste');
});

test('chi blocca o è bloccato non vede più niente (il profilo risponde 404)', async () => {
  const [anna, bruno] = [await w.account('t_blk_anna'), await w.account('t_blk_bruno')];
  await w.befriend(anna, bruno);
  await patch(anna, { privacy: { share_taste: true }, taste: sample() });
  assert.equal((await w.call('POST', '/v1/blocks', { user_id: anna.id }, bruno.token)).status, 204);
  assert.equal((await w.call('GET', '/v1/users/t_blk_anna', null, bruno.token)).status, 404);
  assert.deepEqual((await w.call('GET', '/v1/friends/taste', null, bruno.token)).body.items, []);
});

test('GET /v1/friends/taste: solo gli amici che condividono, a pagine', async () => {
  const me = await w.account('t_lista_io');
  const friends = [];
  for (const name of ['t_lista_a', 't_lista_b', 't_lista_c']) {
    const f = await w.account(name);
    await w.befriend(me, f);
    friends.push(f);
  }
  const off = await w.account('t_lista_spento');
  await w.befriend(me, off);
  const empty = await w.account('t_lista_vuoto');
  await w.befriend(me, empty);
  const stranger = await w.account('t_lista_estraneo');

  for (const f of [...friends, stranger]) await patch(f, { privacy: { share_taste: true }, taste: sample() });
  await turnOn(empty); // la condivisione è accesa ma non c'è ancora la sintesi

  const all = await w.call('GET', '/v1/friends/taste?limit=100', null, me.token);
  assert.equal(all.status, 200, all.text);
  assert.deepEqual(all.body.items.map((i) => i.user_id).sort(), friends.map((f) => f.id).sort());
  assert.equal(all.body.next_cursor, null);
  assert.equal(all.body.items[0].taste.top_artists[0].name, 'Daft Punk');

  // a pagine di una
  const seen = [];
  let cursor = null;
  for (let i = 0; i < 5; i++) {
    const res = await w.call('GET', `/v1/friends/taste?limit=1${cursor ? `&cursor=${cursor}` : ''}`, null, me.token);
    assert.equal(res.status, 200);
    assert.ok(res.body.items.length <= 1);
    seen.push(...res.body.items.map((x) => x.user_id));
    cursor = res.body.next_cursor;
    if (!cursor) break;
  }
  assert.deepEqual(seen.sort(), friends.map((f) => f.id).sort());

  assert.equal((await w.call('GET', '/v1/friends/taste?limit=0', null, me.token)).status, 400);
  assert.equal((await w.call('GET', '/v1/friends/taste?cursor=xx', null, me.token)).status, 400);
  assert.equal((await w.call('GET', '/v1/friends/taste')).status, 401);
  assert.equal((await w.call('POST', '/v1/friends/taste', {}, me.token)).status, 405);
});

test('l’account cancellato porta via anche i gusti', async () => {
  const [anna, bruno] = [await w.account('t_del_anna'), await w.account('t_del_bruno')];
  await w.befriend(anna, bruno);
  await patch(anna, { privacy: { share_taste: true }, taste: sample() });
  assert.equal((await w.call('GET', '/v1/friends/taste', null, bruno.token)).body.items.length, 1);
  const del = await w.call('DELETE', '/v1/me', { password: 'password-lunga' }, anna.token);
  assert.equal(del.status, 204, del.text);
  assert.deepEqual((await w.call('GET', '/v1/friends/taste', null, bruno.token)).body.items, []);
});
