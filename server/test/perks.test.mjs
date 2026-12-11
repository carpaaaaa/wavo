// I bonus (src/perks.js). Dei membri, chi ha il badge member (qualsiasi livello) o founder: il bordo della scheda, gli
// stili riservati dell'anello, l'immagine dietro la scheda. Le stanze pubbliche (titolo, riga, consigliati) invece con
// qualsiasi sostegno: supporter, member, founder o contributor. E theme.mix, che è per tutti. Tre worker: uno per profili e stanze, uno per l'elenco dei consigliati (lì il registro si azzera a ogni
// prova), uno con le stanze vuote che si chiudono in fretta e il limitatore delle ricerche stretto.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, track, sleep, runSqlFile } from './worker.mjs';
import { peek, listCacheSeconds } from '../src/jams.js';

let w;
let wl;
before(async () => {
  w = await startWorker();
  wl = await startWorker();
});
after(async () => {
  await w?.dispose();
  await wl?.dispose();
});

// Un badge dato a mano, come fanno le prove dei badge. `expires`: l'istante in cui un member disdetto finisce.
const giveBadge = (worker, who, id, { tier = null, expires = null } = {}) =>
  worker.db
    .prepare(`INSERT INTO user_badges (user_id, badge_id, season, rank, tier, expires_at, awarded_at) VALUES (?1, ?2, '', NULL, ?3, ?4, ?5)`)
    .bind(who.id, id, id === 'member' ? (tier ?? 1) : tier, expires, Date.now())
    .run();
const expireMember = (worker, who) =>
  worker.db.prepare(`UPDATE user_badges SET expires_at = ?2 WHERE user_id = ?1 AND badge_id = 'member'`).bind(who.id, Date.now() - 1000).run();
const renewMember = (worker, who) =>
  worker.db.prepare(`UPDATE user_badges SET expires_at = NULL WHERE user_id = ?1 AND badge_id = 'member'`).bind(who.id).run();

