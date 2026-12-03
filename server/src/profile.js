// Profilo: quello che ognuno dice di sé e come vuole che si veda, le impostazioni di privacy, il profilo visto
// dagli altri (con le visite) e la ricerca.

import * as auth from './auth.js';
import { remaining, hit, waitFor } from './limits.js';
import {
  fail, json, noContent, notFound, readJson, invalid, checkText, checkBool, checkChoice, optColor, checkTime,
  charLength, byteLength, isUniqueError, decodeCursor, pageLimit, page, COLOR_RE, tooLarge,
} from './http.js';
import { checkHandle, handleTaken, handleTakenError, normalizeHandle, HANDLE_RE, HANDLE_HOLD_MS, HANDLE_CHANGES } from './handles.js';
import { checkDisplayName, checkLanguage } from './accounts.js';
import { privateUser, publicUser, compactUser, mediaKey, mediaJson, blockedSql, privateUntil } from './users.js';
import { storeImage, removeImage, MAX_AVATAR_BYTES, MAX_BANNER_BYTES, MAX_BACKGROUND_BYTES, MEDIA_ALLOWANCE_BYTES } from './media.js';
import { playlistJson, PLAYLIST_COLUMNS } from './playlists.js';
import { MAX_SNAPSHOT_BYTES, checkSnapshot } from './tracks.js';
import { loadBadges, checkFeatured, profileExtras } from './badges.js';
import { dayOf } from './clock.js';
import { applyTaste } from './taste.js';
import { checkDecorationId, requireUnlocked } from './decorations.js';
import { normalizeLink } from './links.js';
import { checkNote } from './note.js';
import { liveFields } from './live.js';
import { listenAlongFields } from './session.js';
import { followView, socialCounts, socialPrivacy } from './follows.js';
import { requirePerks, checkPlate, currentStyle, perksJson, MEMBER_STYLES } from './perks.js';

const MAX_SHOWCASE = 6;
const MAX_LINKS = 6;
const SHOWCASE_KINDS = ['track', 'album', 'artist', 'playlist'];
const LINK_KINDS = ['website', 'instagram', 'tiktok', 'youtube', 'x', 'twitch', 'discord', 'github', 'soundcloud', 'spotify', 'other'];
// «glow» resta accettato per i profili salvati prima; le app nuove non lo propongono più.
const NAME_EFFECTS = ['none', 'glow', 'gradient', 'shimmer', 'typewriter', 'tint', 'wave', 'offset'];
// «glow» resta accettato per i profili salvati prima; le app nuove usano «solid» e «double». Gli stili dei membri
// (gold, shadow, neon: src/perks.js) si accettano solo a chi ha i bonus; «dither», il nome di prima di neon, arriva
// ancora dai client installati prima e si salva come neon.
const RING_STYLES = ['none', 'solid', 'glow', 'double', ...MEMBER_STYLES];
// Il carattere del nome, facoltativo dentro theme.
const NAME_FONTS = ['jakarta', 'grotesk', 'serif', 'wide'];
const SEARCH_RESULTS = 20;
// Un'emoji vera (anche bandiere e tasti con la cornice), non lettere o cifre: nello stato scritto sta accanto al nome.
const EMOJI_RE = /\p{Extended_Pictographic}|\p{Regional_Indicator}|[0-9#*]️?⃣/u;

// ---------- Il mio profilo ----------

async function counts(c) {
  const id = c.me.id;
  const [friends, requests, playlists, unread, media, views] = await c.db.batch([
    c.db.prepare('SELECT count(*) AS n FROM friends WHERE user_id = ?1').bind(id),
    c.db.prepare('SELECT count(*) AS n FROM friend_requests WHERE to_id = ?1').bind(id),
    c.db.prepare('SELECT count(*) AS n FROM playlists WHERE owner_id = ?1').bind(id),
    c.db.prepare('SELECT count(*) AS n FROM notifications WHERE user_id = ?1 AND read_at IS NULL').bind(id),
    c.db.prepare('SELECT coalesce(sum(size), 0) AS n FROM media WHERE user_id = ?1').bind(id),
    c.db.prepare('SELECT count(*) AS n FROM profile_views WHERE user_id = ?1 AND day = ?2').bind(id, dayOf(c.now)),
  ]);
  const n = (result) => result.results[0]?.n ?? 0;
  return {
    friends: n(friends),
    friend_requests: n(requests),
    playlists: n(playlists),
    unread_notifications: n(unread),
    media_bytes: n(media),
    media_allowance_bytes: MEDIA_ALLOWANCE_BYTES,
    views_today: n(views),
    ...socialCounts(c.me),
  };
}

export async function getMe(c) {
  const now = c.now;
  const extras = await profileExtras(c.db, c.me, now);
  return json({
    user: privateUser(c.me, now, extras),
    counts: await counts(c),
    handle_changes_left: await remaining(c.db, `handle:${c.me.id}`, HANDLE_CHANGES, now),
    // I bonus (src/perks.js): l'app mostra le scelte riservate solo a chi li ha. member: la personalizzazione del
    // profilo; rooms: le stanze pubbliche, che vengono con qualsiasi sostegno.
    perks: perksJson(extras.badges),
  });
}

// Un oggetto con solo le chiavi ammesse: una chiave in più è un errore, così un client non crede di aver
// salvato qualcosa che il server ha buttato.
function checkShape(raw, field, keys, example) {
  if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) invalid(field, `${field} must be an object like ${example} or null.`);
  if (Object.keys(raw).some((key) => !keys.includes(key))) invalid(field, `${field} only has: ${keys.join(', ')}.`);
}

