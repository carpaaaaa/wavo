// Chi sostiene il progetto: il webhook dei pagamenti (POST /v1/hooks/bmc) e i badge supporter e member.
// Le consegne qui sono costruite come le descrive la documentazione del servizio e firmate col segreto di prova.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { startWorker, from, freshIp, PASSWORD } from './worker.mjs';
import { tierOf } from '../src/support.js';

const SECRET = 'segreto-del-webhook-di-prova';
const TIERS = JSON.stringify({ Bronzo: 1, 'Argento ': 2, 9003: 3 });
const ADMIN = 'capo@example.com';
let w;
before(async () => { w = await startWorker({ bindings: { BMC_WEBHOOK_SECRET: SECRET, BMC_TIERS: TIERS, ADMIN_ACCOUNTS: ADMIN } }); });
after(async () => { await w?.dispose(); });

let events = 0;
// Una consegna come la manda il servizio: corpo JSON e firma HMAC-SHA256 esadecimale del corpo.
function deliver(type, data, { secret = SECRET, created = Math.floor(Date.now() / 1000), live = true, worker = w, signature = undefined, raw = undefined } = {}) {
  const body = raw ?? JSON.stringify({ event_id: ++events, type, live_mode: live, created, attempt: 1, data });
  const headers = { 'content-type': 'application/json', 'user-agent': 'BMC-HTTPS-ROBOT' };
  const sig = signature === undefined ? createHmac('sha256', secret).update(body).digest('hex') : signature;
  if (sig !== null) headers['x-signature-sha256'] = sig;
  return worker.raw('/v1/hooks/bmc', { method: 'POST', headers, body });
}
const donation = (email, extra = {}) => ({
  id: 98765, object: 'payment', status: 'succeeded', refunded: 'false', amount: 15, coffee_count: 3, coffee_price: 5, currency: 'USD',
  supporter_name: 'Nome Che Non Si Salva', supporter_id: 42, supporter_email: email, support_note: 'Un messaggio che non si salva', ...extra,
});
const membership = (email, extra = {}) => ({
  id: 555, object: 'membership', status: 'active', canceled: 'false', cancel_at_period_end: 'false', paused: 'false', amount: 9, currency: 'USD',
  supporter_name: 'Nome Che Non Si Salva', supporter_email: email, membership_level_id: 9001, membership_level_name: 'Bronzo',
  current_period_start: Math.floor(Date.now() / 1000) - 86_400, current_period_end: Math.floor(Date.now() / 1000) + 29 * 86_400, ...extra,
});
const badgesOf = async (who, worker = w) => (await worker.call('GET', '/v1/me', null, who.token)).body.user.badges;
const brief = (list) => list.map((b) => (b.id === 'member' ? `member:${b.tier}` : b.id));
const badgeNotes = async (who) => (await w.call('GET', '/v1/notifications', null, who.token)).body.items.filter((n) => n.kind === 'badge').map((n) => n.data);
let t = Math.floor(Date.now() / 1000) - 10_000;
const later = () => (t += 10);

test('firma: giusta entra, sbagliata, mancante o di un altro corpo no', async () => {
  const anna = await w.account('firma');
  const ok = await deliver('donation.created', donation(anna.email));
  assert.equal(ok.status, 200, await ok.clone().text());
  assert.deepEqual(await ok.json(), { ok: true });

  const bruno = await w.account('non.firmato');
  for (const options of [
    { secret: 'un-altro-segreto' },
    { signature: null },
    { signature: '' },
    { signature: 'non-esadecimale' },
    { signature: 'a'.repeat(64) },
    { signature: createHmac('sha256', SECRET).update('un altro corpo').digest('hex') },
    { signature: createHmac('sha1', SECRET).update('x').digest('hex') },
  ]) {
    const res = await deliver('donation.created', donation(bruno.email), options);
    assert.equal(res.status, 401, JSON.stringify(options));
    assert.equal((await res.json()).error, 'invalid_signature');
  }
  assert.deepEqual(await badgesOf(bruno), [], 'una consegna non firmata non dà niente');
  // La firma in maiuscolo vale lo stesso; un corpo firmato che non è un evento è un 400.
  const body = JSON.stringify({ event_id: 1, type: 'donation.created', live_mode: true, created: 1, attempt: 1, data: donation(bruno.email) });
  const upper = await deliver('', null, { raw: body, signature: createHmac('sha256', SECRET).update(body).digest('hex').toUpperCase() });
  assert.equal(upper.status, 200);
  assert.equal((await deliver('', null, { raw: 'non json' })).status, 400);
  assert.equal((await w.raw('/v1/hooks/bmc')).status, 405);
});

