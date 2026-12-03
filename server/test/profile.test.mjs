// Profilo: campi e loro limiti, impostazioni di privacy, profilo visto dagli altri, ricerca.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const patch = (who, body) => w.call('PATCH', '/v1/me', body, who.token);

test('GET /v1/me: profilo intero, impostazioni e contatori', async () => {
  const anna = await w.account('anna', { display_name: 'Anna' });
  const me = await w.call('GET', '/v1/me', null, anna.token);
  assert.equal(me.status, 200);
  assert.deepEqual(me.body.user, {
    id: anna.id, handle: 'anna', display_name: 'Anna', bio: '', pronouns: '', location: '', accent: null, banner_color: null,
    avatar: null, banner: null, background: null, theme: null, card: null, plate: null, name_effect: 'none', avatar_ring: null,
    status: null, note: null, showcase: [], anthem: null, anthems: [], links: [], badges: [], featured_badges: [], created_at: me.body.user.created_at,
    views: 0, discord: null, email: anna.email, email_verified: true, has_password: true, google: false, taste: null, needs_handle_review: false, language: 'en',
    privacy: {
      share_listening: 'friends', private_until: null, friend_requests: 'everyone', discoverable: true, show_playlists: true,
      leaderboard: true, show_views: true, show_discord: false, share_taste: true,
      follow_policy: 'everyone', show_follow_counts: true, song_reactions: 'friends', listen_along: 'friends', taste_audience: 'friends',
    },
  });
  assert.deepEqual(me.body.counts, {
    friends: 0, friend_requests: 0, playlists: 0, unread_notifications: 0, media_bytes: 0, media_allowance_bytes: 64 * 1024 * 1024,
    views_today: 0,
    followers: 0, following: 0,
  });
  assert.equal(me.body.handle_changes_left, 2);
  assert.deepEqual(me.body.perks, { member: false, rooms: false });
});

test('tutti i campi del profilo si scrivono e si rileggono', async () => {
  const anna = await w.account('completa');
  const soon = Date.now() + 3_600_000;
  const res = await patch(anna, {
    display_name: '  Anna Rossi 🎧 ',
    bio: 'Ascolto di tutto.\nSoprattutto di notte.',
    pronouns: 'lei',
    accent: '#ff8800',
    banner_color: '#102030',
    language: 'it',
    status: { emoji: '🎧', text: 'in cuffia', expires_at: soon },
    showcase: [
      { kind: 'track', key: 'isrc:TEST00000001', title: 'Un brano' },
      { kind: 'album', key: 'h:album', title: 'Un album' },
      { kind: 'artist', key: 'h:artista', name: 'Un’artista' },
      { kind: 'playlist', id: 'una-playlist', name: 'Le mie' },
    ],
    links: [{ kind: 'website', label: 'Sito', url: 'https://example.com/anna' }],
  });
  assert.equal(res.status, 200, res.text);
  const u = res.body.user;
  assert.equal(u.display_name, 'Anna Rossi 🎧');
  assert.equal(u.bio, 'Ascolto di tutto.\nSoprattutto di notte.');
  assert.equal(u.pronouns, 'lei');
  assert.equal(u.accent, '#FF8800');
  assert.equal(u.banner_color, '#102030');
  assert.equal(u.language, 'it');
  assert.deepEqual(u.status, { emoji: '🎧', text: 'in cuffia', expires_at: soon });
  assert.equal(u.showcase.length, 4);
  assert.deepEqual(u.showcase[0], { kind: 'track', key: 'isrc:TEST00000001', title: 'Un brano' });
  assert.deepEqual(u.links, [{ kind: 'website', url: 'https://example.com/anna', label: 'Sito' }]);

  // Un campo solo non tocca gli altri; null toglie.
  const cleared = await patch(anna, { accent: null, status: null, bio: '' });
  assert.equal(cleared.body.user.accent, null);
  assert.equal(cleared.body.user.status, null);
  assert.equal(cleared.body.user.bio, '');
  assert.equal(cleared.body.user.pronouns, 'lei');
  assert.equal(cleared.body.user.links.length, 1);
});

