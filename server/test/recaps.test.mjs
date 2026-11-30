// «Year in music» condiviso: controlli stretti sulla scheda, chi la vede (amici, tutti, blocchi), le ore nascoste
// fuori dalla classifica, l'avviso agli amici al massimo ogni 7 giorni, Remove che cancella tutto, la pagina pubblica.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, at } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const card = (extra = {}) => ({
  period: 'year',
  year: 2026,
  total_seconds: 212 * 3600,
  listener: 'night-owl',
  top_artists: ['Tame Impala', 'Bonobo', 'Little Simz'],
  top_songs: [{ title: 'Dracula', artist: 'Tame Impala' }, { title: 'Kerala', artist: 'Bonobo' }],
  top_genres: ['Electro', 'Rock'],
  longest_streak: 41,
  busiest_day: '2026-09-27',
  ...extra,
});
const share = (who, body, headers) => w.call('PUT', '/v1/me/recap', body, who.token, headers);
const recapOf = (viewer, handle) => w.call('GET', `/v1/users/${handle}/recap`, null, viewer.token);
const notifications = async (who) => (await w.call('GET', '/v1/notifications', null, who.token)).body.items.filter((n) => n.kind === 'recap_shared');

test('di base non c’è nessuna scheda condivisa', async () => {
  const anna = await w.account('r_base');
  const me = await w.call('GET', '/v1/me/recap', null, anna.token);
  assert.equal(me.status, 200);
  assert.equal(me.body.recap, null);
});

test('si condivide con gli amici: la vedo io, la vede un amico, non la vede chi non è amico', async () => {
  const anna = await w.account('r_amici');
  const bruno = await w.account('r_amici_b');
  const carla = await w.account('r_amici_c');
  await w.befriend(anna, bruno);
  const res = await share(anna, { recap: card(), visibility: 'friends' });
  assert.equal(res.status, 200, res.text);
  assert.equal(res.body.recap.visibility, 'friends');
  assert.equal(res.body.recap.public_url, null);
  assert.equal(res.body.told_friends, false);
  assert.equal(res.body.recap.total_seconds, 212 * 3600);

  const mine = await w.call('GET', '/v1/me/recap', null, anna.token);
  assert.deepEqual(mine.body.recap.top_songs, card().top_songs);

  const seen = await recapOf(bruno, anna.handle);
  assert.equal(seen.status, 200);
  assert.equal(seen.body.recap.listener, 'night-owl');
  assert.deepEqual(seen.body.recap.top_artists, ['Tame Impala', 'Bonobo', 'Little Simz']);
  // l'indirizzo pubblico e l'immagine li vede solo chi l'ha condivisa
  assert.equal('public_url' in seen.body.recap, false);

  // chi non è amico non sa nemmeno che c'è
  assert.deepEqual((await recapOf(carla, anna.handle)).body, { recap: null });
  // e la pagina pubblica non esiste
  const page = await w.raw(`/v1/recap/${anna.handle}`);
  assert.equal(page.status, 404);
  assert.match(await page.text(), /Nothing here/);
});

test('con «everyone» la vede chiunque abbia un account, e c’è la pagina pubblica senza accesso', async () => {
  const anna = await w.account('r_tutti');
  const carla = await w.account('r_tutti_c');
  const res = await share(anna, { recap: card({ top_songs: [{ title: '<script>alert(1)</script>', artist: 'A & B' }] }), visibility: 'everyone' });
  assert.equal(res.status, 200, res.text);
  assert.match(res.body.recap.public_url, new RegExp(`/v1/recap/${anna.handle}$`));
  assert.equal((await recapOf(carla, anna.handle)).body.recap.period, 'year');

  const page = await w.raw(`/v1/recap/${anna.handle}`);
  assert.equal(page.status, 200);
  assert.equal(page.headers.get('x-robots-tag'), 'noindex, nofollow');
  assert.equal(page.headers.get('cache-control'), 'no-store');
  assert.match(page.headers.get('content-security-policy'), /default-src 'none'/);
  const html = await page.text();
  assert.match(html, /<meta name="robots" content="noindex, nofollow">/);
  assert.match(html, /Night owl/);
  assert.match(html, /212/);
  assert.match(html, /2026/);
  // tutto quello che arriva dal client è scappato
  assert.equal(html.includes('<script>'), false);
  assert.match(html, /&lt;script&gt;/);
  assert.match(html, /A &amp; B/);
});

