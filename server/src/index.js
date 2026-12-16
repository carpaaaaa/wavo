// Il server del player: account, profili, amicizie, ascolti degli amici, libreria, playlist e le stanze dove si
// ascolta insieme. Non tocca mai l'audio. Contratto in ../../docs/API.md.
// Cloudflare Worker con D1 (dati), R2 (immagini) e un Durable Object (stanze); nessuna dipendenza a runtime.

import { clientIp } from './limits.js';
import { HttpError, fail, json, notFound, methodNotAllowed, only, rateLimit } from './http.js';
import { requestNow } from './clock.js';
import { maintain } from './maintenance.js';
import { handleProblem, handleTaken, normalizeHandle } from './handles.js';
import * as accounts from './accounts.js';
import * as profile from './profile.js';
import * as media from './media.js';
import * as friends from './friends.js';
import * as presence from './presence.js';
import * as library from './library.js';
import * as playlists from './playlists.js';
import * as discover from './discover.js';
import * as jams from './jams.js';
import * as notifications from './notifications.js';
import * as stats from './stats.js';
import * as seasons from './seasons.js';
import * as admin from './admin.js';
import * as featured from './featured.js';
import * as discord from './discord.js';
import * as google from './google.js';
import * as pages from './pages.js';
import { useMediaBase } from './users.js';
import * as support from './support.js';
import * as taste from './taste.js';
import * as links from './links.js';
import * as follows from './follows.js';
import * as reactions from './reactions.js';
import * as playlistActivity from './playlist-activity.js';
import * as recaps from './recaps.js';
import * as session from './session.js';

export { JamRoom } from './room.js';

// Ogni client (anche un sito o un'app su un'altra origine) può chiamare l'API: l'accesso è solo col token
// nell'intestazione Authorization, mai con un cookie, quindi aprire le origini non apre gli account.
const CORS = {
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'GET, POST, PUT, PATCH, DELETE, OPTIONS',
  'access-control-allow-headers': 'Authorization, Content-Type',
  'access-control-max-age': '86400',
};

function withCors(response) {
  // Un WebSocket appena aperto si restituisce com'è: le sue intestazioni non si toccano.
  if (response.status === 101) return response;
  for (const [k, v] of Object.entries(CORS)) response.headers.set(k, v);
  return response;
}

export default {
  async fetch(request, env, ctx) {
    if (request.method === 'OPTIONS') return withCors(new Response(null, { status: 204 }));
    let response;
    try {
      response = await route(request, env, ctx);
    } catch (err) {
      if (err instanceof HttpError) {
        const headers = err.retryAfter ? { 'retry-after': String(err.retryAfter) } : {};
        response = json({ error: err.code, message: err.message, ...(err.extra ?? {}) }, err.status, headers);
      } else {
        console.error('errore non gestito', err?.stack || String(err));
        response = json({ error: 'server_error', message: 'Internal server error: try again later.' }, 500);
      }
    }
    return withCors(response);
  },
};