test('limiti dei campi: ogni valore fuori misura è un 400 col suo codice', async () => {
  const anna = await w.account('limiti');
  const cases = [
    [{ display_name: '' }, 'invalid_display_name'],
    [{ display_name: 'x'.repeat(33) }, 'invalid_display_name'],
    [{ display_name: 'a\u0000b' }, 'invalid_display_name'],
    [{ display_name: 12 }, 'invalid_display_name'],
    [{ bio: 'x'.repeat(191) }, 'invalid_bio'],
    [{ pronouns: 'x'.repeat(41) }, 'invalid_pronouns'],
    [{ accent: 'rosso' }, 'invalid_accent'],
    [{ accent: '#12345' }, 'invalid_accent'],
    [{ banner_color: '#GGGGGG' }, 'invalid_banner_color'],
    [{ language: 'de' }, 'invalid_language'],
    [{ status: { text: 'x'.repeat(61) } }, 'invalid_status'],
    [{ status: 'occupata' }, 'invalid_status'],
    [{ status: { text: 'ok', expires_at: 'domani' } }, 'invalid_status'],
    [{ showcase: Array.from({ length: 7 }, () => ({ kind: 'track', key: 'k' })) }, 'invalid_showcase'],
    [{ showcase: [{ kind: 'video' }] }, 'invalid_showcase'],
    [{ showcase: [{ kind: 'track', title: 'x'.repeat(2100) }] }, 'invalid_showcase'],
    [{ showcase: 'niente' }, 'invalid_showcase'],
    [{ links: Array.from({ length: 7 }, () => ({ kind: 'website', url: 'https://example.com' })) }, 'invalid_links'],
    [{ links: [{ kind: 'website', url: 'javascript:alert(1)' }] }, 'invalid_links'],
    [{ links: [{ kind: 'website', url: 'http://example.com' }] }, 'invalid_links'],
    [{ links: [{ kind: 'website', url: 'non un indirizzo' }] }, 'invalid_links'],
    [{ links: [{ kind: 'myspace', url: 'https://example.com' }] }, 'invalid_links'],
    [{ links: [{ url: 'https://example.com' }] }, 'invalid_links'],
    [{ links: [{ kind: 'website', url: `https://example.com/${'x'.repeat(200)}` }] }, 'invalid_links'],
    [{ links: [{ kind: 'website', label: 'x'.repeat(41), url: 'https://example.com' }] }, 'invalid_links'],
    [{ privacy: { share_listening: 'everyone' } }, 'invalid_share_listening'],
    [{ privacy: { friend_requests: 'friends' } }, 'invalid_friend_requests'],
    [{ privacy: { discoverable: 'yes' } }, 'invalid_discoverable'],
    [{ privacy: { show_playlists: 1 } }, 'invalid_show_playlists'],
    [{ privacy: { private_until: 'sempre' } }, 'invalid_private_until'],
    [{ privacy: 'chiusa' }, 'invalid_privacy'],
  ];
  for (const [body, error] of cases) {
    const res = await patch(anna, body);
    assert.equal(res.status, 400, JSON.stringify(body).slice(0, 80));
    assert.equal(res.body.error, error, JSON.stringify(body).slice(0, 80));
  }
  // I limiti esatti passano: 32, 190, 40, 60 caratteri (anche se sono emoji), 6 cose, 3 link.
  const ok = await patch(anna, {
    display_name: '🎧'.repeat(32),
    bio: 'x'.repeat(190),
    pronouns: 'x'.repeat(40),
    status: { text: 'x'.repeat(60) },
    showcase: Array.from({ length: 6 }, (_, i) => ({ kind: 'track', key: `k${i}` })),
    links: ['website', 'instagram', 'tiktok', 'youtube', 'x', 'other'].map((kind, i) => ({ kind, url: `https://example.com/${i}` })),
  });
  assert.equal(ok.status, 200, ok.text);
  assert.deepEqual(ok.body.user.links[1], { kind: 'instagram', url: 'https://example.com/1' }, 'senza etichetta il campo non c’è');
  // Dopo un rifiuto non è cambiato niente: un PATCH si applica tutto o per niente.
  const mixed = await patch(anna, { pronouns: 'nuovi', accent: 'sbagliato' });
  assert.equal(mixed.status, 400);
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.user.pronouns, 'x'.repeat(40));
});

test('uno stato scaduto non si vede più', async () => {
  const anna = await w.account('stato');
  assert.equal((await patch(anna, { status: { text: 'già finito', expires_at: Date.now() - 1000 } })).body.user.status, null);
  await patch(anna, { status: { text: 'per poco', expires_at: Date.now() + 60_000 } });
  await w.db.prepare("UPDATE users SET status = json_set(status, '$.expires_at', ?2) WHERE id = ?1").bind(anna.id, Date.now() - 1).run();
  assert.equal((await w.call('GET', '/v1/me', null, anna.token)).body.user.status, null);
});

