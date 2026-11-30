// L'aspetto del profilo: sfumatura, sfondo, scheda, effetto del nome, anello della foto, canzone, luogo, link.
// E le visite: una per visitatore al giorno, mai le proprie.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, track, at } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const patch = (who, body) => w.call('PATCH', '/v1/me', body, who.token);
const me = async (who) => (await w.call('GET', '/v1/me', null, who.token)).body;
const seenBy = async (viewer, target, headers = {}) => (await w.call('GET', `/v1/users/${target.handle}`, null, viewer.token, headers)).body.user;
const put = (path, token, body) => w.raw(path, { method: 'PUT', headers: { authorization: `Bearer ${token}` }, body });
const bytes = (...parts) => Uint8Array.from(parts.flatMap((p) => (typeof p === 'string' ? [...p].map((ch) => ch.charCodeAt(0)) : p)));
function gif(frames) {
  const frame = [0x21, 0xf9, 0x04, 0x00, 0x0a, 0x00, 0x00, 0x00, 0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0x00, 0x02, 0x02, 0x44, 0x01, 0x00];
  return bytes('GIF89a', [1, 0, 1, 0, 0x80, 0, 0], [0, 0, 0, 0xff, 0xff, 0xff], ...Array.from({ length: frames }, () => frame), [0x3b]);
}
function jpeg(size) {
  const out = new Uint8Array(size).fill(7);
  out.set([0xff, 0xd8, 0xff, 0xe0]);
  return out;
}
const MB = 1024 * 1024;
// Sfondo e card sono bonus dei membri (src/perks.js): chi li prova qui ha il badge member.
const makeMember = (who) =>
  w.db.prepare(`INSERT INTO user_badges (user_id, badge_id, season, rank, tier, awarded_at) VALUES (?1, 'member', '', NULL, 1, ?2)`).bind(who.id, Date.now()).run();

test('theme: da 1 a 3 colori e un angolo; si vede nelle due viste; null lo toglie', async () => {
  const anna = await w.account('anna');
  const bruno = await w.account('bruno');
  const res = await patch(anna, { theme: { colors: ['#ff0066', '#3300ff'], angle: 45 } });
  assert.equal(res.status, 200, res.text);
  assert.deepEqual(res.body.user.theme, { colors: ['#FF0066', '#3300FF'], angle: 45 });
  assert.deepEqual((await seenBy(bruno, anna)).theme, { colors: ['#FF0066', '#3300FF'], angle: 45 });
  // Senza angolo vale 135; 0 e 360 sono ammessi; un colore solo basta.
  assert.deepEqual((await patch(anna, { theme: { colors: ['#000000'] } })).body.user.theme, { colors: ['#000000'], angle: 135 });
  assert.equal((await patch(anna, { theme: { colors: ['#000000', '#111111', '#222222'], angle: 0 } })).body.user.theme.angle, 0);
  assert.equal((await patch(anna, { theme: { colors: ['#000000'], angle: 360 } })).body.user.theme.angle, 360);
  // Il carattere del nome è facoltativo; senza, il tema non lo porta.
  assert.deepEqual((await patch(anna, { theme: { colors: ['#000000', '#111111'], angle: 90, font: 'serif' } })).body.user.theme, { colors: ['#000000', '#111111'], angle: 90, font: 'serif' });
  for (const font of ['jakarta', 'grotesk', 'serif', 'wide']) assert.equal((await patch(anna, { theme: { colors: ['#000000'], font } })).body.user.theme.font, font);
  assert.equal((await patch(anna, { theme: { colors: ['#000000'], font: 'comic' } })).body.error, 'invalid_theme');
  assert.equal((await patch(anna, { theme: { colors: ['#000000'], font: 3 } })).body.error, 'invalid_theme');
  assert.equal((await patch(anna, { theme: { colors: ['#000000'], angle: 360 } })).body.user.theme.font, undefined);

  for (const bad of [
    { colors: [] }, { colors: ['#000000', '#111111', '#222222', '#333333'] }, { colors: ['rosso'] }, { colors: ['#12345'] }, { colors: '#000000' },
    { colors: [42] }, { angle: 90 }, { colors: ['#000000'], angle: 361 }, { colors: ['#000000'], angle: -1 }, { colors: ['#000000'], angle: 12.5 },
    { colors: ['#000000'], angle: '90' }, { colors: ['#000000'], extra: true }, 'blu', ['#000000'], 7,
  ]) {
    const refused = await patch(anna, { theme: bad });
    assert.equal(refused.status, 400, JSON.stringify(bad));
    assert.equal(refused.body.error, 'invalid_theme');
  }
  assert.equal((await me(anna)).user.theme.angle, 360, 'un rifiuto non cambia niente');
  assert.equal((await patch(anna, { theme: null })).body.user.theme, null);
  assert.equal((await seenBy(bruno, anna)).theme, null);
});