async function route(request, env, execCtx) {
  const url = new URL(request.url);
  const parts = url.pathname.split('/').filter(Boolean).map(decodeSegment);
  const method = request.method;
  // now: l'istante della richiesta (src/clock.js), da cui si calcolano giorni, stagioni e tempo di ascolto.
  useMediaBase(env.MEDIA_PUBLIC_URL);
  const c = { db: env.DB, env, url, request, waitUntil: (p) => execCtx.waitUntil(p), me: null, now: requestNow(request, env) };
  // Le pagine pubbliche (src/pages.js): la presentazione, la privacy e i termini, chieste da Google per l'accesso.
  if (parts[0] !== 'v1') {
    const pagina = method === 'GET' ? pages.page(url.pathname, env) : null;
    if (pagina) return pagina;
    notFound();
  }
  const [, a, b, x] = parts;
  const n = parts.length;

  // Rotte pubbliche
  if (a === 'health' && n === 2) return only(method, 'GET', () => json({ ok: true }));
  // Limitatore dei Worker (wrangler.jsonc): per rete su tutto, più stretto sulle rotte di accesso, per account
  // dopo l'autenticazione. Le soglie stanno molto sopra l'uso vero di un client.
  const ip = clientIp(request);
  await rateLimit(env.RL_IP, ip);
  // Le immagini: pubbliche, in cache per un anno.
  if (a === 'media' && n === 3) return only(method, 'GET', () => media.getMedia(c, b));
  // I brani in evidenza caricati su Wavo (src/featured.js): la lista e il loro audio, senza accesso.
  if (a === 'featured' && n === 2) return only(method, 'GET', () => featured.listFeatured(c));
  if (a === 'tracks' && n === 4 && x === 'audio') return featured.getAudio(c, b);
  // La pagina pubblica di un «Year in music» aperto a tutti (src/recaps.js): senza accesso, solo il limite per rete.
  if (a === 'recap' && n === 3) return only(method, 'GET', () => recaps.publicRecapPage(c, b));

  if (a === 'auth') {
    const authed = n === 3 ? b === 'logout' || b === 'sessions' : n === 4 && b === 'sessions';
    if (!authed) {
      await rateLimit(env.RL_AUTH, ip);
      if (n === 3 && b === 'signup') return only(method, 'POST', () => accounts.signup(c));
      if (n === 3 && b === 'verify') return only(method, 'POST', () => accounts.verify(c));
      if (n === 3 && b === 'resend') return only(method, 'POST', () => accounts.resend(c));
      if (n === 3 && b === 'login') return only(method, 'POST', () => accounts.login(c));
      if (n === 4 && b === 'password' && x === 'forgot') return only(method, 'POST', () => accounts.forgotPassword(c));
      if (n === 4 && b === 'password' && x === 'reset') return only(method, 'POST', () => accounts.resetPassword(c));
      // Accesso con Discord: partenza e ritorno dal browser, poi lo scambio del biglietto con una sessione.
      if (n === 4 && b === 'discord' && x === 'start') return only(method, 'GET', () => discord.start(c));
      if (n === 4 && b === 'discord' && x === 'callback') return only(method, 'GET', () => discord.callback(c));
      if (n === 4 && b === 'google' && x === 'start') return only(method, 'GET', () => google.start(c));
      if (n === 4 && b === 'google' && x === 'callback') return only(method, 'GET', () => google.callback(c));
      if (n === 3 && b === 'exchange') return only(method, 'POST', () => discord.exchange(c));
      notFound();
    }
  }
  // Serve prima di avere un account (il modulo di registrazione): per rete, come le rotte di accesso.
  if (a === 'handles' && b === 'check' && n === 3) {
    await rateLimit(env.RL_AUTH, ip);
    return only(method, 'GET', () => checkHandleAvailable(c));
  }
  // Il webhook dei pagamenti: senza token, con la firma del servizio (src/support.js).
  if (a === 'hooks' && b === 'bmc' && n === 3) return only(method, 'POST', () => support.bmcWebhook(c));
  // Il WebSocket di una stanza si apre col biglietto monouso, non col token.
  if (a === 'jams' && n === 4 && x === 'ws') {
    await rateLimit(env.RL_AUTH, ip);
    return only(method, 'GET', () => jams.openSocket(c, b));
  }

  c.me = await accounts.authenticate(c);
  await rateLimit(env.RL_USER, c.me.id);
  return routeAuthed(c, parts, method);
}