// { emoji?, text, expires_at? }, o null per toglierlo. Uno stato già scaduto vale come nessuno.
function checkStatus(raw, now) {
  if (raw == null) return null;
  if (typeof raw !== 'object' || Array.isArray(raw)) invalid('status', 'status must be an object like { "emoji": "🎧", "text": "..." } or null.');
  const text = raw.text == null ? '' : checkText(raw.text, 'status', 0, 60);
  let emoji = null;
  if (raw.emoji != null) {
    emoji = checkText(raw.emoji, 'status', 0, 16) || null;
    if (emoji && (/\s/.test(emoji) || !EMOJI_RE.test(emoji))) invalid('status', 'status.emoji must be a single emoji.');
  }
  const expiresAt = raw.expires_at == null ? null : checkTime(raw.expires_at, 'status');
  if (!text && !emoji) return null;
  if (expiresAt != null && expiresAt <= now) return null;
  return { emoji, text, expires_at: expiresAt };
}

// La sfumatura della scheda: da 1 a 3 colori e un angolo in gradi (di base 135); facoltativi il carattere del nome
// e mix, la parte della scheda (da 0 a 100) coperta dal primo colore: se manca non si scrive e i client contano 50.
// I colori sono #RRGGBB qualsiasi, bianco, nero e grigi compresi.
function checkTheme(raw) {
  if (raw == null) return null;
  checkShape(raw, 'theme', ['colors', 'angle', 'font', 'mix'], '{ "colors": ["#RRGGBB"], "angle": 135 }');
  if (!Array.isArray(raw.colors) || raw.colors.length < 1 || raw.colors.length > 3) invalid('theme', 'theme.colors must be a list of 1 to 3 colors.');
  if (raw.colors.some((color) => typeof color !== 'string' || !COLOR_RE.test(color))) invalid('theme', 'Every theme color must look like #RRGGBB.');
  const angle = raw.angle ?? 135;
  if (!Number.isInteger(angle) || angle < 0 || angle > 360) invalid('theme', 'theme.angle must be a whole number of degrees from 0 to 360.');
  if (raw.font != null && !NAME_FONTS.includes(raw.font)) invalid('theme', `theme.font must be one of: ${NAME_FONTS.join(', ')}.`);
  if (raw.mix != null && (!Number.isInteger(raw.mix) || raw.mix < 0 || raw.mix > 100)) invalid('theme', 'theme.mix must be a whole number from 0 to 100.');
  const theme = { colors: raw.colors.map((color) => color.toUpperCase()), angle };
  if (raw.font != null) theme.font = raw.font;
  if (raw.mix != null) theme.mix = raw.mix;
  return theme;
}

