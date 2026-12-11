// L'identità del profilo: le decorazioni della foto (con le regole di sblocco), i link (controllo dell'indirizzo)
// e le anteprime di YouTube, Spotify e SoundCloud. Mai la rete vera: l'oEmbed lo fingono i test.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, at, sleep } from './worker.mjs';
import { DECORATIONS, isUnlocked, visibleRing } from '../src/decorations.js';
import { normalizeLink, detectProvider, oembedUrl, fetchOEmbed, OEMBED_MAX_BYTES } from '../src/links.js';
import { sniffImage } from '../src/media.js';

const patch = (who, body) => w.call('PATCH', '/v1/me', body, who.token);
const me = async (who) => (await w.call('GET', '/v1/me', null, who.token)).body;
const seenBy = async (viewer, target) => (await w.call('GET', `/v1/users/${target.handle}`, null, viewer.token)).body.user;
const giveBadge = (who, id, { tier = null, season = '' } = {}) =>
  w.db.prepare('INSERT INTO user_badges (user_id, badge_id, season, rank, tier, awarded_at) VALUES (?1, ?2, ?3, NULL, ?4, ?5)').bind(who.id, id, season, tier, Date.now()).run();

// ---------- Decorazioni ----------

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

test('decorazioni: il catalogo ha id unici e regole fatte di badge che esistono', async () => {
  const { BADGES } = await import('../src/badges.js');
  const known = new Set(BADGES.map((b) => b.id));
  assert.equal(new Set(DECORATIONS.map((d) => d.id)).size, DECORATIONS.length);
  assert.ok(DECORATIONS.filter((d) => d.needs === null).length >= 4, 'alcune sono per tutti');
  assert.ok(DECORATIONS.filter((d) => d.needs !== null).length >= 4, 'altre si sbloccano');
  for (const decoration of DECORATIONS) {
    assert.match(decoration.id, /^[a-z]+$/);
    for (const need of decoration.needs ?? []) assert.ok(known.has(need.split(':')[0]), `${decoration.id}: ${need}`);
  }
  const orbit = DECORATIONS.find((d) => d.id === 'orbit');
  assert.equal(isUnlocked(orbit, [{ id: 'member', tier: 1 }]), false, 'serve il livello 2');
  assert.equal(isUnlocked(orbit, [{ id: 'member', tier: 2 }]), true);
  assert.equal(isUnlocked(orbit, [{ id: 'member', tier: 3 }]), true);
  assert.equal(isUnlocked(orbit, [{ id: 'supporter' }]), false);
  // founder_friend («GOAT») apre tutte quelle dei sostenitori, senza livello.
  const gems = DECORATIONS.find((d) => d.id === 'gems');
  assert.equal(isUnlocked(orbit, [{ id: 'founder_friend' }]), true, 'GOAT apre orbit');
  assert.equal(isUnlocked(gems, [{ id: 'founder_friend' }]), true, 'GOAT apre gems');
  assert.deepEqual(visibleRing({ color: '#000000', style: 'solid', decoration: 'crown' }, []), { color: '#000000', style: 'solid' });
  assert.deepEqual(visibleRing({ color: '#000000', style: 'solid', decoration: 'crown' }, null), { color: '#000000', style: 'solid', decoration: 'crown' });
  assert.equal(visibleRing(null, []), null);
});

test('decorazioni: una libera si salva, si vede agli altri, e i valori di prima restano validi', async () => {
  const anna = await w.account('decora');
  const bruno = await w.account('guarda');
  // L'anello di prima, senza decorazione, passa come sempre e non porta il campo.
  assert.deepEqual((await patch(anna, { avatar_ring: { color: '#ff8800', style: 'solid' } })).body.user.avatar_ring, { color: '#FF8800', style: 'solid' });

  const res = await patch(anna, { avatar_ring: { color: '#3300ff', style: 'none', decoration: 'beads' } });
  assert.equal(res.status, 200, res.text);
  assert.deepEqual(res.body.user.avatar_ring, { color: '#3300FF', style: 'none', decoration: 'beads' });
  assert.deepEqual((await me(anna)).user.avatar_ring, { color: '#3300FF', style: 'none', decoration: 'beads' });
  assert.deepEqual((await seenBy(bruno, anna)).avatar_ring, { color: '#3300FF', style: 'none', decoration: 'beads' });
  // decoration: null è come non averla; avatar_ring: null toglie tutto.
  assert.deepEqual((await patch(anna, { avatar_ring: { color: '#3300ff', style: 'solid', decoration: null } })).body.user.avatar_ring, { color: '#3300FF', style: 'solid' });
  await patch(anna, { avatar_ring: { color: '#3300ff', style: 'solid', decoration: 'dial' } });
  assert.equal((await patch(anna, { avatar_ring: null })).body.user.avatar_ring, null);
  assert.equal((await seenBy(bruno, anna)).avatar_ring, null);
});