test('card, name_effect, avatar_ring, location: validati uno per uno, tolti con null', async () => {
  const anna = await w.account('curata');
  const bruno = await w.account('guarda.curata');
  await makeMember(anna);
  const res = await patch(anna, {
    card: { opacity: 0.6, blur: 18 },
    name_effect: 'shimmer',
    avatar_ring: { color: '#00ffaa', style: 'glow' },
    location: '  Lugano  ',
  });
  assert.equal(res.status, 200, res.text);
  assert.deepEqual(res.body.user.card, { opacity: 0.6, blur: 18 });
  assert.equal(res.body.user.name_effect, 'shimmer');
  assert.deepEqual(res.body.user.avatar_ring, { color: '#00FFAA', style: 'glow' });
  assert.equal(res.body.user.location, 'Lugano');
  const pub = await seenBy(bruno, anna);
  assert.deepEqual([pub.card, pub.name_effect, pub.avatar_ring, pub.location], [{ opacity: 0.6, blur: 18 }, 'shimmer', { color: '#00FFAA', style: 'glow' }, 'Lugano']);

  // I bordi passano; quello che manca nella scheda vale «opaca, senza sfocatura».
  assert.deepEqual((await patch(anna, { card: { opacity: 0.2, blur: 40 } })).body.user.card, { opacity: 0.2, blur: 40 });
  assert.deepEqual((await patch(anna, { card: { opacity: 1, blur: 0 } })).body.user.card, { opacity: 1, blur: 0 });
  assert.deepEqual((await patch(anna, { card: {} })).body.user.card, { opacity: 1, blur: 0 });
  for (const effect of ['none', 'glow', 'gradient', 'shimmer', 'typewriter', 'tint', 'wave', 'offset']) assert.equal((await patch(anna, { name_effect: effect })).body.user.name_effect, effect);
  for (const style of ['none', 'solid', 'glow', 'double']) assert.equal((await patch(anna, { avatar_ring: { color: '#123456', style } })).body.user.avatar_ring.style, style);
  assert.equal((await patch(anna, { location: 'x'.repeat(40) })).status, 200);

  const cases = [
    [{ card: { opacity: 0.19 } }, 'invalid_card'], [{ card: { opacity: 1.01 } }, 'invalid_card'], [{ card: { blur: 41 } }, 'invalid_card'],
    [{ card: { blur: -1 } }, 'invalid_card'], [{ card: { opacity: '0.5' } }, 'invalid_card'], [{ card: { opacity: 0.5, tint: '#000000' } }, 'invalid_card'],
    [{ card: 'vetro' }, 'invalid_card'], [{ card: [] }, 'invalid_card'],
    [{ name_effect: 'rainbow' }, 'invalid_name_effect'], [{ name_effect: 3 }, 'invalid_name_effect'],
    [{ avatar_ring: { color: 'verde', style: 'solid' } }, 'invalid_avatar_ring'], [{ avatar_ring: { color: '#123456', style: 'aurora' } }, 'invalid_avatar_ring'],
    [{ avatar_ring: { color: '#123456' } }, 'invalid_avatar_ring'], [{ avatar_ring: { style: 'solid' } }, 'invalid_avatar_ring'],
    [{ avatar_ring: { color: '#123456', style: 'solid', width: 3 } }, 'invalid_avatar_ring'], [{ avatar_ring: 'solid' }, 'invalid_avatar_ring'],
    [{ location: 'x'.repeat(41) }, 'invalid_location'], [{ location: 12 }, 'invalid_location'], [{ location: 'a\u0007b' }, 'invalid_location'],
  ];
  for (const [body, error] of cases) {
    const refused = await patch(anna, body);
    assert.equal(refused.status, 400, JSON.stringify(body));
    assert.equal(refused.body.error, error, JSON.stringify(body));
  }

  const cleared = (await patch(anna, { card: null, name_effect: null, avatar_ring: null, location: null })).body.user;
  assert.deepEqual([cleared.card, cleared.name_effect, cleared.avatar_ring, cleared.location], [null, 'none', null, '']);
});