// Come la scheda del profilo sta sopra lo sfondo: quanto è opaca (da 0,2 a 1) e quanto sfoca quello che ha dietro
// (da 0 a 40). Quello che manca vale opaca del tutto e senza sfocatura.
function checkCard(raw) {
  if (raw == null) return null;
  checkShape(raw, 'card', ['opacity', 'blur'], '{ "opacity": 0.8, "blur": 12 }');
  const opacity = raw.opacity ?? 1;
  const blur = raw.blur ?? 0;
  if (typeof opacity !== 'number' || !(opacity >= 0.2 && opacity <= 1)) invalid('card', 'card.opacity must be a number from 0.2 to 1.');
  if (typeof blur !== 'number' || !(blur >= 0 && blur <= 40)) invalid('card', 'card.blur must be a number from 0 to 40.');
  return { opacity, blur };
}

// Fino a 3 canzoni del profilo, ognuna un'istantanea di brano; un elenco vuoto o null le toglie tutte.
const MAX_ANTHEMS = 3;
function checkAnthems(raw) {
  if (raw == null) return null;
  if (!Array.isArray(raw)) invalid('anthems', 'anthems must be a list of up to 3 track snapshots.');
  if (raw.length > MAX_ANTHEMS) invalid('anthems', `At most ${MAX_ANTHEMS} profile songs.`);
  if (raw.length === 0) return null;
  return `[${raw.map((song) => checkSnapshot(song, 'anthem')).join(',')}]`;
}

// L'anello attorno alla foto: un colore e uno stile, e facoltativa una decorazione (src/decorations.js).
function checkRing(raw) {
  if (raw == null) return null;
  checkShape(raw, 'avatar_ring', ['color', 'style', 'decoration'], '{ "color": "#RRGGBB", "style": "solid" }');
  if (typeof raw.color !== 'string' || !COLOR_RE.test(raw.color)) invalid('avatar_ring', 'avatar_ring.color must look like #RRGGBB.');
  // il nome di adesso prima dei controlli: un dither di chi non ha i bonus deve prendere 403 come un neon
  const style = currentStyle(raw.style);
  if (!RING_STYLES.includes(style)) invalid('avatar_ring', `avatar_ring.style must be one of: ${RING_STYLES.join(', ')}.`);
  const ring = { color: raw.color.toUpperCase(), style };
  if (raw.decoration != null) ring.decoration = checkDecorationId(raw.decoration);
  return ring;
}

// Fino a 6 cose in vetrina: ognuna è un'istantanea con il suo tipo, al massimo 2 kB.
function checkShowcase(raw) {
  if (!Array.isArray(raw) || raw.length > MAX_SHOWCASE) invalid('showcase', `showcase must be a list of at most ${MAX_SHOWCASE} things.`);
  return raw.map((thing) => {
    if (!thing || typeof thing !== 'object' || Array.isArray(thing) || !SHOWCASE_KINDS.includes(thing.kind)) {
      invalid('showcase', `Every showcase entry must be an object with a kind: ${SHOWCASE_KINDS.join(', ')}.`);
    }
    if (byteLength(JSON.stringify(thing)) > MAX_SNAPSHOT_BYTES) invalid('showcase', `A showcase entry is at most ${MAX_SNAPSHOT_BYTES} bytes of JSON.`);
    return thing;
  });
}

// Fino a 6 link { kind, url, label? }: il tipo da un elenco fisso (è un suggerimento: i client riconoscono la
// piattaforma dall'indirizzo, vedi src/links.js), solo https e solo indirizzi veri (niente nome e password, niente
// numeri IP, niente porte).
function checkLinks(raw) {
  if (!Array.isArray(raw) || raw.length > MAX_LINKS) invalid('links', `links must be a list of at most ${MAX_LINKS} links.`);
  return raw.map((link) => {
    if (!link || typeof link !== 'object' || Array.isArray(link)) invalid('links', 'Every link must be an object like { "kind": "website", "url": "https://..." }.');
    if (!LINK_KINDS.includes(link.kind)) invalid('links', `A link kind must be one of: ${LINK_KINDS.join(', ')}.`);
    const url = normalizeLink(link.url);
    if (!url) invalid('links', 'A link url must be a plain https address of at most 200 characters: no password, no IP number, no port.');
    const out = { kind: link.kind, url: url.href };
    if (link.label != null) {
      const label = checkText(link.label, 'links', 0, 40);
      if (label) out.label = label;
    }
    return out;
  });
}