test('un blocco toglie la scheda, in tutti e due i versi', async () => {
  const anna = await w.account('r_blocco');
  const bruno = await w.account('r_blocco_b');
  await w.befriend(anna, bruno);
  assert.equal((await share(anna, { recap: card(), visibility: 'everyone' })).status, 200);
  assert.notEqual((await recapOf(bruno, anna.handle)).body.recap, null);
  assert.equal((await w.call('POST', '/v1/blocks', { user_id: anna.id }, bruno.token)).status, 204);
  assert.equal((await recapOf(bruno, anna.handle)).body.recap, null);
});

test('le ore spariscono per gli altri se chi condivide non sta in classifica, anche se lo spegne dopo', async () => {
  const anna = await w.account('r_ore');
  const bruno = await w.account('r_ore_b');
  await w.befriend(anna, bruno);
  assert.equal((await share(anna, { recap: card(), visibility: 'everyone' })).status, 200);
  assert.equal((await recapOf(bruno, anna.handle)).body.recap.total_seconds, 212 * 3600);
  await w.call('PATCH', '/v1/me', { privacy: { leaderboard: false } }, anna.token);
  const seen = (await recapOf(bruno, anna.handle)).body.recap;
  assert.equal('total_seconds' in seen, false);
  assert.equal(seen.listener, 'night-owl');
  // la pagina pubblica nemmeno
  const html = await (await w.raw(`/v1/recap/${anna.handle}`)).text();
  assert.equal(html.includes('hours listened'), false);
  // io le vedo sempre
  assert.equal((await w.call('GET', '/v1/me/recap', null, anna.token)).body.recap.total_seconds, 212 * 3600);
});

test('le parti spente non ci sono: si manda solo quello che si vuole mostrare', async () => {
  const anna = await w.account('r_parti');
  const res = await share(anna, { recap: { period: 'all_time', top_artists: ['Bonobo'] }, visibility: 'friends' });
  assert.equal(res.status, 200, res.text);
  const { recap } = res.body;
  assert.equal(recap.period, 'all_time');
  for (const key of ['total_seconds', 'listener', 'top_songs', 'top_genres', 'longest_streak', 'busiest_day', 'year']) assert.equal(key in recap, false, key);
});

test('la scheda si controlla: chiavi sconosciute, frasi al posto del tipo, liste lunghe, giorni finti', async () => {
  const anna = await w.account('r_controlli');
  const bad = [
    { recap: card({ extra: 1 }), visibility: 'friends' },
    { recap: card({ listener: 'A big part of your listening happens at night' }), visibility: 'friends' },
    { recap: card({ top_artists: ['a', 'b', 'c', 'd', 'e', 'f'] }), visibility: 'friends' },
    { recap: card({ top_genres: ['a', 'b', 'c', 'd'] }), visibility: 'friends' },
    { recap: card({ busiest_day: '2026-02-30' }), visibility: 'friends' },
    { recap: card({ total_seconds: -5 }), visibility: 'friends' },
    { recap: card({ top_songs: [{ title: 'x', artist: 'y', url: 'https://example.com' }] }), visibility: 'friends' },
    { recap: { period: 'last_30_days', year: 2026, top_artists: ['x'] }, visibility: 'friends' },
    { recap: { period: 'year', top_artists: ['x'] }, visibility: 'friends' },
    { recap: { period: 'all_time' }, visibility: 'friends' },
    { recap: card(), visibility: 'public' },
    { recap: card(), visibility: 'friends', comment: 'ciao' },
  ];
  for (const body of bad) {
    const res = await share(anna, body);
    assert.equal(res.status, 400, JSON.stringify(body));
  }
  assert.equal((await w.call('GET', '/v1/me/recap', null, anna.token)).body.recap, null);
});