test('anthem: la canzone del profilo è un’istantanea di brano, con le stesse regole', async () => {
  const anna = await w.account('canzone');
  const bruno = await w.account('ascolta.canzone');
  const song = track(7, { artwork: 'https://example.com/copertina.jpg' });
  const res = await patch(anna, { anthem: song });
  assert.equal(res.status, 200, res.text);
  assert.deepEqual(res.body.user.anthem, song, 'torna uguale');
  assert.deepEqual((await seenBy(bruno, anna)).anthem, song);
  for (const bad of [{ key: 'senza-titolo' }, { title: 'Senza chiave' }, 'un titolo', []]) {
    const refused = await patch(anna, { anthem: bad });
    assert.equal(refused.status, 400);
    assert.equal(refused.body.error, 'invalid_anthem');
  }
  assert.equal((await patch(anna, { anthem: track(1, { note: 'x'.repeat(2100) }) })).body.error, 'snapshot_too_large');
  assert.equal((await patch(anna, { anthem: null })).body.user.anthem, null);
  assert.deepEqual((await patch(anna, { anthem: song })).body.user.anthems, [song], 'un brano solo è anche un elenco di uno');
});

test('anthems: fino a 3 canzoni del profilo, anthem resta la prima', async () => {
  const anna = await w.account('canzoni');
  const bruno = await w.account('ascolta');
  const tre = [track(11), track(12), track(13)];
  const res = await patch(anna, { anthems: tre });
  assert.equal(res.status, 200, res.text);
  assert.deepEqual(res.body.user.anthems, tre);
  assert.deepEqual(res.body.user.anthem, tre[0]);
  assert.deepEqual((await seenBy(bruno, anna)).anthems, tre);
  assert.deepEqual((await patch(anna, { anthems: [tre[2]] })).body.user.anthems, [tre[2]]);
  for (const [bad, error] of [[[track(1), track(2), track(3), track(4)], 'invalid_anthems'], ['no', 'invalid_anthems'], [[{ key: 'x' }], 'invalid_anthem']]) {
    const refused = await patch(anna, { anthems: bad });
    assert.equal(refused.status, 400, JSON.stringify(bad));
    assert.equal(refused.body.error, error);
  }
  assert.deepEqual((await me(anna)).user.anthems, [tre[2]], 'un rifiuto non cambia niente');
  // anthem da solo, come le app di prima: sostituisce l'elenco con un brano
  assert.deepEqual((await patch(anna, { anthem: tre[0] })).body.user.anthems, [tre[0]]);
  for (const vuoto of [[], null]) {
    const tolto = (await patch(anna, { anthems: vuoto })).body.user;
    assert.deepEqual([tolto.anthem, tolto.anthems], [null, []]);
  }
});