function checkPrivacy(raw, now) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) invalid('privacy', 'privacy must be an object.');
  const out = {};
  if ('share_listening' in raw) out.share_listening = checkChoice(raw.share_listening, 'share_listening', ['friends', 'off']);
  if ('private_until' in raw) {
    const until = raw.private_until == null ? null : checkTime(raw.private_until, 'private_until');
    out.private_until = until != null && until > now ? until : null;
  }
  if ('friend_requests' in raw) out.friend_requests = checkChoice(raw.friend_requests, 'friend_requests', ['everyone', 'friends_of_friends', 'nobody']);
  // A chi si mostra la sintesi dei gusti (src/taste.js). Sta a parte da share_taste, che resta vero o falso: un client
  // che conosce solo share_taste e lo rimanda acceso non riporta «tutti» a «amici».
  if ('taste_audience' in raw) out.taste_audience = checkChoice(raw.taste_audience, 'taste_audience', ['friends', 'everyone']);
  for (const name of ['discoverable', 'show_playlists', 'leaderboard', 'show_views', 'show_discord', 'share_taste']) {
    if (name in raw) out[name] = checkBool(raw[name], name) ? 1 : 0;
  }
  // Chi può seguirmi, se i numeri si vedono, chi può reagire a quello che ascolto (src/follows.js).
  Object.assign(out, socialPrivacy(raw));
  return out;
}