test('decorazioni: un id che non esiste è 400, uno non sbloccato 403, e il rifiuto non cambia niente', async () => {
  const anna = await w.account('bloccata');
  await patch(anna, { avatar_ring: { color: '#112233', style: 'solid', decoration: 'stitch' } });
  for (const bad of ['unicorno', 7, '', ['crown'], { id: 'crown' }]) {
    const refused = await patch(anna, { avatar_ring: { color: '#112233', style: 'solid', decoration: bad } });
    assert.equal(refused.status, 400, JSON.stringify(bad));
    assert.equal(refused.body.error, 'invalid_avatar_ring');
  }
  for (const locked of ['seal', 'rays', 'spectrum', 'laurel', 'crown', 'gems', 'orbit']) {
    const refused = await patch(anna, { avatar_ring: { color: '#112233', style: 'solid', decoration: locked } });
    assert.equal(refused.status, 403, locked);
    assert.equal(refused.body.error, 'decoration_locked');
  }
  assert.deepEqual((await me(anna)).user.avatar_ring, { color: '#112233', style: 'solid', decoration: 'stitch' }, 'un rifiuto non cambia niente');
  // Un salvataggio tutto insieme con una decorazione chiusa non salva nemmeno il resto.
  const all = await patch(anna, { bio: 'nuova', avatar_ring: { color: '#112233', style: 'solid', decoration: 'crown' } });
  assert.equal(all.status, 403);
  assert.equal((await me(anna)).user.bio, '');
});

test('decorazioni: founder_friend («GOAT») da solo apre gems e orbit, e si vedono anche da fuori', async () => {
  const goat = await w.account('capra');
  const bruno = await w.account('guarda.capra');
  const set = (decoration) => patch(goat, { avatar_ring: { color: '#F71735', style: 'none', decoration } });
  assert.equal((await set('gems')).status, 403, 'senza badge no');
  await giveBadge(goat, 'founder_friend');
  for (const decoration of ['gems', 'orbit', 'seal']) {
    const res = await set(decoration);
    assert.equal(res.status, 200, `${decoration}: ${res.text}`);
    assert.equal((await seenBy(bruno, goat)).avatar_ring.decoration, decoration);
  }
  assert.equal((await set('crown')).status, 403, 'i traguardi restano da guadagnare');
});

test('decorazioni: i badge le aprono, il livello di member conta, e quando il badge va via la decorazione non si vede più', async () => {
  const anna = await w.account('sbloccata');
  const bruno = await w.account('osserva');
  const set = (decoration) => patch(anna, { avatar_ring: { color: '#112233', style: 'none', decoration } });

  await giveBadge(anna, 'streak_30');
  assert.equal((await set('rays')).status, 200, 'streak_30 apre rays');
  assert.equal((await set('spectrum')).status, 403, 'ma non spectrum');

  await giveBadge(anna, 'member', { tier: 1 });
  assert.equal((await set('gems')).status, 200, 'member apre gems');
  assert.equal((await set('orbit')).status, 403, 'orbit vuole il livello 2');
  await w.db.prepare("UPDATE user_badges SET tier = 2 WHERE user_id = ?1 AND badge_id = 'member'").bind(anna.id).run();
  assert.equal((await set('orbit')).status, 200, 'al livello 2 sì');
  assert.equal((await seenBy(bruno, anna)).avatar_ring.decoration, 'orbit');

  // L'abbonamento finisce: member va via, e con lui la decorazione, sia nel mio profilo sia in quello pubblico.
  await w.db.prepare("DELETE FROM user_badges WHERE user_id = ?1 AND badge_id = 'member'").bind(anna.id).run();
  assert.deepEqual((await me(anna)).user.avatar_ring, { color: '#112233', style: 'none' });
  assert.deepEqual((await seenBy(bruno, anna)).avatar_ring, { color: '#112233', style: 'none' });
  // Cambiare altro nel profilo non la ripropone.
  assert.equal((await patch(anna, { bio: 'ciao' })).body.user.avatar_ring.decoration, undefined);
  // Si può rimettere una libera.
  assert.equal((await set('grooves')).body.user.avatar_ring.decoration, 'grooves');

  // La corona è solo per il primo della stagione.
  await giveBadge(anna, 'season_podium', { season: '2026-10' });
  assert.equal((await set('laurel')).status, 200, 'il podio apre laurel');
  assert.equal((await set('crown')).status, 403, 'ma non crown');
  await giveBadge(anna, 'season_champion', { season: '2026-11' });
  assert.equal((await set('crown')).status, 200);
});

// ---------- Immagini animate ----------