test('links: fino a 6, col tipo da un elenco fisso, solo https', async () => {
  const anna = await w.account('collegata');
  const kinds = ['website', 'instagram', 'tiktok', 'youtube', 'x', 'twitch', 'discord', 'github', 'soundcloud', 'spotify', 'other'];
  for (const kind of kinds) {
    const res = await patch(anna, { links: [{ kind, url: 'https://example.com/io', label: ' Qui ' }] });
    assert.equal(res.status, 200, kind);
    assert.deepEqual(res.body.user.links, [{ kind, url: 'https://example.com/io', label: 'Qui' }]);
  }
  assert.equal((await patch(anna, { links: kinds.slice(0, 6).map((kind) => ({ kind, url: 'https://example.com' })) })).body.user.links.length, 6);
  assert.equal((await patch(anna, { links: kinds.slice(0, 7).map((kind) => ({ kind, url: 'https://example.com' })) })).body.error, 'invalid_links');
  assert.equal((await patch(anna, { links: [{ kind: 'website', url: 'http://example.com' }] })).body.error, 'invalid_links', 'http no');
  assert.equal((await patch(anna, { links: [{ kind: 'website', url: 'ftp://example.com' }] })).body.error, 'invalid_links');
  assert.equal((await patch(anna, { links: [{ kind: 'blog', url: 'https://example.com' }] })).body.error, 'invalid_links');
  assert.deepEqual((await patch(anna, { links: null })).body.user.links, []);
});

test('sfondo del profilo: come foto e banner, fino a 8 MB, con animated per i GIF a più immagini', async () => {
  const anna = await w.account('sfondo');
  const bruno = await w.account('vede.sfondo');
  await makeMember(anna);
  const still = await put('/v1/me/background', anna.token, gif(1));
  assert.equal(still.status, 200, await still.clone().text());
  const first = (await still.json()).background;
  assert.match(first.url, /^\/v1\/media\/[a-z2-7]{32}$/);
  assert.deepEqual([first.type, first.animated], ['image/gif', false], 'un GIF con una sola immagine non è animato');

  const moving = (await (await put('/v1/me/background', anna.token, gif(4))).json()).background;
  assert.deepEqual([moving.type, moving.animated], ['image/gif', true], 'con più immagini sì');
  assert.equal((await w.raw(first.url)).status, 404, 'quello di prima è stato cancellato');
  assert.deepEqual((await me(anna)).user.background, moving);
  assert.deepEqual((await seenBy(bruno, anna)).background, moving);
  assert.equal((await w.raw(moving.url)).headers.get('content-type'), 'image/gif');

  // Lo stesso vale per foto e banner.
  assert.equal((await (await put('/v1/me/avatar', anna.token, gif(1))).json()).avatar.animated, false);
  assert.equal((await (await put('/v1/me/avatar', anna.token, gif(2))).json()).avatar.animated, true);
  assert.equal((await (await put('/v1/me/banner', anna.token, gif(3))).json()).banner.animated, true);

  // La risposta si legge fino in fondo: lasciata a metà, il caricamento grosso che segue può trovare la connessione
  // chiusa a metà scrittura (EPIPE) invece del suo 413.
  const svg = await put('/v1/me/background', anna.token, bytes('<svg/>'));
  assert.equal(svg.status, 400);
  assert.equal((await svg.json()).error, 'invalid_image');
  assert.equal((await put('/v1/me/background', anna.token, jpeg(8 * MB + 1))).status, 413);
  assert.equal((await put('/v1/me/background', anna.token, jpeg(8 * MB))).status, 200, '8 MB esatti passano');
  assert.ok((await me(anna)).counts.media_bytes >= 8 * MB, 'conta nello spazio delle immagini');

  const key = (await me(anna)).user.background.url;
  assert.equal((await w.call('DELETE', '/v1/me/background', null, anna.token)).status, 204);
  assert.equal((await me(anna)).user.background, null);
  assert.equal((await w.raw(key)).status, 404);
  assert.equal((await w.call('DELETE', '/v1/me/background', null, anna.token)).status, 204);
});