test('senza il segreto nella configurazione il webhook non esiste', async () => {
  const off = await startWorker();
  try {
    const anna = await off.account('senza.segreto');
    const res = await deliver('donation.created', donation(anna.email), { worker: off });
    assert.equal(res.status, 404);
    assert.equal((await res.json()).error, 'not_configured');
    // Nemmeno con una firma fatta con un segreto vuoto.
    const empty = await deliver('donation.created', donation(anna.email), { worker: off, secret: '' });
    assert.equal(empty.status, 404);
    assert.deepEqual(await badgesOf(anna, off), []);
  } finally {
    await off.dispose();
  }
});

test('una donazione: supporter, per sempre, una volta sola; l’email si cerca senza maiuscole', async () => {
  const anna = await w.account('generosa');
  const res = await deliver('donation.created', donation(`  ${anna.email.toUpperCase()} `));
  assert.equal(res.status, 200);
  const list = await badgesOf(anna);
  assert.deepEqual(brief(list), ['supporter']);
  assert.deepEqual(Object.keys(list[0]).sort(), ['awarded_at', 'id']);
  assert.deepEqual(await badgeNotes(anna), [{ badge_id: 'supporter' }]);

  // Una seconda donazione, o un rimborso, non cambiano niente.
  await deliver('donation.created', donation(anna.email, { id: 98766 }));
  await deliver('donation.refunded', donation(anna.email, { status: 'refunded', refunded: 'true' }));
  assert.deepEqual(brief(await badgesOf(anna)), ['supporter']);
  assert.equal((await badgeNotes(anna)).length, 1);
  // Anche una donazione ricorrente vale.
  const bruno = await w.account('ricorrente');
  await deliver('recurring_donation.started', { ...membership(bruno.email), object: 'recurring_donation' });
  assert.deepEqual(brief(await badgesOf(bruno)), ['supporter']);

  // Del pagamento non resta niente: né nome, né messaggio, né importo.
  const dump = JSON.stringify([
    (await w.db.prepare('SELECT * FROM user_badges WHERE user_id = ?1').bind(anna.id).all()).results,
    (await w.db.prepare('SELECT * FROM pending_supports').all()).results,
    (await w.db.prepare('SELECT * FROM support_events').all()).results,
    (await w.db.prepare("SELECT * FROM notifications WHERE kind = 'badge' AND user_id = ?1").bind(anna.id).all()).results,
  ]);
  assert.ok(!/Nome Che|messaggio|98765|coffee|USD/.test(dump), dump);
});

test('eventi di prova, senza email o di altro tipo: 200 e niente', async () => {
  const anna = await w.account('di.prova');
  const test1 = await deliver('donation.created', donation(anna.email), { live: false });
  assert.equal(test1.status, 200);
  assert.deepEqual(await test1.json(), { ok: true, ignored: 'test' });
  assert.deepEqual(await (await deliver('donation.created', donation(''))).json(), { ok: true, ignored: 'no_email' });
  assert.deepEqual(await (await deliver('donation.created', { id: 1 })).json(), { ok: true, ignored: 'no_email' });
  assert.deepEqual(await (await deliver('extra_purchase.created', donation(anna.email))).json(), { ok: true, ignored: 'event' });
  assert.deepEqual(await (await deliver('wishlist_payment.created', donation(anna.email))).json(), { ok: true, ignored: 'event' });
  assert.deepEqual(await (await deliver('donation.created', donation(anna.email, { status: 'refunded', refunded: 'true' }))).json(), { ok: true, ignored: 'refunded' });
  assert.deepEqual(await badgesOf(anna), []);
});