const bytes = (...parts) => Uint8Array.from(parts.flatMap((p) => (typeof p === 'string' ? [...p].map((ch) => ch.charCodeAt(0)) : p)));
const be32 = (n) => [(n >>> 24) & 255, (n >>> 16) & 255, (n >>> 8) & 255, n & 255];
const chunk = (type, data) => [...be32(data.length), ...bytes(type), ...data, 0, 0, 0, 0];
const SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const ihdr = chunk('IHDR', [...be32(1), ...be32(1), 8, 6, 0, 0, 0]);
const idat = chunk('IDAT', [0x78, 0x9c, 0x63, 0x00, 0x01, 0x00, 0x00, 0x05, 0x00, 0x01]);
const iend = chunk('IEND', []);

test('un APNG con più di un fotogramma è animato; un PNG qualunque no', async () => {
  const apng = bytes(SIGNATURE, ihdr, chunk('acTL', [...be32(3), ...be32(0)]), idat, iend);
  assert.deepEqual(sniffImage(apng), { type: 'image/png', animated: true });
  const oneFrame = bytes(SIGNATURE, ihdr, chunk('acTL', [...be32(1), ...be32(0)]), idat, iend);
  assert.deepEqual(sniffImage(oneFrame), { type: 'image/png', animated: false });
  assert.deepEqual(sniffImage(bytes(SIGNATURE, ihdr, idat, iend)), { type: 'image/png', animated: false });
  // acTL dopo i dati non conta, e un blocco con la lunghezza sballata non fa girare all'infinito.
  assert.equal(sniffImage(bytes(SIGNATURE, ihdr, idat, chunk('acTL', [...be32(3), ...be32(0)]), iend)).animated, false);
  assert.equal(sniffImage(bytes(SIGNATURE, ihdr, [0xff, 0xff, 0xff, 0xff, 0x74, 0x45, 0x58, 0x74, 0, 0, 0, 0])).animated, false);

  const anna = await w.account('apng');
  const res = await w.raw('/v1/me/banner', { method: 'PUT', headers: { authorization: `Bearer ${anna.token}` }, body: apng });
  assert.equal(res.status, 200);
  const { banner } = await res.json();
  assert.deepEqual([banner.type, banner.animated], ['image/png', true]);
  assert.deepEqual((await me(anna)).user.banner, banner);
});

// ---------- Link: controllo dell'indirizzo ----------