export async function patchMe(c) {
  const body = await readJson(c.request);
  const now = c.now;
  const set = {};
  // I badge servono a più controlli (decorazioni, bonus dei membri, badge in evidenza): si leggono una volta sola.
  let owned = null;
  const badges = async () => (owned ??= await loadBadges(c.db, c.me.id, now));
  const clearable = (value, check) => (value == null ? null : check(value));
  if ('display_name' in body) {
    set.display_name = checkDisplayName(body.display_name);
    set.name_key = set.display_name.toLowerCase();
  }
  if ('bio' in body) set.bio = body.bio == null ? '' : checkText(body.bio, 'bio', 0, 190, { multiline: true });
  if ('pronouns' in body) set.pronouns = body.pronouns == null ? '' : checkText(body.pronouns, 'pronouns', 0, 40);
  if ('location' in body) set.location = body.location == null ? '' : checkText(body.location, 'location', 0, 40);
  if ('accent' in body) set.accent = optColor(body.accent, 'accent');
  if ('banner_color' in body) set.banner_color = optColor(body.banner_color, 'banner_color');
  if ('language' in body) set.language = checkLanguage(body.language);
  if ('status' in body) {
    const status = checkStatus(body.status, now);
    set.status = status ? JSON.stringify(status) : null;
  }
  // La nota veloce: 60 caratteri, dura 24 ore da adesso (src/note.js).
  if ('note' in body) set.note = checkNote(body.note, now);
  if ('showcase' in body) set.showcase = JSON.stringify(checkShowcase(body.showcase ?? []));
  if ('links' in body) set.links = JSON.stringify(checkLinks(body.links ?? []));
  if ('theme' in body) set.theme = clearable(body.theme, (v) => JSON.stringify(checkTheme(v)));
  if ('card' in body) set.card = clearable(body.card, (v) => JSON.stringify(checkCard(v)));
  if ('avatar_ring' in body) {
    const ring = body.avatar_ring == null ? null : checkRing(body.avatar_ring);
    // Una decorazione che non si è sbloccata non si salva: la regola sta qui, non solo nell'app.
    if (ring?.decoration) requireUnlocked(ring.decoration, await badges());
    // Gli stili dei membri, lo stesso.
    if (ring && MEMBER_STYLES.includes(ring.style)) requirePerks(await badges(), 'This ring style');
    set.avatar_ring = ring ? JSON.stringify(ring) : null;
  }
  // Il bordo della scheda: solo per i membri. Toglierlo (null) si può sempre.
  if ('plate' in body) {
    const plate = checkPlate(body.plate);
    if (plate) requirePerks(await badges(), 'The profile card border');
    set.plate = plate ? JSON.stringify(plate) : null;
  }
  if ('name_effect' in body) set.name_effect = clearable(body.name_effect, (v) => checkChoice(v, 'name_effect', NAME_EFFECTS));
  // La canzone del profilo: un'istantanea di brano, come tutte le altre. anthems ne porta fino a 3 e vince su anthem;
  // stanno nella stessa colonna, un elenco al posto del brano solo.
  if ('anthem' in body) set.anthem = clearable(body.anthem, (v) => checkSnapshot(v, 'anthem'));
  if ('anthems' in body) set.anthem = checkAnthems(body.anthems);
  if ('featured_badges' in body) {
    set.featured_badges = JSON.stringify(checkFeatured(body.featured_badges ?? [], await badges()));
  }
  if ('privacy' in body) Object.assign(set, checkPrivacy(body.privacy, now));
  // i gusti condivisi (src/taste.js): la sintesi, e la cancellazione quando la condivisione si spegne
  if ('taste' in body || set.share_taste === 0) applyTaste(body, set, c.me, now);

  const statements = [];
  if ('handle' in body) {
    const handle = checkHandle(c.env, body.handle);
    if (handle !== c.me.handle) {
      if (await handleTaken(c.db, handle, c.me.id, now)) handleTakenError();
      if (c.me.needs_handle_review) {
        // L'handle di adesso l'aveva scelto il server (account nato da Discord): la prima scelta della persona
        // non conta fra i cambi, e quello vecchio torna libero subito.
        statements.push(c.db.prepare('DELETE FROM handle_holds WHERE handle = ?1').bind(handle));
      } else {
        // Due cambi ogni 14 giorni: il conto parte dal primo cambio.
        const key = `handle:${c.me.id}`;
        if (!(await hit(c.db, key, HANDLE_CHANGES, HANDLE_HOLD_MS, now))) {
          const days = Math.max(1, Math.ceil((await waitFor(c.db, key, now)) / 86_400_000));
          fail(429, 'handle_change_limit', `A handle can be changed twice every 14 days: try again in ${days} ${days === 1 ? 'day' : 'days'}.`);
        }
        // Quello vecchio resta suo per 14 giorni; se torna a uno che aveva lasciato, quella riserva non serve più.
        statements.push(
          c.db
            .prepare('INSERT INTO handle_holds (handle, user_id, until) VALUES (?1, ?2, ?3) ON CONFLICT (handle) DO UPDATE SET user_id = ?2, until = ?3')
            .bind(c.me.handle, c.me.id, now + HANDLE_HOLD_MS),
          c.db.prepare('DELETE FROM handle_holds WHERE handle = ?1').bind(handle),
        );
      }
      set.handle = handle;
    }
    // Scelto (o confermato) l'handle, la scelta libera è usata.
    if (c.me.needs_handle_review) set.needs_handle_review = 0;
  }

  const columns = Object.keys(set);
  if (columns.length) {
    statements.unshift(
      c.db
        .prepare(`UPDATE users SET ${columns.map((name, i) => `${name} = ?${i + 3}`).join(', ')}, updated_at = ?2 WHERE id = ?1`)
        .bind(c.me.id, now, ...columns.map((name) => set[name])),
    );
    c.me = { ...c.me, ...set, updated_at: now };
    // Appena la condivisione si spegne (o parte una sessione privata) quello che si stava ascoltando sparisce.
    if (c.me.share_listening === 'off' || privateUntil(c.me, now) !== null) {
      statements.push(c.db.prepare('DELETE FROM presence WHERE user_id = ?1').bind(c.me.id));
    }
    try {
      await c.db.batch(statements);
    } catch (err) {
      if (isUniqueError(err, 'users.handle')) handleTakenError();
      throw err;
    }
  }
  return getMe(c);
}