test('privacy: si scrive, si rilegge, e una sessione privata finita torna null', async () => {
  const anna = await w.account('riservata');
  const until = Date.now() + 3_600_000;
  const res = await patch(anna, { privacy: { share_listening: 'off', private_until: until, friend_requests: 'nobody', discoverable: false, show_playlists: false } });
  const rest = { leaderboard: true, show_views: true, show_discord: false, share_taste: true, follow_policy: 'everyone', show_follow_counts: true, song_reactions: 'friends', listen_along: 'friends', taste_audience: 'friends' };
  assert.deepEqual(res.body.user.privacy, { share_listening: 'off', private_until: until, friend_requests: 'nobody', discoverable: false, show_playlists: false, ...rest });
  // Un'impostazione sola non tocca le altre.
  const one = await patch(anna, { privacy: { discoverable: true } });
  assert.deepEqual(one.body.user.privacy, { share_listening: 'off', private_until: until, friend_requests: 'nobody', discoverable: true, show_playlists: false, ...rest });
  assert.equal((await patch(anna, { privacy: { private_until: Date.now() - 5 } })).body.user.privacy.private_until, null);
  assert.equal((await patch(anna, { privacy: { private_until: null } })).body.user.privacy.private_until, null);
});

test('il profilo visto da un altro: solo la parte pubblica, col rapporto fra i due', async () => {
  const anna = await w.account('pubblica', { display_name: 'Anna Pubblica' });
  const bruno = await w.account('visitatore');
  await patch(anna, { bio: 'Ciao', privacy: { friend_requests: 'nobody' } });

  const seen = await w.call('GET', '/v1/users/Pubblica', null, bruno.token);
  assert.equal(seen.status, 200);
  assert.deepEqual(Object.keys(seen.body.user).sort(), [
    'accent', 'anthem', 'anthems', 'avatar', 'avatar_ring', 'background', 'badges', 'banner', 'banner_color', 'bio', 'can_listen_along', 'card', 'created_at', 'discord',
    'display_name', 'featured_badges', 'handle', 'id', 'jam', 'links', 'location', 'name_effect', 'note', 'now_playing', 'plate', 'pronouns', 'relation', 'request_id', 'showcase',
    'status', 'taste', 'theme', 'views',
  ].concat(['follow', 'followers', 'following']).sort());
  assert.equal(seen.body.user.display_name, 'Anna Pubblica');
  assert.equal(seen.body.user.relation, 'none');
  assert.ok(!JSON.stringify(seen.body).includes('@example.com'), 'l’email non esce');
  assert.ok(!('privacy' in seen.body.user));

  assert.equal((await w.call('GET', '/v1/users/@pubblica', null, anna.token)).body.user.relation, 'self');
  assert.equal((await w.call('GET', '/v1/users/nessuno.qui', null, bruno.token)).status, 404);
  assert.equal((await w.call('GET', '/v1/users/pubblica', null, null)).status, 401, 'serve una sessione');
});

test('un account non ancora verificato non ha un profilo', async () => {
  const anna = await w.account('guarda');
  await w.call('POST', '/v1/auth/signup', { email: 'attesa@example.com', password: 'password-lunga', handle: 'in.sospeso' });
  assert.equal((await w.call('GET', '/v1/users/in.sospeso', null, anna.token)).status, 404);
  assert.deepEqual((await w.call('GET', '/v1/users/search?q=in.sosp', null, anna.token)).body.items, []);
});

test('ricerca: per inizio dell’handle o del nome, solo chi vuole farsi trovare', async () => {
  const me = await w.account('cercatrice');
  const marta = await w.account('marta.verdi', { display_name: 'Marta Verdi' });
  await w.account('marco88', { display_name: 'Zeta' });
  await w.account('zzz.nome', { display_name: 'Marzia Blu' });
  const hidden = await w.account('martina', { display_name: 'Martina Nascosta' });
  await patch(hidden, { privacy: { discoverable: false } });

  const search = async (q) => (await w.call('GET', `/v1/users/search?q=${encodeURIComponent(q)}`, null, me.token)).body.items;
  const handles = async (q) => (await search(q)).map((u) => u.handle).sort();

  assert.deepEqual(await handles('mar'), ['marco88', 'marta.verdi', 'zzz.nome'], 'handle o nome che cominciano così; «martina» non si fa trovare');
  assert.deepEqual(await handles('MARTA'), ['marta.verdi'], 'senza maiuscole');
  assert.deepEqual(await handles('@marco'), ['marco88']);
  assert.deepEqual(await handles('marzia b'), ['zzz.nome'], 'per nome');
  assert.deepEqual(await handles('cercat'), [], 'non trova se stessa');
  assert.ok((await handles('m')).includes('marta.verdi'), 'da un carattere: gli @nomi possono essere lunghi uno solo');
  assert.deepEqual(await handles(''), []);
  assert.deepEqual(await handles('martina'), [], 'nemmeno con l’handle esatto');
  assert.deepEqual(await handles('%%'), [], 'i caratteri jolly non lo sono');

  const [found] = await search('marta');
  assert.deepEqual(found, { id: marta.id, handle: 'marta.verdi', display_name: 'Marta Verdi', avatar: null, accent: null });

  // L'handle esatto viene per primo.
  await w.account('mar', { display_name: 'Esatto' });
  assert.equal((await search('mar'))[0].handle, 'mar');
});