test('link: solo indirizzi https veri, senza nome e password, numeri IP, porte o spazi', async () => {
  const good = [
    'https://example.com', 'https://www.example.com/anna?x=1#top', 'https://instagram.com/anna', 'https://sub.example.co.uk/a/b',
    'https://xn--bcher-kva.example/uno', 'https://EXAMPLE.com/Path', 'https://example.com:443/ok', '  https://example.com/spazi-ai-bordi  ',
  ];
  for (const url of good) assert.ok(normalizeLink(url), url);
  assert.equal(normalizeLink('https://EXAMPLE.com/Path').href, 'https://example.com/Path', 'host in minuscolo');
  assert.equal(normalizeLink('https://example.com:443/ok').href, 'https://example.com/ok', 'la porta di base sparisce');
  assert.equal(normalizeLink('https://bücher.example/uno').href, 'https://xn--bcher-kva.example/uno', 'host internazionali in punycode');

  const bad = [
    'http://example.com', 'javascript:alert(1)', 'data:text/html,<b>ciao</b>', 'ftp://example.com', 'file:///etc/passwd', '//example.com', 'example.com',
    'https://user@example.com', 'https://user:pass@example.com', 'https://www.youtube.com@evil.example/', 'https://example.com:8443/', 'https://example.com:80/',
    'https://127.0.0.1/', 'https://10.0.0.1/admin', 'https://[::1]/', 'https://0x7f.1/', 'https://2130706433/', 'https://localhost/', 'https://nas.local/',
    'https://intranet/', 'https://printer.lan/', 'https://example.com./', 'https://exa mple.com', 'https://example.com/a b', 'https://example.com/\u0000',
    'https://example.com/\nx', 'https://-esempio.com/', `https://example.com/${'a'.repeat(200)}`, '', '   ', null, 42, {}, [],
  ];
  for (const url of bad) assert.equal(normalizeLink(url), null, JSON.stringify(url));

  // Nel profilo: lo stesso, con 400 invalid_links e niente salvato.
  const anna = await w.account('collegati');
  for (const url of ['https://user:pass@example.com/', 'https://127.0.0.1/x', 'https://example.com:8443/', 'https://localhost/', 'http://example.com']) {
    const refused = await patch(anna, { links: [{ kind: 'website', url }] });
    assert.equal(refused.status, 400, url);
    assert.equal(refused.body.error, 'invalid_links');
  }
  const saved = await patch(anna, { links: [{ kind: 'youtube', url: 'https://Www.YouTube.com/watch?v=dQw4w9WgXcQ', label: ' Video ' }] });
  assert.deepEqual(saved.body.user.links, [{ kind: 'youtube', url: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ', label: 'Video' }]);
});

test('anteprime: si riconoscono solo YouTube, Spotify e SoundCloud fatti come vogliamo, con l’indirizzo ricostruito dal server', () => {
  const found = (text) => detectProvider(normalizeLink(text));
  assert.deepEqual(found('https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=10s'), { provider: 'youtube', type: 'video', id: 'dQw4w9WgXcQ', canonical: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ' });
  assert.equal(found('https://youtu.be/dQw4w9WgXcQ?si=abc').canonical, 'https://www.youtube.com/watch?v=dQw4w9WgXcQ');
  assert.equal(found('https://m.youtube.com/shorts/dQw4w9WgXcQ').id, 'dQw4w9WgXcQ');
  assert.equal(found('https://music.youtube.com/watch?v=dQw4w9WgXcQ').provider, 'youtube');
  assert.deepEqual(found('https://www.youtube.com/playlist?list=PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf'), { provider: 'youtube', type: 'playlist', id: 'PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf', canonical: 'https://www.youtube.com/playlist?list=PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf' });
  assert.equal(found('https://www.youtube.com/@RickAstleyYT'), null, 'un canale non ha oEmbed');
  assert.equal(found('https://www.youtube.com/watch?v=troppo-corto'), null);
  assert.equal(found('https://www.youtube.com/watch?v=dQw4w9WgXcQ%26x'), null);
  assert.equal(found('https://youtu.be/dQw4w9WgXc'), null);

  assert.deepEqual(found('https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT?si=xyz'), { provider: 'spotify', type: 'track', id: '4cOdK2wGLETKBW3PvgPWqT', canonical: 'https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT' });
  assert.equal(found('https://open.spotify.com/intl-it/album/1DFixLWuPkv3KT3TnV35m3').canonical, 'https://open.spotify.com/album/1DFixLWuPkv3KT3TnV35m3');
  assert.equal(found('https://open.spotify.com/user/someone'), null);
  assert.equal(found('https://open.spotify.com/track/corto'), null);
  assert.equal(found('https://spotify.link/abcdef'), null, 'i link corti reindirizzano: no');

  assert.deepEqual(found('https://soundcloud.com/forss/flickermood'), { provider: 'soundcloud', type: 'track', id: 'forss/flickermood', canonical: 'https://soundcloud.com/forss/flickermood' });
  assert.equal(found('https://soundcloud.com/forss').type, 'user');
  assert.equal(found('https://www.soundcloud.com/forss/sets/soulhack').type, 'set');
  assert.equal(found('https://soundcloud.com/forss/albums/soulhack'), null);
  assert.equal(found('https://soundcloud.com/forss/sets'), null);
  assert.equal(found('https://soundcloud.com/a/b/c/d'), null);
  assert.equal(found('https://on.soundcloud.com/xyz'), null);

  // Host che somigliano: mai.
  for (const url of [
    'https://www.youtube.com.evil.example/watch?v=dQw4w9WgXcQ', 'https://evilyoutube.com/watch?v=dQw4w9WgXcQ', 'https://youtube.com.example.com/watch?v=dQw4w9WgXcQ',
    'https://open.spotify.com.evil.example/track/4cOdK2wGLETKBW3PvgPWqT', 'https://spotify.com/track/4cOdK2wGLETKBW3PvgPWqT',
    'https://soundcloud.com.evil.example/forss/flickermood', 'https://example.com/https://www.youtube.com/watch?v=dQw4w9WgXcQ',
  ]) assert.equal(found(url), null, url);

  // L'indirizzo da scaricare è sempre e solo l'oEmbed del sito, con quello canonico dentro, codificato.
  assert.equal(oembedUrl(found('https://youtu.be/dQw4w9WgXcQ')).href, 'https://www.youtube.com/oembed?format=json&url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3DdQw4w9WgXcQ');
  assert.equal(oembedUrl(found('https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT')).href, 'https://open.spotify.com/oembed?url=https%3A%2F%2Fopen.spotify.com%2Ftrack%2F4cOdK2wGLETKBW3PvgPWqT');
  assert.equal(oembedUrl(found('https://soundcloud.com/forss/flickermood')).href, 'https://soundcloud.com/oembed?format=json&url=https%3A%2F%2Fsoundcloud.com%2Fforss%2Fflickermood');
  assert.throws(() => oembedUrl({ provider: 'instagram', canonical: 'https://instagram.com/x' }));
});

// ---------- Anteprime: scaricare l'oEmbed ----------

const json = (data, init = {}) => new Response(JSON.stringify(data), { status: 200, headers: { 'content-type': 'application/json; charset=utf-8' }, ...init });
const YT = { title: 'Rick Astley - Never Gonna Give You Up', author_name: 'Rick Astley', thumbnail_url: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg' };
const SP = { title: 'Never Gonna Give You Up', provider_name: 'Spotify', thumbnail_url: 'https://image-cdn-ak.spotifycdn.com/image/ab67616d00001e02baf89eb11ec7c657805d2da0' };
const SC = { title: 'Flickermood by Forss', author_name: 'Forss', thumbnail_url: 'https://i1.sndcdn.com/artworks-000067273316-smsiqx-t500x500.jpg' };
const YT_LINK = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';
const SP_LINK = 'https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT';
const SC_LINK = 'https://soundcloud.com/forss/flickermood';

test('anteprime, con un fetch finto: la richiesta è una sola, ai tre host fissi, senza seguire i reindirizzamenti', async () => {
  const calls = [];
  const fetcher = async (url, init) => {
    calls.push({ url, init });
    return json(YT);
  };
  const found = detectProvider(normalizeLink(YT_LINK));
  const result = await fetchOEmbed(found, fetcher);
  assert.deepEqual(result, { status: 'ok', title: 'Rick Astley - Never Gonna Give You Up', author: 'Rick Astley', thumbnail: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg' });
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url, 'https://www.youtube.com/oembed?format=json&url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3DdQw4w9WgXcQ');
  assert.equal(calls[0].init.redirect, 'manual');
  assert.equal(calls[0].init.method, 'GET');
  assert.ok(calls[0].init.signal);

  const redirect = await fetchOEmbed(found, async () => new Response(null, { status: 302, headers: { location: 'https://evil.example/x' } }));
  assert.deepEqual(redirect, { status: 'error' });
  for (const [status, expected] of [[404, 'gone'], [401, 'gone'], [403, 'gone'], [500, 'error'], [429, 'error']]) {
    assert.deepEqual(await fetchOEmbed(found, async () => new Response('x', { status })), { status: expected }, String(status));
  }
  assert.deepEqual(await fetchOEmbed(found, async () => new Response('<html>', { status: 200, headers: { 'content-type': 'text/html' } })), { status: 'error' });
  assert.deepEqual(await fetchOEmbed(found, async () => new Response('non json', { status: 200, headers: { 'content-type': 'application/json' } })), { status: 'error' });
  assert.deepEqual(await fetchOEmbed(found, async () => json({ author_name: 'senza titolo' })), { status: 'error' });
  assert.deepEqual(await fetchOEmbed(found, async () => json([1, 2])), { status: 'error' });
  assert.deepEqual(await fetchOEmbed(found, async () => { throw new TypeError('rete giù'); }), { status: 'error' });
});

test('anteprime: tempo (3 secondi di base), peso e contenuto della risposta hanno un tetto', async () => {
  const found = detectProvider(normalizeLink(YT_LINK));
  // Una risposta che non arriva: si rinuncia al tempo dato, e la richiesta viene annullata.
  let aborted = false;
  const started = Date.now();
  const slow = await fetchOEmbed(found, (url, init) => new Promise((resolve, reject) => {
    init.signal.addEventListener('abort', () => { aborted = true; reject(new Error('annullata')); });
  }), { timeoutMs: 120 });
  assert.deepEqual(slow, { status: 'error' });
  assert.ok(Date.now() - started < 1500);
  assert.equal(aborted, true);

  // Un corpo oltre 64 kB, dichiarato o no, non si legge intero.
  const big = JSON.stringify({ title: 'x', pad: 'y'.repeat(OEMBED_MAX_BYTES) });
  assert.deepEqual(await fetchOEmbed(found, async () => new Response(big, { status: 200, headers: { 'content-type': 'application/json' } })), { status: 'error' });
  assert.deepEqual(await fetchOEmbed(found, async () => new Response('{}', { status: 200, headers: { 'content-type': 'application/json', 'content-length': String(OEMBED_MAX_BYTES + 1) } })), { status: 'error' });
  const stream = new ReadableStream({ pull(controller) { controller.enqueue(new Uint8Array(16 * 1024).fill(32)); } });
  assert.deepEqual(await fetchOEmbed(found, async () => new Response(stream, { status: 200, headers: { 'content-type': 'application/json' } })), { status: 'error' }, 'un flusso senza fine');

  // Cosa si fida della risposta: titoli puliti e corti, miniature solo dagli host del sito.
  const RLO = String.fromCodePoint(0x202e);
  const messy = await fetchOEmbed(found, async () => json({ title: `  Ciao${RLO}\n\tmondo ${'x'.repeat(300)}`, author_name: 'A'.repeat(200), thumbnail_url: 'https://evil.example/t.jpg' }));
  assert.equal(messy.status, 'ok');
  assert.ok(![...messy.title].some((ch) => ch.codePointAt(0) < 32 || ch === RLO));
  assert.ok([...messy.title].length <= 140 && messy.title.startsWith('Ciao mondo x'));
  assert.ok([...messy.author].length <= 80);
  assert.equal(messy.thumbnail, 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg', 'quella di YouTube la fa il server, non la risposta');
  const sc = detectProvider(normalizeLink(SC_LINK));
  assert.equal((await fetchOEmbed(sc, async () => json({ ...SC, thumbnail_url: 'https://evil.example/t.jpg' }))).thumbnail, null, 'host non del sito: niente miniatura');
  assert.equal((await fetchOEmbed(sc, async () => json({ ...SC, thumbnail_url: 'http://i1.sndcdn.com/a.jpg' }))).thumbnail, null, 'solo https');
  assert.equal((await fetchOEmbed(sc, async () => json({ ...SC, thumbnail_url: 'https://i1.sndcdn.com.evil.example/a.jpg' }))).thumbnail, null);
  assert.equal((await fetchOEmbed(sc, async () => json(SC))).title, 'Flickermood', 'senza «by Autore»');
  const sp = detectProvider(normalizeLink(SP_LINK));
  assert.equal((await fetchOEmbed(sp, async () => json(SP))).thumbnail, SP.thumbnail_url);
  assert.equal((await fetchOEmbed(sp, async () => json({ ...SP, thumbnail_url: 'https://i.scdn.co/image/abc' }))).thumbnail, 'https://i.scdn.co/image/abc');
});

// ---------- Anteprime: la rotta ----------

// Un Worker con l'oEmbed finto: tiene il conto di chi ha chiamato e cosa.
function oembedWorld(over = {}) {
  const log = [];
  const state = { reply: (request, kind) => json({ youtube: YT, spotify: SP, soundcloud: SC }[kind]), ...over };
  const outbound = async (request) => {
    const url = new URL(request.url);
    const kind = { 'www.youtube.com': 'youtube', 'open.spotify.com': 'spotify', 'soundcloud.com': 'soundcloud' }[url.hostname];
    if (!kind) return null;
    log.push(request.url);
    return state.reply(request, kind);
  };
  return { log, state, outbound };
}

const preview = (who, owner, link, headers) => w.call('GET', `/v1/users/${owner.handle}/link-preview?url=${encodeURIComponent(link)}`, null, who.token, headers);

test('anteprima: YouTube, Spotify e SoundCloud col loro titolo; una riga in D1 per link, un solo download al giorno', async () => {
  const world = oembedWorld();
  const server = await startWorker({ outbound: world.outbound });
  try {
    const anna = await server.account('musicale');
    const bruno = await server.account('curioso');
    const set = await server.call('PATCH', '/v1/me', {
      links: [{ kind: 'youtube', url: YT_LINK }, { kind: 'spotify', url: SP_LINK }, { kind: 'soundcloud', url: SC_LINK }, { kind: 'instagram', url: 'https://instagram.com/anna' }],
    }, anna.token);
    assert.equal(set.status, 200, set.text);
    const get = (who, link, headers) => server.call('GET', `/v1/users/${anna.handle}/link-preview?url=${encodeURIComponent(link)}`, null, who.token, headers);

    const yt = await get(bruno, YT_LINK);
    assert.equal(yt.status, 200, yt.text);
    assert.deepEqual(yt.body, { preview: { provider: 'youtube', type: 'video', url: YT_LINK, title: YT.title, author: 'Rick Astley', thumbnail: YT.thumbnail_url } });
    assert.match(yt.headers.get('cache-control'), /private/);
    const sp = await get(bruno, SP_LINK);
    assert.deepEqual(sp.body.preview, { provider: 'spotify', type: 'track', url: SP_LINK, title: SP.title, author: null, thumbnail: SP.thumbnail_url });
    const sc = await get(anna, SC_LINK);
    assert.deepEqual(sc.body.preview, { provider: 'soundcloud', type: 'track', url: SC_LINK, title: 'Flickermood', author: 'Forss', thumbnail: SC.thumbnail_url });
    assert.deepEqual(world.log, [
      'https://www.youtube.com/oembed?format=json&url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3DdQw4w9WgXcQ',
      'https://open.spotify.com/oembed?url=https%3A%2F%2Fopen.spotify.com%2Ftrack%2F4cOdK2wGLETKBW3PvgPWqT',
      'https://soundcloud.com/oembed?format=json&url=https%3A%2F%2Fsoundcloud.com%2Fforss%2Fflickermood',
    ]);
    assert.equal((await server.db.prepare('SELECT count(*) AS n FROM link_previews').first()).n, 3);

    // Un altro modo di scrivere lo stesso video, un altro visitatore, un'altra persona che lo mette: tutto dalla cache.
    const carla = await server.account('terza');
    await server.call('PATCH', '/v1/me', { links: [{ kind: 'youtube', url: 'https://youtu.be/dQw4w9WgXcQ?si=altro' }] }, carla.token);
    const other = await server.call('GET', `/v1/users/${carla.handle}/link-preview?url=${encodeURIComponent('https://youtu.be/dQw4w9WgXcQ?si=altro')}`, null, bruno.token);
    assert.equal(other.body.preview.title, YT.title);
    await get(carla, YT_LINK);
    assert.equal(world.log.length, 3, 'nessun download in più');

    // Il giorno dopo si riscarica una volta sola.
    const day = 86_400_000;
    await get(bruno, YT_LINK, at(Date.now() + day + 1000));
    assert.equal(world.log.length, 4);
    await get(bruno, YT_LINK, at(Date.now() + day + 2000));
    assert.equal(world.log.length, 4);
  } finally {
    await server.dispose();
  }
});

test('anteprima: il Worker non scarica mai un indirizzo che non sia di una persona o che non sia previsto', async () => {
  const world = oembedWorld();
  const server = await startWorker({ outbound: world.outbound });
  try {
    const anna = await server.account('sola');
    const bruno = await server.account('altro');
    await server.call('PATCH', '/v1/me', {
      links: [
        { kind: 'website', url: 'https://example.com/https://www.youtube.com/watch?v=dQw4w9WgXcQ' }, { kind: 'instagram', url: 'https://instagram.com/anna' },
        { kind: 'youtube', url: 'https://www.youtube.com.evil.example/watch?v=dQw4w9WgXcQ' }, { kind: 'youtube', url: 'https://www.youtube.com/@RickAstleyYT' },
      ],
    }, anna.token);
    const get = (link, who = bruno) => server.call('GET', `/v1/users/${anna.handle}/link-preview?url=${encodeURIComponent(link)}`, null, who.token);
    // Un link del profilo ma senza anteprima prevista: { preview: null } e nessuna richiesta fuori.
    for (const link of ['https://example.com/https://www.youtube.com/watch?v=dQw4w9WgXcQ', 'https://instagram.com/anna', 'https://www.youtube.com.evil.example/watch?v=dQw4w9WgXcQ', 'https://www.youtube.com/@RickAstleyYT']) {
      const res = await get(link);
      assert.equal(res.status, 200, link);
      assert.deepEqual(res.body, { preview: null }, link);
    }
    // Un indirizzo che non è nel profilo di quella persona, anche se è un video vero: 404, e nessuna richiesta fuori.
    assert.equal((await get(YT_LINK)).status, 404);
    assert.equal((await get(YT_LINK)).body.error, 'not_found');
    // Indirizzi sbagliati: 400.
    for (const bad of ['', 'http://www.youtube.com/watch?v=dQw4w9WgXcQ', 'https://user:pw@www.youtube.com/watch?v=dQw4w9WgXcQ', 'javascript:alert(1)']) {
      const res = await get(bad);
      assert.equal(res.status, 400, bad);
      assert.equal(res.body.error, 'invalid_url');
    }
    assert.equal((await server.call('GET', `/v1/users/${anna.handle}/link-preview`, null, bruno.token)).status, 400);
    // Senza sessione, per una persona che non c'è, o col blocco: come tutto il resto.
    assert.equal((await server.call('GET', `/v1/users/${anna.handle}/link-preview?url=${encodeURIComponent(YT_LINK)}`)).status, 401);
    assert.equal((await server.call('GET', `/v1/users/nessuno/link-preview?url=${encodeURIComponent(YT_LINK)}`, null, bruno.token)).status, 404);
    await server.call('PATCH', '/v1/me', { links: [{ kind: 'youtube', url: YT_LINK }] }, anna.token);
    assert.equal((await get(YT_LINK)).status, 200);
    await server.call('POST', '/v1/blocks', { user_id: bruno.id }, anna.token);
    assert.equal((await get(YT_LINK)).status, 404, 'chi è bloccato non vede nemmeno le anteprime');
    assert.equal((await server.call('POST', `/v1/users/${anna.handle}/link-preview`, null, anna.token)).status, 405);
    assert.equal(world.log.length, 1, 'l’unica richiesta fuori è quella del video del profilo');
  } finally {
    await server.dispose();
  }
});

test('anteprima: reindirizzamento, errore, tempo scaduto e risposta enorme non danno anteprima e non si ritentano subito', async () => {
  const world = oembedWorld();
  const server = await startWorker({ outbound: world.outbound, bindings: { LINK_PREVIEW_TIMEOUT_MS: '150' } });
  try {
    const anna = await server.account('storta');
    await server.call('PATCH', '/v1/me', { links: [{ kind: 'youtube', url: YT_LINK }, { kind: 'spotify', url: SP_LINK }, { kind: 'soundcloud', url: SC_LINK }] }, anna.token);
    const get = (link, headers) => server.call('GET', `/v1/users/${anna.handle}/link-preview?url=${encodeURIComponent(link)}`, null, anna.token, headers);

    // Un 302 verso un altro host: non lo si segue, e a evil.example non arriva niente.
    world.state.reply = () => new Response(null, { status: 302, headers: { location: 'https://evil.example/steal' } });
    assert.deepEqual((await get(YT_LINK)).body, { preview: null });
    assert.deepEqual(world.log.length, 1);
    assert.equal((await server.db.prepare('SELECT status FROM link_previews').first()).status, 'error');
    // Entro l'ora non si riprova; dopo sì.
    await get(YT_LINK, at(Date.now() + 30 * 60_000));
    assert.equal(world.log.length, 1);
    world.state.reply = (request, kind) => json({ youtube: YT, spotify: SP, soundcloud: SC }[kind]);
    assert.equal((await get(YT_LINK, at(Date.now() + 61 * 60_000))).body.preview.title, YT.title);
    assert.equal(world.log.length, 2);

    // Tempo scaduto: risposta presto (150 ms qui, 3 secondi di base), niente anteprima.
    world.state.reply = async () => { await sleep(1500); return json(SP); };
    const started = Date.now();
    assert.deepEqual((await get(SP_LINK)).body, { preview: null });
    assert.ok(Date.now() - started < 1200, 'non aspetta la risposta lenta');

    // Una risposta enorme.
    world.state.reply = () => new Response(JSON.stringify({ ...SC, pad: 'x'.repeat(200_000) }), { status: 200, headers: { 'content-type': 'application/json' } });
    assert.deepEqual((await get(SC_LINK)).body, { preview: null });

    // Il sito dice che non c'è (video privato): «gone», un giorno intero senza richiedere.
    world.state.reply = () => new Response('{"error":"not found"}', { status: 404, headers: { 'content-type': 'application/json' } });
    const before = world.log.length;
    assert.deepEqual((await get(SC_LINK, at(Date.now() + 2 * 3_600_000))).body, { preview: null });
    assert.equal(world.log.length, before + 1);
    assert.equal((await server.db.prepare("SELECT status FROM link_previews WHERE provider = 'soundcloud'").first()).status, 'gone');
    await get(SC_LINK, at(Date.now() + 3 * 3_600_000));
    assert.equal(world.log.length, before + 1, 'gone vale un giorno');

    // Un errore dopo un'anteprima buona: resta quella vecchia.
    world.state.reply = (request, kind) => json({ youtube: YT, spotify: SP, soundcloud: SC }[kind]);
    assert.equal((await get(YT_LINK, at(Date.now() + 3 * 86_400_000))).body.preview.title, YT.title);
    world.state.reply = () => new Response('giù', { status: 503 });
    const stale = await get(YT_LINK, at(Date.now() + 5 * 86_400_000));
    assert.equal(stale.body.preview.title, YT.title, 'un errore non cancella un’anteprima buona');
  } finally {
    await server.dispose();
  }
});

test('anteprima: un tetto per account (e per tutti) ai download nuovi; la cache si legge sempre', async () => {
  const world = oembedWorld();
  const server = await startWorker({ outbound: world.outbound, bindings: { LINK_PREVIEW_USER_PER_HOUR: '2', LINK_PREVIEW_ALL_PER_HOUR: '3' } });
  try {
    const anna = await server.account('veloce');
    const bruno = await server.account('lento');
    const carla = await server.account('terzo');
    const links = ['dQw4w9WgXcQ', 'aaaaaaaaaaa', 'bbbbbbbbbbb', 'ccccccccccc'].map((id) => ({ kind: 'youtube', url: `https://www.youtube.com/watch?v=${id}` }));
    await server.call('PATCH', '/v1/me', { links }, anna.token);
    const get = (who, n, headers) => server.call('GET', `/v1/users/${anna.handle}/link-preview?url=${encodeURIComponent(links[n].url)}`, null, who.token, headers);
    assert.equal((await get(bruno, 0)).status, 200);
    assert.equal((await get(bruno, 1)).status, 200);
    const third = await get(bruno, 2);
    assert.equal(third.status, 429, 'il terzo nuovo di bruno');
    assert.equal(third.body.error, 'rate_limited');
    assert.equal((await get(bruno, 0)).status, 200, 'quelli in cache si leggono lo stesso');
    // Un altro account ha il suo tetto, ma c'è anche quello per tutti (3 in tutto).
    assert.equal((await get(carla, 2)).status, 200);
    assert.equal((await get(carla, 3)).status, 429, 'il tetto per tutti');
    assert.equal(world.log.length, 3);
    // Passata l'ora, di nuovo.
    assert.equal((await get(carla, 3, at(Date.now() + 3_700_000))).status, 200);
  } finally {
    await server.dispose();
  }
});