test('abbonamento: member col suo livello, cambio di livello, disdetta che toglie member e lascia supporter', async () => {
  const anna = await w.account('abbonata');
  await deliver('membership.started', membership(anna.email), { created: later() });
  let list = await badgesOf(anna);
  assert.deepEqual(brief(list), ['member:1', 'supporter']);
  assert.deepEqual(Object.keys(list[0]).sort(), ['awarded_at', 'id', 'tier']);
  assert.deepEqual(list[0].tier, 1);
  assert.deepEqual((await badgeNotes(anna)).sort((a, b) => a.badge_id.localeCompare(b.badge_id)), [{ badge_id: 'member', tier: 1 }, { badge_id: 'supporter' }]);

  // Cambio di livello: per nome (senza badare a spazi e maiuscole) e per id.
  await deliver('membership.updated', membership(anna.email, { membership_level_id: 9002, membership_level_name: 'ARGENTO' }), { created: later() });
  assert.deepEqual(brief(await badgesOf(anna)), ['member:2', 'supporter']);
  await deliver('membership.updated', membership(anna.email, { membership_level_id: 9003, membership_level_name: 'Oro' }), { created: later() });
  assert.deepEqual(brief(await badgesOf(anna)), ['member:3', 'supporter']);
  // Un livello che la configurazione non conosce vale 1.
  await deliver('membership.updated', membership(anna.email, { membership_level_id: 1, membership_level_name: 'Platino' }), { created: later() });
  assert.deepEqual(brief(await badgesOf(anna)), ['member:1', 'supporter']);
  assert.equal((await badgeNotes(anna)).length, 2, 'il cambio di livello non manda un’altra notifica');
  const seen = (await w.call('GET', '/v1/users/abbonata', null, (await w.account('curiosa')).token)).body.user.badges;
  assert.deepEqual(brief(seen), ['member:1', 'supporter'], 'si vede nel profilo pubblico');

  // Disdetta: member va via, supporter resta.
  await deliver('membership.cancelled', membership(anna.email, { status: 'canceled', canceled: 'true', canceled_at: later() }), { created: later() });
  assert.deepEqual(brief(await badgesOf(anna)), ['supporter']);
  // Riabbonata: torna.
  await deliver('membership.started', membership(anna.email, { membership_level_name: 'Argento' }), { created: later() });
  assert.deepEqual(brief(await badgesOf(anna)), ['member:2', 'supporter']);
  // In pausa: non è attivo.
  await deliver('membership.paused', membership(anna.email, { status: 'paused', paused: 'true' }), { created: later() });
  assert.deepEqual(brief(await badgesOf(anna)), ['supporter']);
  // Un aggiornamento che dice «canceled» vale come la disdetta, anche senza l'evento apposito.
  await deliver('membership.started', membership(anna.email), { created: later() });
  await deliver('membership.updated', membership(anna.email, { status: 'canceled', canceled: 'true' }), { created: later() });
  assert.deepEqual(brief(await badgesOf(anna)), ['supporter']);
});

test('disdetta a fine periodo: member resta fino alla fine del periodo pagato, poi va via da solo', async () => {
  const anna = await w.account('fino.a.fine.mese');
  await deliver('membership.started', membership(anna.email), { created: later() });
  const end = Math.floor(Date.now() / 1000) + 5 * 86_400;
  await deliver('membership.cancelled', membership(anna.email, { status: 'canceled', canceled: 'true', cancel_at_period_end: 'true', current_period_end: end }), { created: later() });
  assert.deepEqual(brief(await badgesOf(anna)), ['member:1', 'supporter'], 'ha pagato fino a lì');
  const row = await w.db.prepare("SELECT expires_at FROM user_badges WHERE user_id = ?1 AND badge_id = 'member'").bind(anna.id).first();
  assert.equal(row.expires_at, end * 1000);

  // Passata la fine del periodo non si mostra più, e le pulizie tolgono la riga.
  await w.db.prepare("UPDATE user_badges SET expires_at = ?2 WHERE user_id = ?1 AND badge_id = 'member'").bind(anna.id, Date.now() - 1000).run();
  assert.deepEqual(brief(await badgesOf(anna)), ['supporter']);
  await w.cleanup(anna.token);
  assert.equal(await w.db.prepare("SELECT 1 AS x FROM user_badges WHERE user_id = ?1 AND badge_id = 'member'").bind(anna.id).first(), null);

  // Disdetta a fine periodo ma col periodo già finito: via subito.
  const bruno = await w.account('gia.finito');
  await deliver('membership.started', membership(bruno.email), { created: later() });
  await deliver('membership.cancelled', membership(bruno.email, { status: 'canceled', cancel_at_period_end: 'true', current_period_end: Math.floor(Date.now() / 1000) - 60 }), { created: later() });
  assert.deepEqual(brief(await badgesOf(bruno)), ['supporter']);
});

