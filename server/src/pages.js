// Le pagine pubbliche del server: la presentazione, le norme sulla privacy e i termini di servizio. Le chiede Google
// per pubblicare l'accesso con Google (home page, privacy e termini nella pagina Branding), e servono a chiunque voglia
// sapere cosa succede ai suoi dati. In inglese come l'app, senza niente da fuori: nessuna immagine, carattere o script.

import { appName } from './brand.js';

const UPDATED = 'December 16, 2026';
const CONTACT = 'support@charstudio.app';

const esc = (s) => String(s).replace(/[&<>"']/g, (ch) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[ch]);

const home = (name) => ({
  title: name,
  body: `<h1>${esc(name)}</h1>
<p class="lead">A free, open source music app for your Mac. Huge catalog, lyrics in time with the song, a real equalizer, friends and listening together.</p>
<ul>
<li>Lyrics that follow every word, in light and dark.</li>
<li>An equalizer with presets, crossfade and even volume.</li>
<li>Profiles you can make your own, playlists with your covers, public or private.</li>
<li>See what friends are playing, or hide it. Start a jam and listen together.</li>
<li>Bring your playlists and liked songs from other services.</li>
</ul>
<p><a href="/privacy">Privacy</a> <span class="dot"></span> <a href="/terms">Terms</a> <span class="dot"></span> <a href="mailto:${CONTACT}">${CONTACT}</a></p>`,
});

const privacy = (name) => ({
  title: `Privacy, ${name}`,
  body: `<h1>Privacy</h1>
<p class="meta">Updated ${UPDATED}</p>
<p>${esc(name)} is free and open source. It has no ads, does not track you, and never sells or shares your data. This page says what the server keeps and why.</p>
<h2>What we keep</h2>
<ul>
<li><b>Your account:</b> email address, a hash of your password (never the password itself), your @name and display name.</li>
<li><b>Your profile:</b> what you choose to add, such as a photo, banner, bio, pronouns, location, links and colors.</li>
<li><b>Your library:</b> liked songs, saved albums and artists, followed playlists, and the playlists you make.</li>
<li><b>Friends:</b> who you are friends with and pending requests.</li>
<li><b>Listening:</b> the song you are playing, shown to friends if sharing is on, and to the people you let listen along (everyone, friends and followers, friends only or nobody; friends only by default). While someone listens along, you see who it is and they appear in your listeners until they stop. You can turn sharing off or start a private session at any time. Listening time is counted for the monthly leaderboard.</li>
<li><b>Jams:</b> the shared queue while a jam is open.</li>
<li><b>Sessions:</b> the name of each device you sign in on, so you can sign it out.</li>
<li><b>Listening history:</b> how long you listened each day, for your stats, streaks and the leaderboard. Your last song stays visible to friends for up to a week, if sharing is on.</li>
<li><b>Taste:</b> a short summary of the artists and genres you listen to most, made on your device and shown to friends, or to everyone if you choose. Share my taste is on for new accounts; turning it off deletes the summary.</li>
<li><b>Year in music:</b> made on your device and kept there. Only if you share it, the server keeps the numbers on the card you chose to show (such as hours, top artists and songs), for friends or for everyone, with a public link in the second case. Remove takes it away.</li>
<li><b>Connected accounts:</b> if you link Discord, its id and username.</li>
<li><b>Support:</b> if you support the project through Buy Me a Coffee, a fingerprint of your email (not the email itself), the tier and its status, to give you the right badge.</li>
</ul>
<h2>Signing in with Google or Discord</h2>
<p>If you choose it, we receive your name, email address, whether the email is verified, and an account id. We use them only to sign you in and to fill in your name. We do not get access to anything else in your Google or Discord account.</p>
<h2>Music</h2>
<p>Most songs play on your device from third-party music services, and that audio never passes through our server. A few songs uploaded to ${esc(name)} itself (shown first in Popular right now) stream from our server on Cloudflare; asking for them sends nothing about you beyond the request itself.</p>
<h2>Where it lives</h2>
<p>The server, the database and your images run on Cloudflare. Verification codes are sent by email through Cloudflare. To stop abuse, your network address is kept for up to a day next to failed sign-in and sign-up attempts, then deleted. A small sample of requests is kept in Cloudflare's logs for up to a week to fix problems; these logs can include the address and the page asked for.</p>
<h2>Your choices</h2>
<p>You can change or remove anything in your profile. Deleting your account in Settings removes your account and everything in it from the server.</p>
<h2>Contact</h2>
<p>Questions about your data: <a href="mailto:${CONTACT}">${CONTACT}</a>.</p>
<p><a href="/">${esc(name)}</a> <span class="dot"></span> <a href="/terms">Terms</a></p>`,
});

const terms = (name) => ({
  title: `Terms, ${name}`,
  body: `<h1>Terms of service</h1>
<p class="meta">Updated ${UPDATED}</p>
<p>${esc(name)} is free and open source software. By using it you agree to these terms.</p>
<h2>Your account</h2>
<p>Keep your password to yourself. You are responsible for what happens in your account. One person, one account.</p>
<h2>Be decent</h2>
<p>Names, profiles, playlists and jams are seen by others. No harassment, hate, impersonation, spam or illegal content. We may remove content or close accounts that break these rules.</p>
<h2>Music and other services</h2>
<p>Most music comes from third-party services, and their terms apply when you use them. ${esc(name)} hosts only the few songs uploaded to it, shown first in Popular right now.</p>
<h2>No warranty</h2>
<p>${esc(name)} is provided as is, without warranties of any kind. We do our best to keep it running, but it may change, pause or stop.</p>
<h2>Changes</h2>
<p>If these terms change, the date above changes too.</p>
<h2>Contact</h2>
<p><a href="mailto:${CONTACT}">${CONTACT}</a></p>
<p><a href="/">${esc(name)}</a> <span class="dot"></span> <a href="/privacy">Privacy</a></p>`,
});

const PAGES = { '/': home, '/privacy': privacy, '/terms': terms };

/** La pagina per questo percorso, o null. */
export function page(pathname, env) {
  const make = PAGES[pathname.replace(/\/+$/, '') || '/'];
  if (!make) return null;
  const { title, body } = make(appName(env));
  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<title>${esc(title)}</title>
<style>
:root { --fg: #131312; --muted: #5f5e5a; --bg: #fafaf8; --accent: #f71735; }
@media (prefers-color-scheme: dark) { :root { --fg: #f3f2f0; --muted: #a5a39e; --bg: #0f0f0f; } }
body { margin: 0; background: var(--bg); color: var(--fg); font: 16px/1.6 -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif; }
main { max-width: 640px; margin: 0 auto; padding: 56px 24px 72px; }
h1 { font-size: 34px; line-height: 1.15; letter-spacing: -0.02em; margin: 0 0 12px; }
h2 { font-size: 18px; margin: 32px 0 6px; }
p, li { color: var(--fg); }
.lead { font-size: 19px; color: var(--muted); }
.meta { color: var(--muted); font-size: 14px; margin-top: 0; }
ul { padding-left: 20px; }
li { margin: 6px 0; }
a { color: var(--accent); text-decoration: none; font-weight: 600; }
.dot { display: inline-block; width: 4px; height: 4px; border-radius: 2px; background: var(--muted); vertical-align: middle; margin: 0 8px; }
</style>
</head>
<body>
<main>
${body}
</main>
</body>
</html>`;
  return new Response(html, {
    headers: {
      'content-type': 'text/html; charset=utf-8',
      'cache-control': 'public, max-age=3600',
      'x-content-type-options': 'nosniff',
      'content-security-policy': "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'",
    },
  });
}