// ---------- Foto, banner e sfondo ----------

async function putImage(c, column, max) {
  const image = await storeImage(c, {
    kind: column,
    ownerId: c.me.id,
    max,
    oldKey: mediaKey(c.me[column]),
    set: (img) => c.db.prepare(`UPDATE users SET ${column} = ?2, updated_at = ?3 WHERE id = ?1`).bind(c.me.id, JSON.stringify(img), Date.now()),
  });
  return json({ [column]: mediaJson(image) });
}

async function deleteImage(c, column) {
  await removeImage(
    c,
    mediaKey(c.me[column]),
    c.db.prepare(`UPDATE users SET ${column} = NULL, updated_at = ?2 WHERE id = ?1`).bind(c.me.id, Date.now()),
  );
  return noContent();
}

export const putAvatar = (c) => putImage(c, 'avatar', MAX_AVATAR_BYTES);
export const deleteAvatar = (c) => deleteImage(c, 'avatar');
export const putBanner = (c) => putImage(c, 'banner', MAX_BANNER_BYTES);
export const deleteBanner = (c) => deleteImage(c, 'banner');
// L'immagine dietro la scheda è un bonus dei membri (src/perks.js): il controllo viene prima di leggere il corpo.
// Prima ancora la misura dichiarata, come per foto e banner: un corpo troppo grande ha la risposta subito, senza
// aspettare il database mentre il client sta ancora mandando megabyte.
// Toglierla si può sempre; chi l'aveva caricata prima la tiene salvata, ma non si vede finché non ha il diritto.
export async function putBackground(c) {
  const declared = c.request.headers.get('content-length');
  if (declared !== null && Number(declared) > MAX_BACKGROUND_BYTES) tooLarge();
  requirePerks(await loadBadges(c.db, c.me.id, c.now), 'The profile background image');
  return putImage(c, 'background', MAX_BACKGROUND_BYTES);
}
export const deleteBackground = (c) => deleteImage(c, 'background');

// ---------- Il profilo degli altri ----------

// L'utente con quell'handle come lo può vedere chi chiede: null se non esiste, non è verificato o c'è un blocco
// (in un verso o nell'altro). Con la riga tornano anche i rapporti con chi chiede.
export async function visibleUser(c, rawHandle) {
  const handle = normalizeHandle(rawHandle);
  if (!handle || !HANDLE_RE.test(handle)) return null;
  const row = await c.db
    .prepare(
      `SELECT u.*,
         (SELECT 1 FROM friends f WHERE f.user_id = ?2 AND f.friend_id = u.id) AS is_friend,
         (SELECT r.id FROM friend_requests r WHERE r.from_id = ?2 AND r.to_id = u.id) AS sent_id,
         (SELECT r.id FROM friend_requests r WHERE r.from_id = u.id AND r.to_id = ?2) AS received_id,
         (SELECT 1 FROM follows fo WHERE fo.follower_id = ?2 AND fo.followee_id = u.id) AS i_follow,
         (SELECT 1 FROM follows fo WHERE fo.follower_id = u.id AND fo.followee_id = ?2) AS follows_me,
         ${blockedSql('?2', 'u.id')} AS blocked
       FROM users u WHERE u.handle = ?1 AND u.email_verified = 1`,
    )
    .bind(handle, c.me.id)
    .first();
  return row && !row.blocked ? row : null;
}

// Una visita al profilo: al massimo una per visitatore al giorno (UTC). Chi guarda il proprio non conta, e chi è
// bloccato non arriva fin qui. La chiave è un hash: non resta scritto chi ha guardato chi.
async function countView(c, user) {
  const day = dayOf(c.now);
  const key = (await auth.sha256Hex(`${day}:${user.id}:${c.me.id}`)).slice(0, 32);
  const [counted] = await c.db.batch([
    // Prima il contatore (solo se oggi questa visita non c'è ancora), poi la riga che la ricorda.
    c.db.prepare('UPDATE users SET views = views + 1 WHERE id = ?1 AND NOT EXISTS (SELECT 1 FROM profile_views WHERE key = ?2)').bind(user.id, key),
    c.db.prepare('INSERT OR IGNORE INTO profile_views (key, user_id, day) VALUES (?1, ?2, ?3)').bind(key, user.id, day),
  ]);
  if (counted.meta.changes) user.views = (user.views ?? 0) + 1;
}