// Le rotte con token di sessione.
async function routeAuthed(c, parts, method) {
  const [, a, b, x, y] = parts;
  const n = parts.length;
  const by = (handlers) => (handlers[method] ?? methodNotAllowed)();

  // Niente cron: le stagioni finite si chiudono, e le pulizie di ogni ora partono, alla prima richiesta che tocca
  // profilo, ascolto, statistiche, classifica o stagioni (src/maintenance.js).
  if (a === 'me' || a === 'users' || a === 'leaderboard' || a === 'seasons') await maintain(c);

  if (a === 'auth') {
    if (n === 3 && b === 'logout') return only(method, 'POST', () => accounts.logout(c));
    if (n === 3 && b === 'sessions') return only(method, 'GET', () => accounts.listSessions(c));
    if (n === 4 && b === 'sessions') return only(method, 'DELETE', () => accounts.revokeSession(c, x));
    notFound();
  }

  if (a === 'me') {
    if (n === 2) return by({ GET: () => profile.getMe(c), PATCH: () => profile.patchMe(c), DELETE: () => accounts.deleteMe(c) });
    if (n === 3 && b === 'avatar') return by({ PUT: () => profile.putAvatar(c), DELETE: () => profile.deleteAvatar(c) });
    if (n === 3 && b === 'banner') return by({ PUT: () => profile.putBanner(c), DELETE: () => profile.deleteBanner(c) });
    if (n === 3 && b === 'background') return by({ PUT: () => profile.putBackground(c), DELETE: () => profile.deleteBackground(c) });
    if (n === 3 && b === 'discord') return only(method, 'DELETE', () => discord.unlink(c));
    if (n === 5 && b === 'discord' && x === 'link' && y === 'start') return only(method, 'POST', () => discord.linkStart(c));
    if (n === 5 && b === 'discord' && x === 'link' && y === 'finish') return only(method, 'POST', () => discord.linkFinish(c));
    if (n === 3 && b === 'google') return only(method, 'DELETE', () => google.unlink(c));
    if (n === 5 && b === 'google' && x === 'link' && y === 'start') return only(method, 'POST', () => google.linkStart(c));
    if (n === 5 && b === 'google' && x === 'link' && y === 'finish') return only(method, 'POST', () => google.linkFinish(c));
    if (n === 3 && b === 'presence') return by({ PUT: () => presence.putPresence(c), DELETE: () => presence.deletePresence(c) });
    if (n === 3 && b === 'pulse') return only(method, 'GET', () => presence.pulse(c));
    // Chi sta seguendo la mia sessione (src/session.js).
    if (n === 3 && b === 'listeners') return only(method, 'GET', () => session.listListeners(c));
    if (n === 3 && b === 'stats') return only(method, 'GET', () => stats.getMyStats(c));
    // «Year in music» condiviso sul profilo (src/recaps.js) e l'immagine per l'anteprima del link pubblico.
    if (n === 3 && b === 'recap') return by({ GET: () => recaps.getMyRecap(c), PUT: () => recaps.putMyRecap(c), DELETE: () => recaps.deleteMyRecap(c) });
    if (n === 4 && b === 'recap' && x === 'image') return only(method, 'PUT', () => recaps.putMyRecapImage(c));
    // Toglie uno dai miei follower (src/follows.js).
    if (n === 4 && b === 'followers') return only(method, 'DELETE', () => follows.removeFollower(c, x));
    notFound();
  }

  if (a === 'users') {
    // "search" è una parola riservata: nessuno può averla come handle.
    if (n === 3 && b === 'search') {
      // Le ricerche leggono molte righe: un tetto per account, molto sopra chi scrive a mano (RL_SEARCH).
      await rateLimit(c.env.RL_SEARCH, c.me.id);
      return only(method, 'GET', () => profile.searchUsers(c));
    }
    if (n === 3) return only(method, 'GET', () => profile.getUser(c, b));
    if (n === 4 && x === 'playlists') return only(method, 'GET', () => profile.getUserPlaylists(c, b));
    if (n === 4 && x === 'stats') return only(method, 'GET', async () => stats.getUserStats(c, await profile.visibleUser(c, b)));
    if (n === 4 && x === 'recap') return only(method, 'GET', () => recaps.getUserRecap(c, b));
    // L'anteprima ricca di un link del profilo (src/links.js): un tetto per account, come le ricerche.
    if (n === 4 && x === 'link-preview') {
      await rateLimit(c.env.RL_SEARCH, c.me.id);
      return only(method, 'GET', async () => links.getLinkPreview(c, await profile.visibleUser(c, b)));
    }
    // Seguire, chi segue e chi è seguito (src/follows.js); le reazioni al brano che ascolta (src/reactions.js).
    if (n === 4 && x === 'follow') return by({ PUT: () => follows.follow(c, b), DELETE: () => follows.unfollow(c, b) });
    if (n === 4 && x === 'followers') return only(method, 'GET', () => follows.listFollowers(c, b));
    if (n === 4 && x === 'following') return only(method, 'GET', () => follows.listFollowing(c, b));
    // Seguire la sessione di qualcuno, senza stanza e senza aggiungere brani (src/session.js).
    if (n === 4 && x === 'session') return by({ GET: () => session.getSession(c, b), DELETE: () => session.leaveSession(c, b) });
    if (n === 5 && x === 'reactions') return by({ PUT: () => reactions.putReaction(c, b, y), DELETE: () => reactions.deleteReaction(c, b, y) });
    notFound();
  }

  if (a === 'friends') {
    if (n === 2) return only(method, 'GET', () => friends.listFriends(c));
    if (n === 3 && b === 'activity') return only(method, 'GET', () => presence.friendsActivity(c));
    if (n === 3 && b === 'taste') return only(method, 'GET', () => taste.friendsTaste(c));
    if (n === 3 && b === 'requests') return only(method, 'POST', () => friends.requestFriend(c));
    if (n === 4 && b === 'requests') return only(method, 'DELETE', () => friends.withdrawRequest(c, x));
    if (n === 5 && b === 'requests' && y === 'accept') return only(method, 'POST', () => friends.acceptRequest(c, x));
    if (n === 5 && b === 'requests' && y === 'decline') return only(method, 'POST', () => friends.declineRequest(c, x));
    if (n === 3) return only(method, 'DELETE', () => friends.removeFriend(c, b));
    notFound();
  }

  if (a === 'blocks') {
    if (n === 2) return by({ GET: () => friends.listBlocks(c), POST: () => friends.addBlock(c) });
    if (n === 3) return only(method, 'DELETE', () => friends.removeBlock(c, b));
    notFound();
  }

  if (a === 'library') {
    if (n === 2) return only(method, 'GET', () => library.listLibrary(c));
    if (n === 3 && b === 'import') return only(method, 'POST', () => library.importLibrary(c));
    if (n === 4) return by({ PUT: () => library.putLibrary(c, b, x), DELETE: () => library.deleteLibrary(c, b, x) });
    notFound();
  }

  if (a === 'playlists') {
    if (n === 2) return by({ GET: () => playlists.listPlaylists(c), POST: () => playlists.createPlaylist(c) });
    // "search" e "popular" non sono id (gli id sono UUID): si guardano prima della playlist sola.
    if (n === 3 && b === 'search') {
      await rateLimit(c.env.RL_SEARCH, c.me.id);
      return only(method, 'GET', () => discover.searchPlaylists(c));
    }
    if (n === 3 && b === 'popular') return only(method, 'GET', () => discover.popularPlaylists(c));
    if (n === 3) {
      return by({
        GET: () => playlists.getPlaylist(c, b),
        PATCH: () => playlists.patchPlaylist(c, b),
        DELETE: () => playlists.deletePlaylist(c, b),
      });
    }
    if (n === 4 && x === 'cover') return by({ PUT: () => playlists.putCover(c, b), DELETE: () => playlists.deleteCover(c, b) });
    if (n === 4 && x === 'items') return by({ POST: () => playlists.addItems(c, b), DELETE: () => playlists.removeItems(c, b) });
    if (n === 5 && x === 'items' && y === 'move') return only(method, 'POST', () => playlists.moveItem(c, b));
    if (n === 5 && x === 'collaborators') {
      return by({ PUT: () => playlists.putCollaborator(c, b, y), DELETE: () => playlists.deleteCollaborator(c, b, y) });
    }
    if (n === 4 && x === 'follow') return by({ PUT: () => playlists.followPlaylist(c, b), DELETE: () => playlists.unfollowPlaylist(c, b) });
    if (n === 4 && x === 'copy') return only(method, 'POST', () => playlists.copyPlaylist(c, b));
    if (n === 4 && x === 'activity') return only(method, 'GET', () => playlistActivity.listActivity(c, b));
    notFound();
  }

  if (a === 'jams') {
    if (n === 2) {
      return by({
        // I consigliati leggono molte righe e chiedono a fino a 20 stanze chi c'è: lo stesso tetto delle ricerche.
        GET: async () => {
          await rateLimit(c.env.RL_SEARCH, c.me.id);
          return jams.listJams(c);
        },
        POST: () => jams.createJam(c),
      });
    }
    if (n === 3) return by({ GET: () => jams.getJam(c, b), PATCH: () => jams.patchJam(c, b) });
    if (n === 4 && x === 'invite') return only(method, 'POST', () => jams.inviteToJam(c, b));
    if (n === 4 && x === 'ticket') return only(method, 'POST', () => jams.createTicket(c, b));
    notFound();
  }

  if (a === 'leaderboard' && n === 2) return only(method, 'GET', () => seasons.getLeaderboard(c));
  if (a === 'seasons' && n === 2) return only(method, 'GET', () => seasons.listSeasons(c));

  // Badge dati a mano: solo gli account in ADMIN_ACCOUNTS.
  if (a === 'admin' && b === 'badges' && n === 3) return by({ POST: () => admin.grantBadge(c), DELETE: () => admin.revokeBadge(c) });

  if (a === 'notifications') {
    if (n === 2) return only(method, 'GET', () => notifications.listNotifications(c));
    if (n === 3 && b === 'read') return only(method, 'POST', () => notifications.readNotifications(c));
    notFound();
  }

  notFound();
}

function decodeSegment(s) {
  try {
    return decodeURIComponent(s);
  } catch {
    return s;
  }
}

// GET /v1/handles/check?handle=: { available, reason? } con reason invalid, reserved o taken.
async function checkHandleAvailable(c) {
  const handle = normalizeHandle(c.url.searchParams.get('handle'));
  if (handle == null) fail(400, 'invalid_handle', 'The handle parameter is required.');
  const problem = handleProblem(c.env, handle);
  if (problem) return json({ available: false, reason: problem });
  if (await handleTaken(c.db, handle, null, Date.now())) return json({ available: false, reason: 'taken' });
  return json({ available: true });
}