test('visite: una per visitatore al giorno; le proprie non contano', async () => {
  const anna = await w.account('visitata');
  const bruno = await w.account('visitatore');
  const carla = await w.account('visitatrice');
  const day1 = Date.UTC(2031, 4, 10, 9, 0, 0);
  const day2 = day1 + 86_400_000;

  assert.equal((await me(anna)).user.views, 0);
  assert.equal((await seenBy(anna, anna, at(day1))).views, 0, 'guardarsi da sola non conta');
  assert.equal((await seenBy(bruno, anna, at(day1))).views, 1);
  assert.equal((await seenBy(bruno, anna, at(day1 + 3_600_000))).views, 1, 'lo stesso visitatore, lo stesso giorno: una volta sola');
  assert.equal((await seenBy(carla, anna, at(day1))).views, 2, 'un altro visitatore sì');
  // Altre rotte sul profilo non contano come visita.
  await w.call('GET', '/v1/users/visitata/playlists', null, bruno.token, at(day1));
  await w.call('GET', '/v1/users/search?q=visit', null, bruno.token, at(day1));

  const owner = (await w.call('GET', '/v1/me', null, anna.token, at(day1))).body;
  assert.equal(owner.user.views, 2);
  assert.equal(owner.counts.views_today, 2);

  // Il giorno dopo lo stesso visitatore conta di nuovo; il totale cresce, quelle di oggi ripartono.
  assert.equal((await seenBy(bruno, anna, at(day2))).views, 3);
  const next = (await w.call('GET', '/v1/me', null, anna.token, at(day2))).body;
  assert.equal(next.user.views, 3);
  assert.equal(next.counts.views_today, 1);

  // Nel database non c'è scritto chi ha guardato: la chiave è un hash.
  const rows = (await w.db.prepare('SELECT * FROM profile_views WHERE user_id = ?1').bind(anna.id).all()).results;
  assert.equal(rows.length, 3);
  assert.ok(rows.every((r) => /^[0-9a-f]{32}$/.test(r.key)));
  assert.ok(!JSON.stringify(rows).includes(bruno.id) && !JSON.stringify(rows).includes(carla.id));
});

test('visite: chi è bloccato non conta, e con show_views spento gli altri non le vedono', async () => {
  const anna = await w.account('discreta');
  const bruno = await w.account('ammesso');
  const carla = await w.account('bloccata.visite');
  await w.call('POST', '/v1/blocks', { user_id: carla.id }, anna.token);
  assert.equal((await w.call('GET', '/v1/users/discreta', null, carla.token)).status, 404);
  assert.equal((await me(anna)).user.views, 0, 'una visita respinta non si conta');

  assert.equal((await seenBy(bruno, anna)).views, 1);
  const res = await patch(anna, { privacy: { show_views: false } });
  assert.equal(res.body.user.privacy.show_views, false);
  assert.equal((await seenBy(bruno, anna)).views, null, 'nascoste agli altri');
  assert.equal((await me(anna)).user.views, 1, 'chi ha il profilo le vede sempre');
  // Nascoste, ma si contano lo stesso.
  const dora = await w.account('altra.visita');
  await seenBy(dora, anna);
  assert.equal((await me(anna)).user.views, 2);
  assert.equal((await patch(anna, { privacy: { show_views: 'no' } })).body.error, 'invalid_show_views');
});

test('le righe delle visite dei giorni passati si cancellano da sole', async () => {
  const anna = await w.account('vecchie.visite');
  const bruno = await w.account('visitatore.antico');
  await seenBy(bruno, anna);
  await w.db.prepare("UPDATE profile_views SET day = '2020-01-01' WHERE user_id = ?1").bind(anna.id).run();
  await w.cleanup(anna.token);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM profile_views WHERE user_id = ?1').bind(anna.id).first()).n, 0);
  assert.equal((await me(anna)).user.views, 1, 'il totale resta');
});