test('«Tell my friends» avvisa gli amici una volta: Update non avvisa di nuovo, e non più di una volta in 7 giorni', async () => {
  const anna = await w.account('r_avvisa');
  const bruno = await w.account('r_avvisa_b');
  const carla = await w.account('r_avvisa_c');
  const dario = await w.account('r_avvisa_d');
  await w.befriend(anna, bruno);
  await w.befriend(anna, carla);
  const t0 = 1_800_000_000_000;
  const first = await share(anna, { recap: card(), visibility: 'friends', tell_friends: true }, at(t0));
  assert.equal(first.body.told_friends, true);
  for (const friend of [bruno, carla]) {
    const got = await notifications(friend);
    assert.equal(got.length, 1);
    assert.equal(got[0].from.handle, anna.handle);
    assert.deepEqual(got[0].data, {});
  }
  // chi non è amico non riceve niente
  assert.equal((await notifications(dario)).length, 0);
  // Update il giorno dopo, anche con l'interruttore acceso: nessun avviso nuovo
  const update = await share(anna, { recap: card({ total_seconds: 213 * 3600 }), visibility: 'friends', tell_friends: true }, at(t0 + 86_400_000));
  assert.equal(update.body.told_friends, false);
  assert.equal((await notifications(bruno)).length, 1);
  // dopo 7 giorni sì, e l'avviso vecchio lascia il posto a quello nuovo
  const later = await share(anna, { recap: card(), visibility: 'friends', tell_friends: true }, at(t0 + 8 * 86_400_000));
  assert.equal(later.body.told_friends, true);
  assert.equal((await notifications(bruno)).length, 1);
});

test('Remove toglie scheda, avvisi e pagina pubblica, e non si può aggirare il limite degli avvisi', async () => {
  const anna = await w.account('r_togli');
  const bruno = await w.account('r_togli_b');
  await w.befriend(anna, bruno);
  const t0 = 1_800_000_000_000;
  await share(anna, { recap: card(), visibility: 'everyone', tell_friends: true }, at(t0));
  assert.equal((await notifications(bruno)).length, 1);
  assert.equal((await w.call('DELETE', '/v1/me/recap', null, anna.token)).status, 204);
  assert.equal((await w.call('GET', '/v1/me/recap', null, anna.token)).body.recap, null);
  assert.equal((await recapOf(bruno, anna.handle)).body.recap, null);
  assert.equal((await notifications(bruno)).length, 0);
  assert.equal((await w.raw(`/v1/recap/${anna.handle}`)).status, 404);
  // togliere e rimettere subito non manda un altro avviso
  const again = await share(anna, { recap: card(), visibility: 'friends', tell_friends: true }, at(t0 + 60_000));
  assert.equal(again.body.told_friends, false);
  assert.equal((await notifications(bruno)).length, 0);
  // togliere due volte va bene
  assert.equal((await w.call('DELETE', '/v1/me/recap', null, anna.token)).status, 204);
  assert.equal((await w.call('DELETE', '/v1/me/recap', null, anna.token)).status, 204);
});