test('consegne ripetute o in ritardo non riportano indietro lo stato', async () => {
  const anna = await w.account('ripetuta');
  const started = later();
  const cancelled = later();
  const first = await deliver('membership.started', membership(anna.email, { membership_level_name: 'Argento' }), { created: started });
  assert.deepEqual(await first.json(), { ok: true });
  // La stessa consegna, uguale, due volte: stesso stato, nessuna notifica in più.
  await deliver('membership.started', membership(anna.email, { membership_level_name: 'Argento' }), { created: started });
  assert.deepEqual(brief(await badgesOf(anna)), ['member:2', 'supporter']);
  assert.equal((await badgeNotes(anna)).length, 2);

  await deliver('membership.cancelled', membership(anna.email, { status: 'canceled', canceled: 'true' }), { created: cancelled });
  assert.deepEqual(brief(await badgesOf(anna)), ['supporter']);
  // Il servizio riprova la consegna di «started» (o qualcuno la rimanda): è più vecchia della disdetta, non conta.
  const replay = await deliver('membership.started', membership(anna.email, { membership_level_name: 'Argento' }), { created: started });
  assert.equal(replay.status, 200);
  assert.deepEqual(await replay.json(), { ok: true, ignored: 'stale' });
  assert.deepEqual(brief(await badgesOf(anna)), ['supporter'], 'member non torna');
  // Una donazione ripetuta dieci volte resta un badge e una notifica.
  const bruno = await w.account('dieci.volte');
  for (let i = 0; i < 10; i++) await deliver('donation.created', donation(bruno.email));
  assert.deepEqual(brief(await badgesOf(bruno)), ['supporter']);
  assert.equal((await badgeNotes(bruno)).length, 1);
});

test('un’email che non ha ancora un account: il sostegno aspetta, e arriva quando quell’email viene confermata', async () => {
  const email = 'arriva.dopo@example.com';
  await deliver('donation.created', donation(email));
  await deliver('membership.started', membership(email, { membership_level_name: 'Argento' }), { created: later() });
  const pending = (await w.db.prepare('SELECT * FROM pending_supports').all()).results.filter((r) => !JSON.stringify(r).includes('@'));
  assert.ok(pending.length >= 2);
  assert.ok(!JSON.stringify((await w.db.prepare('SELECT * FROM pending_supports').all()).results).includes('arriva.dopo'), 'dell’email resta solo l’hash');

  // Registrata ma non ancora confermata: ancora niente (chiunque può scrivere un'email non sua).
  await w.call('POST', '/v1/auth/signup', { email, password: PASSWORD, handle: 'arriva.dopo' }, null, from(freshIp()));
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM user_badges b JOIN users u ON u.id = b.user_id WHERE u.email = ?1').bind(email).first()).n, 0);
  // Una donazione che arriva mentre l'account è in attesa aspetta anche lei.
  await deliver('donation.created', donation(email));

  const verified = await w.call('POST', '/v1/auth/verify', { email, code: w.codeFor(email) }, null, from(freshIp()));
  assert.equal(verified.status, 200);
  assert.deepEqual(brief(verified.body.user.badges), ['member:2', 'supporter'], 'già nella risposta della verifica');
  const who = { token: verified.body.session_token };
  assert.deepEqual(brief(await badgesOf(who)), ['member:2', 'supporter']);
  assert.equal((await badgeNotes(who)).length, 2);
  assert.equal((await w.db.prepare('SELECT count(*) AS n FROM pending_supports').first()).n, pending.length - 2, 'applicati e tolti');

  // Abbonamento disdetto prima che l'account esistesse: resta solo supporter.
  const other = 'disdetta.prima@example.com';
  await deliver('membership.started', membership(other), { created: later() });
  await deliver('membership.cancelled', membership(other, { status: 'canceled', canceled: 'true' }), { created: later() });
  const late = await w.account('disdetta.prima', { email: other });
  assert.deepEqual(brief(await badgesOf(late)), ['supporter']);

  // Un'email confermata col recupero della password vale lo stesso.
  const third = 'recupero@example.com';
  await deliver('donation.created', donation(third));
  await w.call('POST', '/v1/auth/signup', { email: third, password: PASSWORD, handle: 'col.recupero' }, null, from(freshIp()));
  await w.call('POST', '/v1/auth/password/forgot', { email: third }, null, from(freshIp()));
  await w.call('POST', '/v1/auth/password/reset', { email: third, code: w.codeFor(third), password: 'password-nuova-di-zecca' }, null, from(freshIp()));
  const login = await w.call('POST', '/v1/auth/login', { login: third, password: 'password-nuova-di-zecca' }, null, from(freshIp()));
  assert.deepEqual(brief(login.body.user.badges), ['supporter']);
});