export async function getUser(c, rawHandle) {
  const u = await visibleUser(c, rawHandle);
  if (!u) notFound('No one has this handle.');
  if (u.id !== c.me.id) await countView(c, u);
  const extras = await profileExtras(c.db, u, c.now);
  // Per un amico anche cosa ascolta e la stanza che ospita (src/live.js): nessuna richiesta in più dell'app.
  // Chi può seguire la sua sessione (src/session.js) vede se può farlo adesso, e cosa suona anche se non è amico.
  const view = async (relation, requestId = null) => {
    const live = await liveFields(c, u, relation);
    const along = await listenAlongFields(c, u, relation, live);
    return json({ user: { ...publicUser(u, c.now, relation, requestId, extras), ...live, ...along, ...followView(u, c.me.id) } });
  };
  if (u.id === c.me.id) return view('self');
  if (u.is_friend) return view('friend');
  if (u.sent_id) return view('request_sent', u.sent_id);
  if (u.received_id) return view('request_received', u.received_id);
  return view('none');
}

// Le playlist pubbliche di un profilo, se chi le ha vuole che si vedano (show_playlists). Le proprie si vedono sempre.
export async function getUserPlaylists(c, rawHandle) {
  const u = await visibleUser(c, rawHandle);
  if (!u) notFound('No one has this handle.');
  if (!u.show_playlists && u.id !== c.me.id) return json({ items: [], next_cursor: null });
  const limit = pageLimit(c.url, 50, 100);
  const cursor = decodeCursor(c.url, 2);
  const { results } = await c.db
    .prepare(
      `SELECT ${PLAYLIST_COLUMNS},
         (SELECT 1 FROM playlist_follows pf WHERE pf.playlist_id = p.id AND pf.user_id = ?2) AS is_following
       FROM playlists p JOIN users u ON u.id = p.owner_id
       WHERE p.owner_id = ?1 AND p.visibility = 'public'
         AND (?3 IS NULL OR p.updated_at < ?3 OR (p.updated_at = ?3 AND p.id > ?4))
       ORDER BY p.updated_at DESC, p.id LIMIT ?5`,
    )
    .bind(u.id, c.me.id, cursor?.[0] ?? null, cursor?.[1] ?? null, limit + 1)
    .all();
  const { items, next_cursor } = page(results, limit, (row) => [row.updated_at, row.id]);
  const role = (row) => (u.id === c.me.id ? 'owner' : row.is_following ? 'follower' : 'viewer');
  return json({ items: items.map((row) => playlistJson(row, role(row))), next_cursor });
}

// Ricerca per inizio dell'handle o del nome, solo fra chi vuole farsi trovare. Con meno di 2 caratteri non
// cerca: l'elenco torna vuoto, così un client può chiamarla a ogni tasto.
export async function searchUsers(c) {
  const q = (c.url.searchParams.get('q') || '').trim().replace(/^@/, '').toLowerCase();
  // Da un carattere: anche gli @nomi possono essere lunghi uno solo.
  if (charLength(q) < 1 || charLength(q) > 32) return json({ items: [] });
  // Tutto quello che comincia con q sta fra q e q seguito dall'ultimo carattere possibile.
  const end = `${q}\u{10FFFF}`;
  const { results } = await c.db
    .prepare(
      `SELECT u.id, u.handle, u.display_name, u.avatar, u.accent FROM users u
       WHERE ((u.handle >= ?1 AND u.handle < ?2) OR (u.name_key >= ?1 AND u.name_key < ?2))
         AND u.email_verified = 1 AND u.discoverable = 1 AND u.id != ?3
         AND NOT ${blockedSql('?3', 'u.id')}
       ORDER BY (u.handle = ?1) DESC, u.handle LIMIT ?4`,
    )
    .bind(q, end, c.me.id, SEARCH_RESULTS)
    .all();
  return json({ items: results.map(compactUser) });
}