const patch = (who, body) => w.call('PATCH', '/v1/me', body, who.token);
const me = async (who) => (await w.call('GET', '/v1/me', null, who.token)).body;
const seenBy = async (viewer, target) => (await w.call('GET', `/v1/users/${target.handle}`, null, viewer.token)).body.user;
const put = (path, token, body) => w.raw(path, { method: 'PUT', headers: { authorization: `Bearer ${token}` }, body });
const png = () => Uint8Array.from(Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64'));
const refusedAsMembersOnly = (res, label) => {
  assert.equal(res.status, 403, `${label}: ${res.text}`);
  assert.equal(res.body.error, 'members_only', label);
  assert.equal(typeof res.body.message, 'string');
};
// Le stanze pubbliche senza nessun sostegno: un codice suo, perché il testo per chi usa l'app è un altro.
const refusedAsSupportersOnly = (res, label) => {
  assert.equal(res.status, 403, `${label}: ${res.text}`);
  assert.equal(res.body.error, 'supporters_only', label);
  assert.equal(typeof res.body.message, 'string');
};

// ---------- Il diritto ----------

test('perks in GET /v1/me: member per member di qualsiasi livello, founder o founder_friend; rooms anche per supporter e contributor', async () => {
  const plain = await w.account('senza.bonus');
  assert.deepEqual((await me(plain)).perks, { member: false, rooms: false });

  for (const tier of [1, 2, 3]) {
    const member = await w.account(`membro.${tier}`);
    await giveBadge(w, member, 'member', { tier });
    assert.deepEqual((await me(member)).perks, { member: true, rooms: true }, `member livello ${tier}`);
  }
  const founder = await w.account('fondatore');
  await giveBadge(w, founder, 'founder');
  assert.deepEqual((await me(founder)).perks, { member: true, rooms: true }, 'founder ha tutto');

  // Le stanze pubbliche vengono con qualsiasi sostegno: una donazione (supporter, per sempre) o il badge contributor.
  for (const id of ['supporter', 'contributor']) {
    const other = await w.account(`solo.${id}`);
    await giveBadge(w, other, id);
    assert.deepEqual((await me(other)).perks, { member: false, rooms: true }, `${id}: le stanze sì, il profilo no`);
  }
  // founder_friend («GOAT» nelle app) apre tutto come founder: scelta di carpa dell'11 dicembre 2026.
  const goat = await w.account('solo.founder.friend');
  await giveBadge(w, goat, 'founder_friend');
  assert.deepEqual((await me(goat)).perks, { member: true, rooms: true }, 'founder_friend ha tutto');
  const early = await w.account('solo.early.supporter');
  await giveBadge(w, early, 'early_supporter');
  assert.deepEqual((await me(early)).perks, { member: false, rooms: false }, 'early_supporter da solo non basta');

  // Un member disdetto vale fino alla fine del periodo pagato: passata quella, niente bonus.
  const leaving = await w.account('disdetto');
  await giveBadge(w, leaving, 'member', { expires: Date.now() + 3_600_000 });
  assert.deepEqual((await me(leaving)).perks, { member: true, rooms: true }, 'periodo pagato ancora in corso');
  await expireMember(w, leaving);
  assert.deepEqual((await me(leaving)).perks, { member: false, rooms: false }, 'scaduto');
  // PATCH risponde come GET: anche lui porta perks.
  assert.deepEqual((await patch(leaving, { bio: 'ciao' })).body.perks, { member: false, rooms: false });
  // Chi si era abbonato ha anche supporter (src/support.js): finita la membership le stanze restano.
  await giveBadge(w, leaving, 'supporter');
  assert.deepEqual((await me(leaving)).perks, { member: false, rooms: true }, 'ex membro con supporter');
});

// ---------- Il bordo della scheda ----------

test('plate: senza diritto 403 members_only e niente cambia; forma sbagliata 400; toglierlo si può sempre', async () => {
  const anna = await w.account('bordo.no');
  for (const style of ['gold', 'shadow', 'neon']) refusedAsMembersOnly(await patch(anna, { plate: { style } }), style);
  // Tutto o niente: con un bordo rifiutato non passa nemmeno il resto.
  refusedAsMembersOnly(await patch(anna, { bio: 'nuova', plate: { style: 'gold' } }), 'insieme ad altro');
  assert.equal((await me(anna)).user.bio, '');
  assert.equal((await me(anna)).user.plate, null);

  for (const bad of [{ style: 'silver' }, { style: 'gold', color: '#000000' }, {}, { style: 3 }, 'gold', ['gold'], 7]) {
    const refused = await patch(anna, { plate: bad });
    assert.equal(refused.status, 400, JSON.stringify(bad));
    assert.equal(refused.body.error, 'invalid_plate');
  }
  const cleared = await patch(anna, { plate: null });
  assert.equal(cleared.status, 200, 'toglierlo non chiede il diritto');
  assert.equal(cleared.body.user.plate, null);

  const supporter = await w.account('bordo.supporter');
  await giveBadge(w, supporter, 'supporter');
  refusedAsMembersOnly(await patch(supporter, { plate: { style: 'gold' } }), 'supporter');
  // founder_friend sì, con tutti gli stili riservati, e si vede anche da fuori.
  const goat = await w.account('bordo.founder.friend');
  await giveBadge(w, goat, 'founder_friend');
  for (const style of ['gold', 'shadow', 'neon']) {
    const res = await patch(goat, { plate: { style }, avatar_ring: { color: '#F71735', style } });
    assert.equal(res.status, 200, `founder_friend ${style}: ${res.text}`);
    assert.deepEqual(res.body.user.plate, { style });
    assert.equal(res.body.user.avatar_ring.style, style);
  }
  assert.deepEqual((await seenBy(anna, goat)).plate, { style: 'neon' });
});

test('plate: con member o founder si salva e si vede nelle due viste; quando member scade sparisce, e torna col diritto', async () => {
  const anna = await w.account('bordo.si');
  const bruno = await w.account('bordo.guarda');
  await giveBadge(w, anna, 'member', { tier: 1 });
  for (const style of ['gold', 'shadow', 'neon']) {
    const res = await patch(anna, { plate: { style } });
    assert.equal(res.status, 200, res.text);
    assert.deepEqual(res.body.user.plate, { style });
  }
  assert.deepEqual((await me(anna)).user.plate, { style: 'neon' });
  assert.deepEqual((await seenBy(bruno, anna)).plate, { style: 'neon' });

  const founder = await w.account('bordo.fondatore');
  await giveBadge(w, founder, 'founder');
  assert.deepEqual((await patch(founder, { plate: { style: 'gold' } })).body.user.plate, { style: 'gold' });
  assert.deepEqual((await seenBy(bruno, founder)).plate, { style: 'gold' });

  // L'abbonamento finisce: il bordo non esce più (né per lei né per gli altri), ma resta salvato.
  await expireMember(w, anna);
  assert.equal((await me(anna)).user.plate, null);
  assert.equal((await seenBy(bruno, anna)).plate, null);
  assert.equal((await w.db.prepare('SELECT plate FROM users WHERE id = ?1').bind(anna.id).first()).plate, '{"style":"neon"}');
  refusedAsMembersOnly(await patch(anna, { plate: { style: 'gold' } }), 'scaduto');
  // Cambiare altro non lo tocca; col diritto di nuovo torna com'era.
  assert.equal((await patch(anna, { bio: 'di nuovo' })).body.user.plate, null);
  await renewMember(w, anna);
  assert.deepEqual((await seenBy(bruno, anna)).plate, { style: 'neon' });
  assert.equal((await patch(anna, { plate: null })).body.user.plate, null);
  assert.equal((await w.db.prepare('SELECT plate FROM users WHERE id = ?1').bind(anna.id).first()).plate, null);
});

// ---------- L'anello della foto ----------

test('avatar_ring: gold, shadow e neon solo coi bonus; indipendenti dal bordo; scaduto il diritto diventano solid', async () => {
  const anna = await w.account('anello.no');
  const bruno = await w.account('anello.guarda');
  for (const style of ['gold', 'shadow', 'neon']) {
    refusedAsMembersOnly(await patch(anna, { avatar_ring: { color: '#ff8800', style } }), style);
  }
  assert.equal((await me(anna)).user.avatar_ring, null, 'un rifiuto non cambia niente');
  // Gli stili di sempre restano per tutti.
  for (const style of ['none', 'solid', 'double', 'glow']) {
    assert.equal((await patch(anna, { avatar_ring: { color: '#ff8800', style } })).status, 200, style);
  }
  assert.equal((await patch(anna, { avatar_ring: { color: '#ff8800', style: 'silver' } })).body.error, 'invalid_avatar_ring');

  // Con una decorazione: quella libera passa anche senza bonus, con uno stile di sempre; con uno stile dei membri no, e
  // il rifiuto non cambia niente; una decorazione non sbloccata si ferma prima, col suo errore.
  const decorated = await patch(anna, { avatar_ring: { color: '#ff8800', style: 'solid', decoration: 'beads' } });
  assert.equal(decorated.status, 200, decorated.text);
  assert.deepEqual(decorated.body.user.avatar_ring, { color: '#FF8800', style: 'solid', decoration: 'beads' });
  assert.deepEqual((await seenBy(bruno, anna)).avatar_ring, { color: '#FF8800', style: 'solid', decoration: 'beads' });
  for (const style of ['gold', 'shadow', 'neon']) {
    refusedAsMembersOnly(await patch(anna, { avatar_ring: { color: '#ff8800', style, decoration: 'beads' } }), `${style} con decorazione`);
  }
  assert.deepEqual((await me(anna)).user.avatar_ring, { color: '#FF8800', style: 'solid', decoration: 'beads' }, 'niente è cambiato');
  const locked = await patch(anna, { avatar_ring: { color: '#ff8800', style: 'gold', decoration: 'orbit' } });
  assert.equal(locked.status, 403);
  assert.equal(locked.body.error, 'decoration_locked');

  const carla = await w.account('anello.si');
  await giveBadge(w, carla, 'member', { tier: 3 });
  for (const style of ['gold', 'shadow', 'neon']) {
    const res = await patch(carla, { avatar_ring: { color: '#00ffaa', style } });
    assert.equal(res.status, 200, res.text);
    assert.deepEqual(res.body.user.avatar_ring, { color: '#00FFAA', style });
  }
  // Bordo gold e anello shadow, con una decorazione libera: tutto insieme.
  const both = await patch(carla, { plate: { style: 'gold' }, avatar_ring: { color: '#00ffaa', style: 'shadow', decoration: 'beads' } });
  assert.equal(both.status, 200, both.text);
  assert.deepEqual(both.body.user.plate, { style: 'gold' });
  assert.deepEqual(both.body.user.avatar_ring, { color: '#00FFAA', style: 'shadow', decoration: 'beads' });
  assert.deepEqual((await seenBy(bruno, carla)).avatar_ring, { color: '#00FFAA', style: 'shadow', decoration: 'beads' });

  const founder = await w.account('anello.fondatore');
  await giveBadge(w, founder, 'founder');
  assert.equal((await patch(founder, { avatar_ring: { color: '#123456', style: 'neon' } })).status, 200);

  // Il diritto finisce: lo stile esce come solid, il colore e la decorazione libera restano; il bordo sparisce.
  await expireMember(w, carla);
  assert.deepEqual((await me(carla)).user.avatar_ring, { color: '#00FFAA', style: 'solid', decoration: 'beads' });
  assert.deepEqual((await seenBy(bruno, carla)).avatar_ring, { color: '#00FFAA', style: 'solid', decoration: 'beads' });
  assert.equal((await seenBy(bruno, carla)).plate, null);
  await renewMember(w, carla);
  assert.equal((await seenBy(bruno, carla)).avatar_ring.style, 'shadow', 'col diritto torna');
});

// ---------- dither, il nome di prima di neon ----------

test('dither: si accetta ancora in scrittura e si salva come neon; senza bonus 403 come neon; quello salvato si legge neon', async () => {
  const anna = await w.account('dither.no');
  const bruno = await w.account('dither.guarda');
  // Chi non ha i bonus prende 403 anche col nome di prima, e niente cambia.
  refusedAsMembersOnly(await patch(anna, { plate: { style: 'dither' } }), 'bordo dither');
  refusedAsMembersOnly(await patch(anna, { avatar_ring: { color: '#ff8800', style: 'dither' } }), 'anello dither');
  assert.equal((await me(anna)).user.plate, null);
  assert.equal((await me(anna)).user.avatar_ring, null);

  // Un client di prima che manda dither: risponde neon e nel database c'è neon.
  const carla = await w.account('dither.si');
  await giveBadge(w, carla, 'member', { tier: 2 });
  const old = await patch(carla, { plate: { style: 'dither' }, avatar_ring: { color: '#00ffaa', style: 'dither', decoration: 'beads' } });
  assert.equal(old.status, 200, old.text);
  assert.deepEqual(old.body.user.plate, { style: 'neon' });
  assert.deepEqual(old.body.user.avatar_ring, { color: '#00FFAA', style: 'neon', decoration: 'beads' });
  const row = await w.db.prepare('SELECT plate, avatar_ring FROM users WHERE id = ?1').bind(carla.id).first();
  assert.equal(row.plate, '{"style":"neon"}');
  assert.deepEqual(JSON.parse(row.avatar_ring), { color: '#00FFAA', style: 'neon', decoration: 'beads' });
  // Gli errori elencano solo i nomi di adesso.
  const silver = await patch(carla, { plate: { style: 'silver' } });
  assert.match(silver.body.message, /gold, shadow, neon/);
  assert.doesNotMatch(silver.body.message, /dither/);

  // Righe salvate prima del cambio, ancora con dither: si leggono neon per lei e per gli altri.
  await w.db.prepare(`UPDATE users SET plate = '{"style":"dither"}', avatar_ring = '{"color":"#00FFAA","style":"dither","decoration":"beads"}' WHERE id = ?1`)
    .bind(carla.id).run();
  assert.deepEqual((await me(carla)).user.plate, { style: 'neon' });
  assert.deepEqual((await me(carla)).user.avatar_ring, { color: '#00FFAA', style: 'neon', decoration: 'beads' });
  assert.deepEqual((await seenBy(bruno, carla)).plate, { style: 'neon' });
  assert.deepEqual((await seenBy(bruno, carla)).avatar_ring, { color: '#00FFAA', style: 'neon', decoration: 'beads' });
  // Finito il diritto: il bordo non esce e l'anello esce solid, come per gli altri stili dei membri.
  await expireMember(w, carla);
  assert.equal((await me(carla)).user.plate, null);
  assert.deepEqual((await seenBy(bruno, carla)).avatar_ring, { color: '#00FFAA', style: 'solid', decoration: 'beads' });
  await renewMember(w, carla);
  assert.deepEqual((await seenBy(bruno, carla)).plate, { style: 'neon' });
});

test('migrations/2026-11-30-neon.sql: riscrive dither in neon nel bordo e nell\'anello, tocca solo quelli, si può rilanciare', async () => {
  const [uno, due, tre] = [await w.account('migra.uno'), await w.account('migra.due'), await w.account('migra.tre')];
  const set = (who, plate, ring) => w.db.prepare('UPDATE users SET plate = ?2, avatar_ring = ?3 WHERE id = ?1').bind(who.id, plate, ring).run();
  await set(uno, '{"style":"dither"}', '{"color":"#FF8800","style":"dither","decoration":"orbit"}');
  await set(due, '{"style":"gold"}', '{"color":"#123456","style":"solid"}');
  await set(tre, null, 'non è json');
  const read = async (who) => w.db.prepare('SELECT plate, avatar_ring FROM users WHERE id = ?1').bind(who.id).first();
  for (const giro of [1, 2]) {
    await runSqlFile(w.db, 'migrations/2026-11-30-neon.sql');
    const a = await read(uno);
    assert.deepEqual(JSON.parse(a.plate), { style: 'neon' }, `giro ${giro}`);
    assert.deepEqual(JSON.parse(a.avatar_ring), { color: '#FF8800', style: 'neon', decoration: 'orbit' }, `giro ${giro}`);
    assert.deepEqual(await read(due), { plate: '{"style":"gold"}', avatar_ring: '{"color":"#123456","style":"solid"}' }, `giro ${giro}`);
    assert.deepEqual(await read(tre), { plate: null, avatar_ring: 'non è json' }, `giro ${giro}`);
  }
  const rimasti = await w.db.prepare(`SELECT count(*) AS n FROM users WHERE plate LIKE '%dither%' OR avatar_ring LIKE '%dither%'`).first();
  assert.equal(rimasti.n, 0);
  // la riga col testo che non è JSON non resta per le prove dopo
  await set(tre, null, null);
});

// ---------- Il peso dei due colori ----------

test('theme.mix: da 0 a 100, facoltativo e non scritto se manca; fuori intervallo 400; bianco, nero e grigi valgono', async () => {
  const anna = await w.account('mescola');
  const bruno = await w.account('mescola.guarda');
  for (const mix of [0, 50, 73, 100]) {
    const res = await patch(anna, { theme: { colors: ['#ff0066', '#3300ff'], angle: 90, mix } });
    assert.equal(res.status, 200, res.text);
    assert.deepEqual(res.body.user.theme, { colors: ['#FF0066', '#3300FF'], angle: 90, mix });
  }
  assert.deepEqual((await seenBy(bruno, anna)).theme, { colors: ['#FF0066', '#3300FF'], angle: 90, mix: 100 });
  // Senza mix (o con null) non si scrive: i client contano 50.
  assert.deepEqual((await patch(anna, { theme: { colors: ['#ff0066', '#3300ff'] } })).body.user.theme, { colors: ['#FF0066', '#3300FF'], angle: 135 });
  assert.deepEqual((await patch(anna, { theme: { colors: ['#ff0066'], mix: null } })).body.user.theme, { colors: ['#FF0066'], angle: 135 });
  // Con il carattere del nome.
  assert.deepEqual(
    (await patch(anna, { theme: { colors: ['#ff0066', '#3300ff'], font: 'wide', mix: 30 } })).body.user.theme,
    { colors: ['#FF0066', '#3300FF'], angle: 135, font: 'wide', mix: 30 },
  );

  for (const mix of [-1, 101, 50.5, '50', true, [50], {}]) {
    const refused = await patch(anna, { theme: { colors: ['#000000', '#ffffff'], mix } });
    assert.equal(refused.status, 400, JSON.stringify(mix));
    assert.equal(refused.body.error, 'invalid_theme');
  }
  assert.equal((await me(anna)).user.theme.mix, 30, 'un rifiuto non cambia niente');

  // Nessun limite sui colori: bianco, nero e grigi, anche scritti in minuscolo. E non serve essere membri.
  for (const colors of [['#FFFFFF', '#000000'], ['#ffffff'], ['#000000'], ['#808080', '#c0c0c0', '#1a1a1a']]) {
    const res = await patch(anna, { theme: { colors, mix: 60 } });
    assert.equal(res.status, 200, JSON.stringify(colors));
    assert.deepEqual(res.body.user.theme.colors, colors.map((color) => color.toUpperCase()));
  }
  assert.deepEqual((await seenBy(bruno, anna)).theme, { colors: ['#808080', '#C0C0C0', '#1A1A1A'], angle: 135, mix: 60 });
  for (const field of ['accent', 'banner_color']) {
    assert.equal((await patch(anna, { [field]: '#ffffff' })).body.user[field], '#FFFFFF');
    assert.equal((await patch(anna, { [field]: '#000000' })).body.user[field], '#000000');
  }
});

// ---------- L'immagine dietro la scheda ----------

test('background: caricarla è dei membri (403 senza, niente salvato); senza diritto background e card non escono, ma restano', async () => {
  const anna = await w.account('sfondo.no');
  const bruno = await w.account('sfondo.guarda');
  const objects = async () => (await w.bucket.list()).objects.length;
  const before = await objects();
  const refused = await put('/v1/me/background', anna.token, png());
  assert.equal(refused.status, 403);
  assert.equal((await refused.json()).error, 'members_only');
  assert.equal(await objects(), before, 'niente in R2');
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM media WHERE user_id = ?1').bind(anna.id).first()).n, 0);
  // card si salva (non è riservato) ma senza diritto non esce.
  assert.equal((await patch(anna, { card: { opacity: 0.5, blur: 10 } })).body.user.card, null);
  const supporter = await w.account('sfondo.supporter');
  await giveBadge(w, supporter, 'supporter');
  assert.equal((await put('/v1/me/background', supporter.token, png())).status, 403, 'supporter');
  const goat = await w.account('sfondo.founder.friend');
  await giveBadge(w, goat, 'founder_friend');
  assert.equal((await put('/v1/me/background', goat.token, png())).status, 200, 'founder_friend sì');

  // Col badge member: si carica e si vede, col suo card.
  await giveBadge(w, anna, 'member', { tier: 2 });
  const ok = await put('/v1/me/background', anna.token, png());
  assert.equal(ok.status, 200);
  const { background } = await ok.json();
  assert.deepEqual((await me(anna)).user.background, background);
  assert.deepEqual((await me(anna)).user.card, { opacity: 0.5, blur: 10 });
  const seen = await seenBy(bruno, anna);
  assert.deepEqual([seen.background, seen.card], [background, { opacity: 0.5, blur: 10 }]);

  // Il diritto finisce: non si vede più da nessuna parte, ma il database e R2 la tengono.
  await expireMember(w, anna);
  const mine = (await me(anna)).user;
  assert.deepEqual([mine.background, mine.card], [null, null]);
  const theirs = await seenBy(bruno, anna);
  assert.deepEqual([theirs.background, theirs.card], [null, null]);
  assert.ok((await w.db.prepare('SELECT background FROM users WHERE id = ?1').bind(anna.id).first()).background);
  assert.equal((await w.raw(background.url)).status, 200, 'l’immagine c’è ancora');
  assert.equal((await put('/v1/me/background', anna.token, png())).status, 403, 'e non se ne carica un’altra');
  // Torna col diritto.
  await renewMember(w, anna);
  assert.deepEqual((await seenBy(bruno, anna)).background, background);
  // Toglierla si può anche senza diritto: libera lo spazio.
  await expireMember(w, anna);
  assert.equal((await w.call('DELETE', '/v1/me/background', null, anna.token)).status, 204);
  assert.equal((await w.raw(background.url)).status, 404);
  await renewMember(w, anna);
  assert.equal((await me(anna)).user.background, null);

  const founder = await w.account('sfondo.fondatore');
  await giveBadge(w, founder, 'founder');
  assert.equal((await put('/v1/me/background', founder.token, png())).status, 200, 'founder sì');
});

// ---------- Stanze col titolo ----------

test('POST /v1/jams: titolo, descrizione e pubblica vengono con qualsiasi sostegno; vuoti o falsi passano a tutti; controlli', async () => {
  const anna = await w.account('stanza.no');
  refusedAsSupportersOnly(await w.call('POST', '/v1/jams', { title: 'Serata' }, anna.token), 'titolo');
  refusedAsSupportersOnly(await w.call('POST', '/v1/jams', { description: 'Solo vinili' }, anna.token), 'descrizione');
  refusedAsSupportersOnly(await w.call('POST', '/v1/jams', { public: true, title: 'Serata' }, anna.token), 'pubblica');
  refusedAsSupportersOnly(await w.call('POST', '/v1/jams', { public: true }, anna.token), 'pubblica senza titolo, senza diritto');
  // Un badge che non è un sostegno non basta.
  const early = await w.account('stanza.primi.cento');
  await giveBadge(w, early, 'early_supporter');
  refusedAsSupportersOnly(await w.call('POST', '/v1/jams', { title: 'Serata', public: true }, early.token), 'early_supporter');
  // founder_friend («GOAT») sì: ha tutto, come founder.
  const friend = await w.account('stanza.amico.fondatore');
  await giveBadge(w, friend, 'founder_friend');
  const goatRoom = await w.call('POST', '/v1/jams', { title: 'Serata', public: true }, friend.token);
  assert.equal(goatRoom.status, 201, goatRoom.text);
  assert.equal(goatRoom.body.public, true);
  assert.equal(await w.db.prepare('SELECT 1 AS x FROM jams WHERE host_id = ?1').bind(anna.id).first(), null, 'nessuna stanza aperta');
  const plain = await w.call('POST', '/v1/jams', { title: '  ', description: '', public: false }, anna.token);
  assert.equal(plain.status, 201, plain.text);
  assert.deepEqual([plain.body.title, plain.body.description, plain.body.public], [null, '', false]);
  // Una descrizione di soli spazi è vuota: passa anche senza diritto, e si salva vuota.
  const spaces = await w.account('stanza.spazi');
  const blank = await w.call('POST', '/v1/jams', { description: '    ', title: '\t ' }, spaces.token);
  assert.equal(blank.status, 201, blank.text);
  assert.deepEqual([blank.body.title, blank.body.description, blank.body.public], [null, '', false]);
  assert.equal((await w.db.prepare('SELECT description FROM jams WHERE code = ?1').bind(blank.body.code).first()).description, '');

  const bruno = await w.account('stanza.si');
  await giveBadge(w, bruno, 'member', { tier: 1 });
  const bad = [
    [{ title: 'x'.repeat(41) }, 'invalid_title'], [{ title: 7 }, 'invalid_title'], [{ title: 'a\nb' }, 'invalid_title'],
    [{ description: 'x'.repeat(81) }, 'invalid_description'], [{ description: ['no'] }, 'invalid_description'],
    [{ public: 'yes' }, 'invalid_public'], [{ public: 1 }, 'invalid_public'],
  ];
  for (const [body, error] of bad) {
    const refused = await w.call('POST', '/v1/jams', body, bruno.token);
    assert.equal(refused.status, 400, JSON.stringify(body));
    assert.equal(refused.body.error, error, JSON.stringify(body));
  }
  const res = await w.call('POST', '/v1/jams', { title: ' Notte lunga ', description: 'x'.repeat(80), public: true, guests_can_add: false }, bruno.token);
  assert.equal(res.status, 201, res.text);
  assert.deepEqual([res.body.title, res.body.description, res.body.public], ['Notte lunga', 'x'.repeat(80), true]);
  assert.deepEqual(res.body.settings, { guests_can_add: false, guests_can_control: false, only_friends_add: false });
  const seen = await w.call('GET', `/v1/jams/${res.body.code}`, null, anna.token);
  assert.equal(seen.status, 200);
  assert.deepEqual([seen.body.title, seen.body.description, seen.body.public], ['Notte lunga', 'x'.repeat(80), true]);

  const founder = await w.account('stanza.fondatore');
  await giveBadge(w, founder, 'founder');
  const titled = await w.call('POST', '/v1/jams', { title: 'Del fondatore', public: true }, founder.token);
  assert.equal(titled.status, 201, titled.text);
  assert.equal(titled.body.title, 'Del fondatore');

  // Chi ha donato una volta (supporter) o ha il badge contributor apre una stanza pubblica, senza essere membro.
  for (const id of ['supporter', 'contributor']) {
    const donor = await w.account(`stanza.${id}`);
    await giveBadge(w, donor, id);
    const room = await w.call('POST', '/v1/jams', { title: `Di un ${id}`, description: 'Per tutti', public: true }, donor.token);
    assert.equal(room.status, 201, `${id}: ${room.text}`);
    assert.deepEqual([room.body.title, room.body.description, room.body.public], [`Di un ${id}`, 'Per tutti', true]);
    // la personalizzazione del profilo invece resta dei membri
    refusedAsMembersOnly(await patch(donor, { plate: { style: 'gold' } }), `${id}: il bordo no`);
  }

  // Pubblica senza titolo: si apre (nei consigliati entrerà solo col titolo).
  const untitled = await w.account('stanza.senza.titolo');
  await giveBadge(w, untitled, 'member');
  const open = await w.call('POST', '/v1/jams', { public: true, title: '' }, untitled.token);
  assert.equal(open.status, 201, open.text);
  assert.deepEqual([open.body.title, open.body.description, open.body.public], [null, '', true]);
});

test('PATCH /v1/jams/:code: solo l’ospite; stesse regole; togliere si può anche senza diritto', async () => {
  const host = await w.account('patch.ospite');
  const other = await w.account('patch.altro');
  await giveBadge(w, host, 'member', { tier: 1 });
  await giveBadge(w, other, 'member', { tier: 3 });
  const { code } = (await w.call('POST', '/v1/jams', {}, host.token)).body;

  const notHost = await w.call('PATCH', `/v1/jams/${code}`, { title: 'Mia' }, other.token);
  assert.equal(notHost.status, 403);
  assert.equal(notHost.body.error, 'not_host');
  assert.equal((await w.call('PATCH', '/v1/jams/ZZZZZZ', { title: 'Mia' }, host.token)).status, 404);
  assert.equal((await w.call('PATCH', `/v1/jams/${code}`, { title: 'Mia' }, null)).status, 401);

  const set = await w.call('PATCH', `/v1/jams/${code}`, { title: 'Domenica', description: 'Lenta', public: true }, host.token);
  assert.equal(set.status, 200, set.text);
  assert.deepEqual(
    [set.body.code, set.body.title, set.body.description, set.body.public, set.body.host.id, set.body.people],
    [code, 'Domenica', 'Lenta', true, host.id, []],
    'risponde come GET',
  );
  // Solo quello che arriva cambia; il titolo si può togliere anche a una pubblica, e rimettere.
  assert.equal((await w.call('PATCH', `/v1/jams/${code}`, { description: 'Lentissima' }, host.token)).body.title, 'Domenica');
  const untitled = await w.call('PATCH', `/v1/jams/${code}`, { title: null }, host.token);
  assert.equal(untitled.status, 200, untitled.text);
  assert.deepEqual([untitled.body.title, untitled.body.description, untitled.body.public], [null, 'Lentissima', true]);
  assert.equal((await w.call('PATCH', `/v1/jams/${code}`, { title: 'Domenica' }, host.token)).body.title, 'Domenica');
  assert.equal((await w.call('PATCH', `/v1/jams/${code}`, { title: 'x'.repeat(41) }, host.token)).body.error, 'invalid_title');
  assert.equal((await w.call('PATCH', `/v1/jams/${code}`, { public: 'no' }, host.token)).body.error, 'invalid_public');
  assert.equal((await w.call('GET', `/v1/jams/${code}`, null, other.token)).body.description, 'Lentissima', 'un rifiuto non cambia niente');

  // Il diritto finisce (la membership scade e non c'è supporter): niente di nuovo, ma togliere sì (e tutto insieme).
  await expireMember(w, host);
  refusedAsSupportersOnly(await w.call('PATCH', `/v1/jams/${code}`, { title: 'Lunedì' }, host.token), 'titolo nuovo');
  refusedAsSupportersOnly(await w.call('PATCH', `/v1/jams/${code}`, { public: true }, host.token), 'pubblica di nuovo');
  // Togliere solo i consigliati, tenendo titolo e riga: si può anche senza diritto (nessun campo dei membri arriva).
  const unlisted = await w.call('PATCH', `/v1/jams/${code}`, { public: false }, host.token);
  assert.equal(unlisted.status, 200, unlisted.text);
  assert.deepEqual([unlisted.body.title, unlisted.body.description, unlisted.body.public], ['Domenica', 'Lentissima', false]);
  // Una riga di soli spazi la svuota, come null.
  const spaces = await w.call('PATCH', `/v1/jams/${code}`, { description: '   ' }, host.token);
  assert.equal(spaces.status, 200, spaces.text);
  assert.equal(spaces.body.description, '');
  const cleared = await w.call('PATCH', `/v1/jams/${code}`, { public: false, title: null, description: null }, host.token);
  assert.equal(cleared.status, 200, cleared.text);
  assert.deepEqual([cleared.body.title, cleared.body.description, cleared.body.public], [null, '', false]);
  assert.equal((await w.call('PATCH', `/v1/jams/${code}`, {}, host.token)).status, 200, 'un PATCH vuoto non cambia niente');
});

test('persone di una stanza: avatar_ring come sul profilo; tema e decorazione solo col diritto, riletti entrando', async () => {
  const anna = await w.account('anello.stanza');
  const bruno = await w.account('anello.semplice');
  await giveBadge(w, anna, 'member', { tier: 2 });
  assert.equal((await patch(anna, { avatar_ring: { color: '#f71735', style: 'gold', decoration: 'orbit' } })).status, 200);
  assert.equal((await patch(bruno, { avatar_ring: { color: '#6E7FD8', style: 'double', decoration: 'stitch' } })).status, 200);
  const { code } = (await w.call('POST', '/v1/jams', {}, anna.token)).body;

  const a = await w.socket(code, anna.token);
  const b = await w.socket(code, bruno.token);
  const both = await a.state((s) => s.people.length === 2);
  assert.deepEqual(both.people.map((p) => p.avatar_ring), [
    { color: '#F71735', style: 'gold', decoration: 'orbit' },
    { color: '#6E7FD8', style: 'double', decoration: 'stitch' },
  ]);
  // Da fuori (GET /v1/jams/:code) lo stesso.
  const seen = (await w.call('GET', `/v1/jams/${code}`, null, bruno.token)).body;
  assert.deepEqual(seen.people[0].avatar_ring, { color: '#F71735', style: 'gold', decoration: 'orbit' });

  // La membership finisce: rientrando, il tema torna solid col suo colore e orbit (member dal livello 2) non c'è più.
  await expireMember(w, anna);
  a.close();
  await b.state((s) => s.people.length === 1);
  const again = await w.socket(code, anna.token);
  const after = await b.state((s) => s.people.length === 2);
  assert.deepEqual(after.people.find((p) => p.user_id === anna.id).avatar_ring, { color: '#F71735', style: 'solid' });
  again.close();
  b.close();
});

// ---------- I consigliati ----------

// Il registro delle stanze si azzera a ogni prova dell'elenco: le stanze delle prove prima non contano.
const listOf = async (viewer) => {
  const res = await wl.call('GET', '/v1/jams', null, viewer.token);
  assert.equal(res.status, 200, res.text);
  return res.body.rooms;
};
const member = async (handle, badge = 'member') => {
  const who = await wl.account(handle, { display_name: handle });
  await giveBadge(wl, who, badge);
  return who;
};
// Ogni stanza aperta qui ha un created_at suo, un secondo dopo la precedente: l'ordine per età non dipende da
// due stanze aperte nello stesso millisecondo.
let stamp = Date.now();
const openRoom = async (host, body) => {
  const res = await wl.call('POST', '/v1/jams', body, host.token);
  assert.equal(res.status, 201, res.text);
  stamp += 1000;
  await wl.db.prepare('UPDATE jams SET created_at = ?2 WHERE code = ?1').bind(res.body.code, stamp).run();
  return res.body.code;
};

test('GET /v1/jams: le pubbliche degli altri, non le private, non la propria, non quelle dei blocchi; per persone, poi le più nuove', async () => {
  await wl.db.prepare('DELETE FROM jams').run();
  const viewer = await member('guarda.lista');
  const anna = await member('lista.anna');
  const bruno = await member('lista.bruno', 'founder');
  const carla = await member('lista.carla');
  const dario = await member('lista.dario');
  const elena = await member('lista.elena');
  const fede = await member('lista.fede');

  assert.deepEqual(await listOf(viewer), [], 'nessuna stanza: elenco vuoto');
  const brunoRoom = await openRoom(bruno, { title: 'Di Bruno', description: 'Jazz', public: true });
  const annaRoom = await openRoom(anna, { title: 'Di Anna', public: true });
  await openRoom(carla, { title: 'Privata di Carla', public: false });
  await openRoom(dario, { title: 'Di Dario', public: true });
  await openRoom(elena, { title: 'Di Elena', public: true });
  await openRoom(viewer, { title: 'La mia', public: true });
  const fedeRoom = await openRoom(fede, { title: 'Di Fede', public: true });
  // Chi guarda blocca Dario; Elena blocca chi guarda.
  assert.equal((await wl.call('POST', '/v1/blocks', { user_id: dario.id }, viewer.token)).status, 204);
  assert.equal((await wl.call('POST', '/v1/blocks', { user_id: viewer.id }, elena.token)).status, 204);

  // Senza nessuno dentro: tutte a 0, dalla più nuova.
  let rooms = await listOf(viewer);
  assert.deepEqual(rooms.map((r) => r.code), [fedeRoom, annaRoom, brunoRoom]);
  assert.deepEqual(Object.keys(rooms[2]).sort(), ['code', 'created_at', 'description', 'host', 'listeners', 'music', 'now_playing', 'title']);
  assert.deepEqual(rooms[2].host, { id: bruno.id, handle: 'lista.bruno', display_name: 'lista.bruno', avatar: null, accent: null });
  assert.deepEqual([rooms[2].title, rooms[2].description, rooms[2].listeners, rooms[2].now_playing], ['Di Bruno', 'Jazz', 0, null]);
  assert.deepEqual(rooms[2].music, { artists: [], album_ids: [] }, 'coda vuota: niente artisti');
  assert.equal(rooms[1].description, '', 'senza descrizione: testo vuoto');
  assert.ok(rooms[0].created_at > rooms[1].created_at && rooms[1].created_at > rooms[2].created_at);
  // Dall'altra parte del blocco, lo stesso: Dario ed Elena non vedono la stanza di chi guarda.
  assert.ok(!(await listOf(dario)).map((r) => r.title).includes('La mia'));
  assert.ok(!(await listOf(elena)).map((r) => r.title).includes('La mia'));

  // Persone e brano: Anna con due persone e un brano con la copertina, Fede con una e un brano senza.
  const a1 = await wl.socket(annaRoom, anna.token);
  const a2 = await wl.socket(annaRoom, carla.token);
  await a1.state((s) => s.people.length === 2);
  a1.send({ t: 'queue.add', tracks: [track(1, { title: 'Blue', artists: [{ name: 'Joni' }, { name: 'Altri' }], artwork: 'https://img.example/blue.jpg' })] });
  await a1.state((s) => s.queue.length === 1);
  a1.send({ t: 'play' });
  await a1.state((s) => s.current?.playing);
  const f1 = await wl.socket(fedeRoom, fede.token);
  f1.send({ t: 'queue.add', tracks: [track(2, { title: 'Senza copertina' })] });
  await f1.state((s) => s.queue.length === 1);
  f1.send({ t: 'play' });
  await f1.state((s) => s.current?.playing);

  rooms = await listOf(viewer);
  assert.deepEqual(rooms.map((r) => [r.code, r.listeners]), [[annaRoom, 2], [fedeRoom, 1], [brunoRoom, 0]]);
  assert.deepEqual(rooms[0].now_playing, { title: 'Blue', artist: 'Joni', artwork: 'https://img.example/blue.jpg' });
  assert.deepEqual(rooms[1].now_playing, { title: 'Senza copertina', artist: 'Artista di prova' }, 'senza artwork la chiave non c’è');
  assert.deepEqual(rooms[0].music, { artists: [{ name: 'Joni', tracks: 1 }], album_ids: [] }, 'il primo artista, contato');

  // Una stanza che diventa privata esce; una chiusa sparisce dal registro e dall'elenco.
  assert.equal((await wl.call('PATCH', `/v1/jams/${fedeRoom}`, { public: false }, fede.token)).status, 200);
  assert.deepEqual((await listOf(viewer)).map((r) => r.code), [annaRoom, brunoRoom]);
  a1.send({ t: 'end' });
  await a2.next((m) => m.t === 'ended');
  assert.deepEqual((await listOf(viewer)).map((r) => r.code), [brunoRoom]);
  // Una riga rimasta nel registro senza stanza viva (il Durable Object non la conosce): non risponde, si salta.
  await wl.db.prepare(`INSERT INTO jams (code, host_id, created_at, title, description, public) VALUES ('QQQQQQ', ?1, 1, 'Fantasma', '', 1)`).bind(anna.id).run();
  assert.deepEqual((await listOf(viewer)).map((r) => r.code), [brunoRoom]);
  // Pubblica senza titolo: non entra; entra quando il titolo arriva, ed esce se lo perde.
  const gino = await member('lista.gino');
  const ginoRoom = await openRoom(gino, { public: true });
  assert.deepEqual((await listOf(viewer)).map((r) => r.code), [brunoRoom]);
  assert.equal((await wl.call('PATCH', `/v1/jams/${ginoRoom}`, { title: 'Arrivata' }, gino.token)).status, 200);
  rooms = await listOf(viewer);
  assert.deepEqual(rooms.map((r) => [r.code, r.title]), [[ginoRoom, 'Arrivata'], [brunoRoom, 'Di Bruno']]);
  assert.equal((await wl.call('PATCH', `/v1/jams/${ginoRoom}`, { title: '' }, gino.token)).status, 200);
  assert.deepEqual((await listOf(viewer)).map((r) => r.code), [brunoRoom]);
  f1.close();
  assert.equal((await wl.call('GET', '/v1/jams', null, null)).status, 401, 'serve una sessione');
});

test('GET /v1/jams: al massimo 20 stanze; fra tante, prima quelle con gente dentro', async () => {
  await wl.db.prepare('DELETE FROM jams').run();
  const viewer = await wl.account('guarda.tante');
  const hosts = [];
  for (let i = 0; i < 22; i++) hosts.push(await member(`tante.${i}`));
  const codes = [];
  for (const host of hosts) codes.push(await openRoom(host, { title: `Stanza ${hosts.indexOf(host)}`, public: true }));
  // La prima aperta, la più vecchia, ha una persona dentro: deve entrare fra le 20 (e stare in cima).
  const inside = await wl.socket(codes[0], hosts[0].token);
  await inside.state((s) => s.people.length === 1);
  await wl.until(async () => (await wl.db.prepare('SELECT 1 AS x FROM jam_members WHERE code = ?1').bind(codes[0]).first()) !== null);

  const rooms = await listOf(viewer);
  assert.equal(rooms.length, 20);
  assert.equal(rooms[0].code, codes[0]);
  assert.equal(rooms[0].listeners, 1);
  assert.deepEqual(rooms.slice(1).map((r) => r.code), codes.slice(3).reverse(), 'le altre dalla più nuova; le due più vecchie restano fuori');
  inside.close();
});

test('GET /v1/jams: senza più il diritto la stanza pubblica dell’ospite esce dall’elenco, e torna col diritto', async () => {
  await wl.db.prepare('DELETE FROM jams').run();
  const viewer = await wl.account('guarda.diritto');
  const anna = await member('diritto.anna');
  const bruno = await member('diritto.bruno', 'founder');
  const annaRoom = await openRoom(anna, { title: 'Di Anna', public: true });
  const brunoRoom = await openRoom(bruno, { title: 'Di Bruno', public: true });
  assert.deepEqual((await listOf(viewer)).map((r) => r.code), [brunoRoom, annaRoom]);

  // La membership di Anna finisce (e non ha supporter): la stanza resta aperta (e pubblica nel registro), ma non è
  // più fra i consigliati.
  await expireMember(wl, anna);
  assert.deepEqual((await listOf(viewer)).map((r) => r.code), [brunoRoom]);
  assert.equal((await wl.db.prepare('SELECT public FROM jams WHERE code = ?1').bind(annaRoom).first()).public, 1);
  assert.equal((await wl.call('GET', `/v1/jams/${annaRoom}`, null, viewer.token)).status, 200, 'col codice si entra ancora');
  await renewMember(wl, anna);
  assert.deepEqual((await listOf(viewer)).map((r) => r.code), [brunoRoom, annaRoom]);

  // Chi ha donato una volta (supporter), ha il badge contributor o founder_friend sta fra le pubbliche; early_supporter no.
  const listed = [];
  for (const id of ['supporter', 'contributor', 'founder_friend', 'early_supporter']) {
    const other = await wl.account(`diritto.${id.replace('_', '.')}`);
    await giveBadge(wl, other, id);
    const res = await wl.call('POST', '/v1/jams', {}, other.token);
    stamp += 1000;
    await wl.db.prepare(`UPDATE jams SET title = 'Di un sostegno', public = 1, created_at = ?2 WHERE code = ?1`).bind(res.body.code, stamp).run();
    if (id !== 'early_supporter') listed.unshift(res.body.code);
  }
  assert.deepEqual((await listOf(viewer)).map((r) => r.code), [...listed, brunoRoom, annaRoom]);
});

test('GET /v1/jams: music porta il primo artista del brano in corso e di quelli dopo, contati, e gli album', async () => {
  await wl.db.prepare('DELETE FROM jams').run();
  const viewer = await wl.account('guarda.musica');
  const host = await member('musica.ospite', 'supporter');
  const code = await openRoom(host, { title: 'Sintetizzatori', public: true });
  const s = await wl.socket(code, host.token);
  await s.state((st) => st.people.length === 1);
  const by = (n, name, album) => track(n, { artists: [{ name }, { name: 'Ospite' }], album: album ? { title: 'Disco', id: album } : { title: 'Senza id' } });
  // Due brani già passati (prima di quello in corso) non contano; poi Moderat tre volte (scritto anche «MODERAT»),
  // Air due, Bonobo uno; un brano senza artisti si salta.
  s.send({ t: 'queue.add', tracks: [by(1, 'Vecchio', 'a0'), by(2, 'Vecchio', 'a0'), by(3, 'Moderat', 'a1'), by(4, 'Air', 'a2'),
    by(5, 'MODERAT', 'a1'), by(6, 'Bonobo', null), by(7, 'Air', 'a3'), by(8, ' Moderat ', 'a4'), track(9, { artists: [] })] });
  const queued = await s.state((st) => st.queue.length === 9);
  s.send({ t: 'skip', to: queued.queue[2].id });
  await s.state((st) => st.current?.item_id === queued.queue[2].id);

  const [room] = await listOf(viewer);
  assert.equal(room.code, code);
  assert.deepEqual(room.music, {
    artists: [{ name: 'Moderat', tracks: 3 }, { name: 'Air', tracks: 2 }, { name: 'Bonobo', tracks: 1 }],
    album_ids: ['a1', 'a2', 'a3', 'a4'],
  });
  assert.equal(room.now_playing.artist, 'Moderat');
  s.close();
});

test('GET /v1/jams: la lista uguale per tutti sta in cache; propria stanza e blocchi si tolgono lo stesso; scade da sola', async () => {
  const cached = await startWorker({ bindings: { JAMS_CACHE_SECONDS: '3' } });
  try {
    const host = async (handle) => {
      const who = await cached.account(handle);
      await giveBadge(cached, who, 'member');
      return who;
    };
    const anna = await host('cache.anna');
    const bruno = await host('cache.bruno');
    const viewer = await cached.account('cache.guarda');
    const other = await cached.account('cache.altro');
    const list = async (who) => {
      const res = await cached.call('GET', '/v1/jams', null, who.token);
      assert.equal(res.status, 200, res.text);
      return res.body.rooms;
    };
    const annaRoom = (await cached.call('POST', '/v1/jams', { title: 'Di Anna', public: true }, anna.token)).body.code;
    const brunoRoom = (await cached.call('POST', '/v1/jams', { title: 'Di Bruno', public: true }, bruno.token)).body.code;
    await cached.db.prepare('UPDATE jams SET created_at = 1 WHERE code = ?1').bind(annaRoom).run();
    await cached.db.prepare('UPDATE jams SET created_at = 2 WHERE code = ?1').bind(brunoRoom).run();

    const first = await list(viewer);
    assert.deepEqual(first.map((r) => [r.code, r.title]), [[brunoRoom, 'Di Bruno'], [annaRoom, 'Di Anna']]);
    // Il titolo cambia nel registro: chi rilegge subito vede ancora la lista di prima, presa dalla cache.
    await cached.db.prepare(`UPDATE jams SET title = 'Nuovo titolo' WHERE code = ?1`).bind(annaRoom).run();
    assert.equal((await list(other)).find((r) => r.code === annaRoom).title, 'Di Anna', 'dalla cache');

    // Dalla stessa lista ognuno vede la sua parte: Anna non vede la sua stanza, chi blocca Bruno non vede quella di
    // Bruno, e chi è bloccato da Anna non vede quella di Anna.
    assert.deepEqual((await list(anna)).map((r) => r.code), [brunoRoom]);
    assert.equal((await cached.call('POST', '/v1/blocks', { user_id: bruno.id }, viewer.token)).status, 204);
    assert.deepEqual((await list(viewer)).map((r) => r.code), [annaRoom]);
    assert.equal((await cached.call('POST', '/v1/blocks', { user_id: other.id }, anna.token)).status, 204);
    assert.deepEqual((await list(other)).map((r) => r.code), [brunoRoom]);

    // Passati i secondi della cache la lista si rifà dal registro.
    await sleep(3200);
    assert.equal((await list(bruno)).find((r) => r.code === annaRoom).title, 'Nuovo titolo', 'cache scaduta');
  } finally {
    await cached.dispose();
  }
});

test('peek: la richiesta alla stanza parte col segnale che la annulla dopo il tempo dato; senza risposta, null', async () => {
  let signal = null;
  const env = {
    JAM: {
      idFromName: (code) => code,
      get: () => ({
        // una stanza che non risponde mai: la richiesta finisce solo se il segnale la annulla
        fetch: (_url, init) => {
          signal = init?.signal ?? null;
          return new Promise((_resolve, reject) => signal?.addEventListener('abort', () => reject(signal.reason)));
        },
      }),
    },
  };
  const started = Date.now();
  assert.equal(await peek(env, 'ABCDEF', 50), null);
  assert.ok(signal, 'il segnale arriva alla richiesta');
  assert.equal(signal.aborted, true, 'e la richiesta è annullata');
  assert.ok(Date.now() - started < 1000, 'dopo il tempo dato, non dopo');
  // una stanza che non risponde e non guarda nemmeno il segnale: null lo stesso, dopo il tempo dato
  const sorda = { JAM: { idFromName: (code) => code, get: () => ({ fetch: () => new Promise(() => {}) }) } };
  const prima = Date.now();
  assert.equal(await peek(sorda, 'ABCDEF', 50), null);
  assert.ok(Date.now() - prima < 1000, 'non resta appesa');
  // una stanza che risponde: le sue informazioni
  const ok = { JAM: { idFromName: (code) => code, get: () => ({ fetch: async () => new Response(JSON.stringify({ people: [] })) }) } };
  assert.deepEqual(await peek(ok, 'ABCDEF', 50), { people: [] });
  // i secondi della cache: di base 30, 0 la spegne, un valore strano vale 30
  assert.equal(listCacheSeconds({}), 30);
  assert.equal(listCacheSeconds({ JAMS_CACHE_SECONDS: '0' }), 0);
  assert.equal(listCacheSeconds({ JAMS_CACHE_SECONDS: '12' }), 12);
  assert.equal(listCacheSeconds({ JAMS_CACHE_SECONDS: 'molti' }), 30);
});

test('GET /v1/jams: una stanza pubblica vuota si chiude da sola ed esce dall’elenco; la lista ha il tetto delle ricerche', async () => {
  const quick = await startWorker({ bindings: { JAM_EMPTY_MS: '600' }, ratelimits: { RL_SEARCH: { limit: 2 } } });
  try {
    const host = await quick.account('chiude.presto');
    await giveBadge(quick, host, 'member');
    const viewer = await quick.account('guarda.chiude');
    const created = await quick.call('POST', '/v1/jams', { title: 'Breve', public: true }, host.token);
    assert.equal(created.status, 201, created.text);
    const first = await quick.call('GET', '/v1/jams', null, viewer.token);
    assert.deepEqual(first.body.rooms.map((r) => r.code), [created.body.code]);
    // Nessuno entra: la sveglia del Durable Object la chiude e cancella la riga del registro.
    await quick.until(async () => (await quick.db.prepare('SELECT 1 AS x FROM jams WHERE code = ?1').bind(created.body.code).first()) === null);
    const after = await quick.call('GET', '/v1/jams', null, viewer.token);
    assert.equal(after.status, 200);
    assert.deepEqual(after.body.rooms, []);

    // Il tetto è quello delle ricerche (RL_SEARCH), per account: qui 2 al minuto, già usate tutte e due.
    const limited = await quick.call('GET', '/v1/jams', null, viewer.token);
    assert.equal(limited.status, 429);
    assert.equal(limited.body.error, 'rate_limited');
    assert.equal((await quick.call('GET', '/v1/jams', null, host.token)).status, 200, 'un altro account ha il suo conto');
    // Le altre rotte delle stanze non lo usano.
    const own = await quick.call('POST', '/v1/jams', {}, viewer.token);
    for (let i = 0; i < 4; i++) assert.equal((await quick.call('GET', `/v1/jams/${own.body.code}`, null, viewer.token)).status, 200);
  } finally {
    await quick.dispose();
  }
});