test('livelli: BMC_TIERS fa corrispondere nome o id del livello a 1, 2 o 3; il resto vale 1', () => {
  const env = { BMC_TIERS: JSON.stringify({ 'Gold supporter': 3, 12345: 2, Strano: 7, Zero: 0 }) };
  assert.equal(tierOf(env, { membership_level_name: 'Gold supporter' }), 3);
  assert.equal(tierOf(env, { membership_level_name: ' gold SUPPORTER ' }), 3);
  assert.equal(tierOf(env, { membership_level_id: 12345, membership_level_name: 'Altro' }), 2);
  assert.equal(tierOf(env, { membership_level_name: 'Sconosciuto' }), 1);
  assert.equal(tierOf(env, { membership_level_name: 'Strano' }), 1, 'un livello fuori da 1..3 vale 1');
  assert.equal(tierOf(env, { membership_level_name: 'Zero' }), 1);
  assert.equal(tierOf(env, {}), 1);
  assert.equal(tierOf({}, { membership_level_name: 'Gold supporter' }), 1, 'senza variabile tutti 1');
  assert.equal(tierOf({ BMC_TIERS: 'non json' }, { membership_level_name: 'Gold supporter' }), 1);
});

test('a mano: un amministratore dà e toglie supporter e member (col livello)', async () => {
  const boss = await w.account('capo', { email: ADMIN });
  const anna = await w.account('fuori.dal.webhook');
  const grant = (body) => w.call('POST', '/v1/admin/badges', { handle: 'fuori.dal.webhook', ...body }, boss.token);
  assert.equal((await grant({ badge: 'supporter' })).status, 201);
  for (const tier of [undefined, 0, 4, '2', 1.5]) assert.equal((await grant({ badge: 'member', tier })).body.error, 'invalid_tier');
  const given = await grant({ badge: 'member', tier: 2 });
  assert.equal(given.status, 200);
  assert.deepEqual(brief(given.body.badges), ['member:2', 'supporter']);
  assert.deepEqual(brief((await grant({ badge: 'member', tier: 3 })).body.badges), ['member:3', 'supporter'], 'ridarlo cambia il livello');
  assert.deepEqual(brief(await badgesOf(anna)), ['member:3', 'supporter']);

  // member in evidenza nel profilo.
  const featured = await w.call('PATCH', '/v1/me', { featured_badges: [{ id: 'member' }] }, anna.token);
  assert.deepEqual(featured.body.user.featured_badges, [{ id: 'member' }]);

  assert.equal((await w.call('DELETE', '/v1/admin/badges', { handle: 'fuori.dal.webhook', badge: 'member' }, boss.token)).status, 204);
  assert.deepEqual(brief(await badgesOf(anna)), ['supporter']);
  assert.deepEqual((await w.call('GET', '/v1/me', null, anna.token)).body.user.featured_badges, [], 'tolto il badge, esce da quelli in evidenza');
  assert.equal((await w.call('DELETE', '/v1/admin/badges', { handle: 'fuori.dal.webhook', badge: 'supporter' }, boss.token)).status, 204);
  assert.deepEqual(await badgesOf(anna), []);
  assert.equal((await w.call('POST', '/v1/admin/badges', { handle: 'fuori.dal.webhook', badge: 'member', tier: 1 }, anna.token)).status, 403);
});