// Un PNG vero di 1 pixel.
const png = () => Uint8Array.from(Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64'));
const putImage = (who) => w.raw('/v1/me/recap/image', { method: 'PUT', headers: { authorization: `Bearer ${who.token}`, 'content-type': 'image/png' }, body: png() });

test('l’immagine dell’anteprima: solo con «everyone», finisce nella pagina, va via passando agli amici', async () => {
  const anna = await w.account('r_immagine');
  assert.equal((await putImage(anna)).status, 409);
  await share(anna, { recap: card(), visibility: 'friends' });
  assert.equal((await putImage(anna)).status, 409);
  await share(anna, { recap: card(), visibility: 'everyone' });
  const up = await putImage(anna);
  assert.equal(up.status, 200);
  const { image } = await up.json();
  assert.match(image.url, /\/v1\/media\//);
  const html = await (await w.raw(`/v1/recap/${anna.handle}`)).text();
  assert.match(html, /<meta property="og:image" content="https:\/\/player\.test\/v1\/media\//);
  const key = image.url.split('/').pop();
  assert.ok(await w.bucket.get(key));
  // l'anteprima deve poter sparire presto anche dalle cache: niente anno di cache come le foto
  assert.equal((await w.raw(image.url)).headers.get('cache-control'), 'public, max-age=300');
  // agli amici: l'immagine va via, anche da R2
  await share(anna, { recap: card(), visibility: 'friends' });
  assert.equal((await w.call('GET', '/v1/me/recap', null, anna.token)).body.recap.image, null);
  assert.equal(await w.bucket.get(key), null);
});

test('cancellare l’account cancella la scheda', async () => {
  const anna = await w.account('r_account');
  await share(anna, { recap: card(), visibility: 'everyone' });
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM recaps WHERE user_id = ?1').bind(anna.id).first()).n, 1);
  const res = await w.call('DELETE', '/v1/me', { password: 'password-lunga' }, anna.token);
  assert.ok(res.status === 204 || res.status === 200, res.text);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM recaps WHERE user_id = ?1').bind(anna.id).first()).n, 0);
  assert.equal((await w.raw(`/v1/recap/${anna.handle}`)).status, 404);
});

test('ogni Update toglie l’immagine di prima: non deve mostrare parti appena spente', async () => {
  const anna = await w.account('r_update_img');
  await share(anna, { recap: card(), visibility: 'everyone' });
  const { image } = await (await putImage(anna)).json();
  const key = image.url.split('/').pop();
  const res = await share(anna, { recap: card({ total_seconds: undefined }), visibility: 'everyone' });
  assert.equal(res.body.recap.image, null);
  assert.equal(await w.bucket.get(key), null);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM media WHERE key = ?1').bind(key).first()).n, 0);
  const html = await (await w.raw(`/v1/recap/${anna.handle}`)).text();
  assert.equal(html.includes('og:image'), false);
});

test('fuori dalla classifica l’anteprima (disegnata con le ore) non esce dalla pagina pubblica', async () => {
  const anna = await w.account('r_ore_img');
  await share(anna, { recap: card(), visibility: 'everyone' });
  assert.equal((await putImage(anna)).status, 200);
  assert.match(await (await w.raw(`/v1/recap/${anna.handle}`)).text(), /og:image/);
  await w.call('PATCH', '/v1/me', { privacy: { leaderboard: false } }, anna.token);
  const html = await (await w.raw(`/v1/recap/${anna.handle}`)).text();
  assert.equal(html.includes('og:image'), false);
  assert.match(html, /<meta property="og:title" content="r_ore_img&#39;s 2026 in music">|<meta property="og:title" content="[^"]*2026 in music">/);
});

test('senza amici non si avvisa nessuno e il turno dei 7 giorni resta', async () => {
  const anna = await w.account('r_soli');
  const bruno = await w.account('r_soli_b');
  const t0 = 1_800_000_000_000;
  const alone = await share(anna, { recap: card(), visibility: 'friends', tell_friends: true }, at(t0));
  assert.equal(alone.body.told_friends, false);
  await w.befriend(anna, bruno);
  const later = await share(anna, { recap: card(), visibility: 'friends', tell_friends: true }, at(t0 + 86_400_000));
  assert.equal(later.body.told_friends, true);
  assert.equal((await notifications(bruno)).length, 1);
});

test('chi smette di essere amico perde anche l’avviso', async () => {
  const anna = await w.account('r_exa');
  const bruno = await w.account('r_exa_b');
  await w.befriend(anna, bruno);
  await share(anna, { recap: card(), visibility: 'friends', tell_friends: true });
  assert.equal((await notifications(bruno)).length, 1);
  assert.equal((await w.call('DELETE', `/v1/friends/${anna.id}`, null, bruno.token)).status, 204);
  assert.equal((await notifications(bruno)).length, 0);
  assert.equal((await recapOf(bruno, anna.handle)).body.recap, null);
});
