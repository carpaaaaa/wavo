# Server API (v1)

One small server shared by every client (Mac today; Windows, iPhone and Linux later). It never touches audio: it
stores accounts, profiles, friendships, what friends are listening to, playlists, the library, listening time and
leaderboards, and it hosts the live rooms where people listen together.

- Runtime: Cloudflare Workers. Storage: D1 (SQLite), R2 (images), one Durable Object class for live rooms.
- JSON in, JSON out. Times are milliseconds since the Unix epoch. Days and seasons are UTC.
- Auth: `Authorization: Bearer <session token>`. Tokens look like `ses_` plus 40 characters and are stored hashed
  (SHA-256). Everything needs a session except the auth routes, `GET /v1/handles/check`, `GET /v1/media/:key`,
  `GET /v1/health`, the room socket (it uses a ticket) and the payment webhook (it uses a signature).
- Errors: `{ "error": "<code>", "message": "<human text>" }` with a matching HTTP status. Codes are stable, text is
  not (it is English and may change). A few errors carry one extra field, noted where they appear.
- Every list that can grow is paginated with `?cursor=` and `?limit=` and returns `{ items, next_cursor }`.
  `next_cursor` is null on the last page. Cursors are opaque.
- CORS: every response allows any origin. Credentials are never cookies, only the bearer token.
- There is no scheduled job. Hourly cleanup and the closing of finished seasons happen on the first request that
  arrives when they are due.

## Accounts

Email and password, or Discord (see below). An account is usable only after the email is verified with a 6-digit
code.

| Method | Path | Body | Result |
|---|---|---|---|
| POST | `/v1/auth/signup` | `email, password, handle, display_name?, language?` | `202 { pending: true, email }` and a code by email |
| POST | `/v1/auth/verify` | `email, code, device?` | `200 { session_token, user }` |
| POST | `/v1/auth/resend` | `email` | `202 {}` (always, so it does not reveal who has an account) |
| POST | `/v1/auth/login` | `login` (email or handle), `password, device?` | `200 { session_token, user }`, or `403 email_not_verified` |
| POST | `/v1/auth/logout` | | `204` |
| POST | `/v1/auth/password/forgot` | `email` | `202 {}` (always) and a code by email |
| POST | `/v1/auth/password/reset` | `email, code, password` | `204`, every session is closed |
| GET | `/v1/auth/sessions` | | `{ sessions: [{ id, device, created_at, last_used_at, current }] }` |
| DELETE | `/v1/auth/sessions/:id` | | `204` |
| DELETE | `/v1/me` | `password` | `204`, account and all its data are deleted |

Rules

- Password: 8 to 256 characters. Stored as PBKDF2-SHA256 with a per-user salt.
- `display_name` defaults to the handle. `language` is `en` (default) or `it` and decides the language of emails.
- Code: 6 digits, valid 15 minutes, 5 wrong tries and it is burned, one new code per 60 s, 8 per day per address.
  Malformed codes do not use up a try. The email subject starts with the code.
- Until the email is verified the account cannot sign in. Signing in with the right password answers
  `403 email_not_verified`, with the account `email` in the body, and sends a new code if the last one is older
  than 60 s. A wrong password never reveals that the account is pending.
- An unverified account keeps its email and handle for 24 hours. After that it is removed when someone else asks
  for the same email or handle. Unverified accounts older than 7 days are removed by cleanup.
- Resetting the password also verifies the email (the code proves the mailbox).
- Sessions last 90 days from their last use. An account keeps at most 50 sessions.
- Failed sign-ins are counted per account and network (5), per account (20) and per network (30), with a
  15-minute lockout (`429 too_many_attempts`).
- `DELETE /v1/me`: 5 wrong passwords lock it for 15 minutes. An account with no password (created through Discord)
  sends `{ handle }` with its own handle instead. Deletion removes everything: rows, sessions, images, owned
  playlists, collaborations, follows, followers, reactions given and received, friendships, listening time, leaderboard entries (also in closed seasons),
  badges, and the person's place in live rooms. Tracks they added to other people's playlists stay, with
  `added_by: null`. The handle and email are free again at once.
- Without a mail service the server answers `503 email_unavailable` on signup, resend and forgot. If the email
  cannot be sent, signup answers `502 email_failed` and creates nothing.

Local development: when the variable `DEV_RETURN_CODES` is `"1"`, the answers of signup, resend and forgot also
carry `dev_code`, and no mail service is needed. Never in any other case.

### Sign in with Discord

The round trip goes through the browser and ends with a one-use ticket that only the app that started it can
exchange.

| Method | Path | Notes |
|---|---|---|
| GET | `/v1/auth/discord/start?challenge=&device=` | `302` to Discord. `challenge` is the base64url SHA-256 of a verifier the app keeps |
| GET | `/v1/auth/discord/callback?code=&state=` | where Discord sends the browser back. Answers a small HTML page |
| POST | `/v1/auth/exchange` | `{ ticket, verifier, device? }` → `200 { session_token, user, needs_handle_review }` |
| POST | `/v1/me/discord/link/start` | signed in. `{ challenge }` → `200 { url }`: open it in the browser to connect Discord to this account |
| POST | `/v1/me/discord/link/finish` | signed in. `{ ticket, verifier }` → `200 { discord: { username } }` |
| DELETE | `/v1/me/discord` | `204`. Refused (`409 last_sign_in_method`) when the account has no password |

- Without the Discord configuration these routes answer `404 not_configured`.
- The `state` sent to Discord is signed and lasts 10 minutes. A wrong or expired state ends on an error page.
- On the way back: an account already connected to that Discord id signs in. Otherwise, if Discord says the email
  is verified and a verified account has that email, Discord is connected to it and it signs in. Otherwise a new
  account is created: display name from Discord, a free handle derived from the Discord username, the email only
  if Discord verified it, no password. An unverified Discord email never opens an existing account and is not
  stored. A pending account that never verified that email is removed and gives way.
- A new account has `needs_handle_review: true`: its first handle choice in `PATCH /v1/me` (also keeping the
  proposed one) does not count against the change limit and frees the proposed handle at once.
- The callback page opens `<scheme>://accesso?ticket=<ticket>` (the scheme is the lowercase product name unless
  configured) and shows a button to do it by hand. The page is English or Italian by `Accept-Language` and loads
  nothing external.
- The ticket is valid 60 s and works once. Any attempt spends it, a wrong verifier too. Any failure of the
  exchange is `401 invalid_ticket`.
- Linking follows the same pattern. `link/start` takes its own `challenge`, and the signed state carries the
  account and the challenge. The callback of a link links nothing: it only creates a one-use ticket (60 s) bound
  to the account that started, the Discord identity just read and the challenge, and its page opens
  `<scheme>://discord?ticket=<ticket>`. `link/finish` links only when the session belongs to the account in the
  ticket and the verifier matches the challenge. So the person who authorised in the browser and the app that
  started the flow must be the same. Any failure is `400 invalid_ticket`, and any attempt spends the ticket.
- A sign-in ticket does not work on `link/finish`, and a link ticket does not work on `exchange`.
- Linking refuses a Discord account that belongs to another account: an error page (`409`) at the callback, or
  `409 discord_taken` at `link/finish`. Linking a second Discord account replaces the first.
- An account with no password can get one through `POST /v1/auth/password/forgot` if it has an email.

## Handles

Everyone has one `@handle`, unique in the whole service, separate from the free-form display name.

- 1 to 24 characters: `a-z`, `0-9`, `_` and `.`; stored lowercase, compared case-insensitively. A leading `@` is
  ignored.
- No period at the start or end, no two periods in a row.
- A list of reserved words (admin, support, official, the product name, route names and similar) cannot be taken.
- A handle can be changed twice every 14 days (`429 handle_change_limit`). The window starts at the first change.
  The old one stays reserved for its former owner for 14 days, and they can take it back.
- The permanent identity is the user id, so friends, playlists and links survive a rename. An old handle does not
  redirect.

| Method | Path | Result |
|---|---|---|
| GET | `/v1/handles/check?handle=` | `{ available, reason? }` where reason is `invalid`, `reserved` or `taken` |

## Profile

| Method | Path | Notes |
|---|---|---|
| GET | `/v1/me` | `{ user, counts, handle_changes_left, perks }`. `perks` is `{ member: true \| false, rooms: true \| false }` (see Member perks) |
| PATCH | `/v1/me` | any of the fields below. Answers like `GET /v1/me`. All or nothing |
| PUT | `/v1/me/avatar` | raw image body, 4 MB → `{ avatar }` |
| DELETE | `/v1/me/avatar` | `204` |
| PUT | `/v1/me/banner` | raw image body, 8 MB → `{ banner }` |
| DELETE | `/v1/me/banner` | `204` |
| PUT | `/v1/me/background` | raw image body, 8 MB → `{ background }`. Shown behind the whole profile card. Members only (`403 members_only`) |
| DELETE | `/v1/me/background` | `204`. Always allowed |
| GET | `/v1/users/:handle` | `{ user }`: public profile as the viewer may see it |
| GET | `/v1/users/:handle/playlists` | public playlists, paginated |
| GET | `/v1/users/:handle/stats` | public listening numbers (see Listening time) |
| GET | `/v1/users/:handle/link-preview?url=` | the rich preview of one link on that profile (see Links) |
| GET | `/v1/users/search?q=` | `{ items: [compact user] }`, at most 20 |
| GET | `/v1/media/:key` | the image itself, cached for a year |

Profile fields (each one optional in `PATCH`; `null` clears the ones that can be empty)

- `display_name` (1 to 32), `bio` (0 to 190, line breaks allowed), `pronouns` (0 to 40), `location` (0 to 40)
- `accent` (`#RRGGBB`), `banner_color` (`#RRGGBB`) used when there is no banner image
- `theme`: `{ colors: ["#RRGGBB", ...], angle, font?, mix? }`, 1 to 3 colours, `angle` a whole number from 0 to 360
  (default 135), `font` optional: `jakarta`, `grotesk`, `serif` or `wide` (the style of the name). `mix` optional: a
  whole number from 0 to 100, the share of the card covered by the first colour; when it is missing (or `null`) it
  is not stored and clients use 50. The gradient of the profile card. Any `#RRGGBB` is accepted, white, black and
  greys included: the server sets no limit on lightness or saturation. Not a member perk
- `card`: `{ opacity, blur }`, opacity 0.2 to 1 (default 1), blur 0 to 40 (default 0). How the profile card sits
  over the background image: `opacity` is the veil over the image, `blur` how much the image behind is blurred.
  Anyone can save it, but profiles carry it (and `background`) only while the person has the member perks
- `name_effect`: `none` (default), `tint`, `gradient`, `wave`, `shimmer`, `typewriter` or `offset`. `glow` is still
  accepted for older profiles; current clients show it as `none`
- `plate`: `{ style }` with style `gold`, `shadow` or `neon`, or `null` to remove it. The border of the profile
  card. Members only (see Member perks); removing it is always allowed. `dither`, the old name of `neon`, is still
  accepted from older clients and stored as `neon`
- `avatar_ring`: `{ color: "#RRGGBB", style, decoration? }` with style `none`, `solid` or `double`, and for members
  `gold`, `shadow` or `neon` (see Member perks; `dither`, the old name of `neon`, is still accepted and stored as
  `neon`). `glow` is still
  accepted for older profiles; current clients show it as `solid`. `decoration` is the id of a drawn decoration
  around the photo (see Photo decorations); it is drawn in `color`, with or without the ring line (`style: "none"`),
  or in the colours of the ring's member style when there is one.
  Values saved before decorations existed stay valid. Sending the ring without `decoration` removes it
- `status`: `{ emoji?, text (0 to 60), expires_at? }`. `emoji` must be one emoji (a flag, a keycap or a sequence
  count; letters and digits do not). `expires_at` is a time in the future chosen by the client (an hour, the end of
  the day, a week, or none); one that is already past clears the status. An expired status is not shown anywhere, and
  nothing is deleted when it expires. A status is public: anyone who can open the profile sees it.
- `note`: `{ text }` (1 to 60 characters, one line), or `null` (or an empty text) to remove it. A quick note, like
  the notes on Instagram. It lasts 24 hours from the moment it is written: the server stamps `expires_at` (now plus
  24 hours) and `created_at`, and ignores any `expires_at` the client sends. Writing it again starts 24 new hours.
  It only reaches friends (see "Quick note and status in lists"); the profile owner sees it too
- `showcase`: up to 6 pinned things, each an object with `kind` (`track`, `album`, `artist` or `playlist`) and at
  most 2 KB
- `anthem`: a track snapshot, the profile song
- `anthems`: up to 3 track snapshots, the profile songs, in order. Sending it replaces them all and wins over `anthem`;
  `[]` or `null` removes them. Profiles always carry both: `anthems` as a list and `anthem` as its first song (or `null`)
- `links`: up to 6 `{ kind, url, label? }`. `kind` is one of `website`, `instagram`, `tiktok`, `youtube`, `x`,
  `twitch`, `discord`, `github`, `soundcloud`, `spotify`, `other`, and is only a hint: clients recognise the platform
  from the address. `url` is checked and stored normalised (see Links). `label` is 0 to 40
- `featured_badges`: up to 6 `{ id, season? }` among the badges the person owns, shown first by clients
- `handle` (see the rules above), `language` (`en` or `it`)

`theme`, `card`, `plate` and `avatar_ring` reject unknown keys. Unknown top-level fields are ignored.

### Member perks

There are two rules, since 30 November 2026.

- **Profile customization** belongs to members: whoever has, among the badges their profile shows, `member` (any
  tier, while the membership lasts: a cancelled one counts until the end of the paid period), `founder` or
  `founder_friend` (shown as «GOAT» in the apps, since 11 December 2026). Other badges (`supporter`, `contributor`,
  ...) do not give it.
- **Public rooms** come with any support: `supporter` (any donation, kept forever), `member`, `founder`,
  `founder_friend` or the manual `contributor` badge. Whoever has the member perks always has this one too.

`GET /v1/me` (and `PATCH /v1/me`) carry `perks: { member: true | false, rooms: true | false }` next to `user`, so a
client shows each reserved choice only to who has it. A server from before 30 November 2026 sends only `member`, and
there rooms were a member perk: a client reads a missing `rooms` as the value of `member`.

| Perk | Needs | Where |
|---|---|---|
| The border of the profile card | `member` | `plate` in `PATCH /v1/me` |
| The ring styles `gold`, `shadow`, `neon` | `member` | `avatar_ring.style` in `PATCH /v1/me` |
| The image behind the whole profile card | `member` | `PUT /v1/me/background`, shown with its `card` |
| A room title, description and the public list | `rooms` | `POST /v1/jams`, `PATCH /v1/jams/:code` (see Public rooms) |

- Choosing a member perk without the right answers `403 members_only`; a room title, description or `public: true`
  without any support answers `403 supporters_only`. Either way nothing changes (the whole `PATCH` is refused, and
  `PUT /v1/me/background` stores nothing). Removing one is always allowed: `plate: null`, a plain ring style,
  `DELETE /v1/me/background`, an empty room title or `public: false`.
- Border and ring are independent: a `gold` border and a `shadow` ring can go together, also with a decoration.
- `neon` replaced `dither` on 30 November 2026. Writes still accept `dither` (from clients installed before) and store
  `neon`; profiles never carry `dither`: a value saved before the change is sent as `neon`
  (`server/migrations/2026-11-30-neon.sql` rewrites the stored ones). A client that does not know `neon` should treat
  it like any unknown style: no border, a plain ring.
- When the right ends (the membership ends or expires), nothing is deleted, but profiles (the owner's own view and
  everyone else's) stop showing the perks: `plate`, `background` and `card` become `null`, and a reserved ring style
  shows as `solid` with the same colour. Everything comes back as it was when the right comes back. An image
  uploaded before the background became a perk stays stored and counts in `media_bytes`; it is shown only to and
  for members.

### Photo decorations

A decoration is a flat figure the client draws around the photo (a stitched ring, beads, a laurel, a crown). The
server knows only the ids and the rules to unlock them; names and drawings belong to the clients. Clients draw it in
the ring `color`, or, with a member ring style, in that style's colours (gold, purple over a dark shadow, a lit red
line). Some are for
everyone, the others need a badge (see Badges). The rule is enforced here: saving a decoration that is not unlocked
answers `403 decoration_locked` and changes nothing (the whole `PATCH` is refused); an unknown id is
`400 invalid_avatar_ring`. A decoration whose badge is gone (`member` ends with the membership) is left out of the
profile, for the owner and for everyone else, and comes back if the badge does.

| Id | Needs |
|---|---|
| `stitch`, `beads`, `dial`, `grooves` | nothing, for everyone |
| `seal` | `founder`, `founder_friend`, `contributor` or `early_supporter` |
| `rays` | `streak_7` or higher (`streak_30`, `streak_100`) |
| `spectrum` | `minutes_1k` or higher (`minutes_10k`, `minutes_100k`) |
| `laurel` | any season badge (`season_champion`, `season_podium`, `season_top10`) |
| `crown` | `season_champion` |
| `gems` | `supporter`, `member` or `founder_friend` |
| `orbit` | `member` of tier 2 or 3, or `founder_friend` |

### Links

Saving: a link `url` must be a plain https address of at most 200 characters, without spaces or control characters,
without a user name or password (`https://www.youtube.com@evil.example/` is refused), without a port, with a real
site name (no IP numbers, no `localhost`, no names ending in `.local`, `.lan`, `.internal` and the like). It is saved
in its normalised form (lowercase host, internationalised host in punycode, the default port dropped). Anything else
is `400 invalid_links`. Old saved links are not rewritten until the next save.

`GET /v1/users/:handle/link-preview?url=<link>` answers `{ preview }` for a link that is on that profile (as the
viewer may see it: unknown handle and blocked pairs are `404`, a link that is not on the profile is `404`, a
malformed `url` is `400 invalid_url`). `preview` is `null` when the link has no preview, which is every link that is
not YouTube, Spotify or SoundCloud, and also a video that is private or gone or a site that does not answer. Else:
`{ provider, type, url, title, author, thumbnail }`, with `provider` `youtube`, `spotify` or `soundcloud`, `type`
the kind of thing (`video`, `playlist`, `track`, `album`, `artist`, `episode`, `show`, `set`, `user`), `url` the
canonical address, `author` and `thumbnail` possibly `null`. Clients call it when the person points at a link, not
when a profile opens, and keep the answer for the session. There is no preview for the platforms where the
client shows only the icon and the handle (Instagram, TikTok, X, Twitch, GitHub, Discord, websites).

What the Worker is allowed to fetch: nothing a person writes. For a recognised link it builds the address itself
from an identifier it has checked character by character, and the only addresses it ever requests are the official
oEmbed endpoints `https://www.youtube.com/oembed`, `https://open.spotify.com/oembed` and
`https://soundcloud.com/oembed`. The request has 3 seconds (`LINK_PREVIEW_TIMEOUT_MS`), follows no redirects (a
`3xx` is a failure), reads at most 64 kB and needs a JSON answer. Titles are cleaned (control and direction
characters removed, 140 characters at most); a thumbnail is kept only when it is an https address on a fixed host of
the site (`i.ytimg.com`, the Spotify image hosts, `*.sndcdn.com`). Clients load the thumbnail from that host.
The recognised shapes: YouTube `watch?v=`, `youtu.be/`, `shorts/`, `live/`, `embed/` and `playlist?list=` on
`youtube.com`, `www.`, `m.` and `music.`; Spotify `open.spotify.com/<track|album|playlist|artist|episode|show>/<id>`;
SoundCloud `soundcloud.com/<user>`, `/<user>/<track>` and `/<user>/sets/<set>`. Short links that redirect
(`spotify.link`, `on.soundcloud.com`) have no preview.

Cache and limits: the answer is kept in D1 (`link_previews`, one row per canonical address, shared by everyone).
A good answer, or the site saying the link is not there (`401`, `403`, `404`), is kept for a day; a failed
attempt for an hour (an older good answer is kept meanwhile). So one link costs one download a day at most.
Downloads that are really new are capped at 20 an hour per account and 600 an hour in all
(`LINK_PREVIEW_USER_PER_HOUR`, `LINK_PREVIEW_ALL_PER_HOUR`); past the cap a cached answer, even an old one, is still
served and only a link with nothing cached gets `429`. The route also counts against the search limiter (30 a minute
per account). Rows older than a week are deleted by the hourly cleanup. Tables: `migrations/2026-11-28-link-previews.sql`.

Privacy settings (all in `PATCH /v1/me` under `privacy`)

- `share_listening`: `friends` (default) or `off`. With `off` nothing is stored about what plays.
- `private_until`: a time until which listening is not shared (a private session), or null.
- `friend_requests`: `everyone` (default), `friends_of_friends` or `nobody`.
- `discoverable` (default true): whether the account shows up in search.
- `show_playlists` (default true): whether public playlists are listed on the profile and found by playlist search.
- `leaderboard` (default true): when false the account never appears in leaderboards, gets no season badge and
  shows no public listening numbers. Its own stats still work.
- `show_views` (default true): when false the view counter is hidden from others.
- `show_discord` (default false): when true the public profile shows the Discord username.
- `share_taste` (true for accounts created from 30 November 2026, false for older ones, which keep what they had):
  when true the person's taste summary (see Shared taste) is visible to their friends. Turning it off deletes the
  stored summary. A client reading a profile from an older server that lacks the key should treat it as false.
- `taste_audience` (default `friends`): `friends` or `everyone`: who sees the taste summary while `share_taste` is on.
  It is separate from `share_taste` on purpose: a client that only knows `share_taste` and sends it back as true
  does not turn `everyone` back into `friends`. Missing (older server) means `friends`.

Shared taste (optional, on by default for new accounts)

A small summary of what the person listens to, so two friends can see how compatible their taste is. The client computes
it locally from its own listening history and publishes it; the server only validates, stores and shows it. The
comparison itself (the compatibility percentage) is done by each client with the two summaries in hand.

- Set it with `PATCH /v1/me`: `taste` is `{ top_artists, top_genres }` or `null` to delete it. `privacy.share_taste` must
  be true after the request (it can be turned on in the same request), otherwise `400 taste_not_shared`. Like every
  `PATCH`, all or nothing.
- `top_artists`: at most 20, `top_genres`: at most 8. Each entry is `{ name, weight }` and nothing else: `name` is 1 to 80
  characters (genres 1 to 40, no control characters), `weight` a number above 0 and at most 1 (clients scale so the first
  one is 1). No name twice (compared ignoring case and accents). The server rounds weights to 3 decimals and orders the
  list from the heaviest. The whole summary is at most 4 KB of JSON. Anything else is `400 invalid_taste`.
- Two empty lists store nothing (`taste` stays `null`). `updated_at` is set by the server (milliseconds); a client may
  send one back but it is ignored.
- Who sees it: the person always sees their own (`taste` in `GET /v1/me`). **Friends** see it in `GET /v1/users/:handle`
  while `share_taste` is on, and so does **anyone** when `taste_audience` is `everyone`. Everyone else gets
  `taste: null`, as does anyone when it is off or never published. `GET /v1/friends/taste` stays friends only. Blocked
  pairs get `404` as for any profile. Ending a friendship hides it at once.
- Turning `share_taste` off clears `taste` in the same request, and turning it on again starts empty.
- Clients publish it at most once a day, and only while the setting is on: no periodic polling is needed. There is no
  server-side limit on how often, beyond the normal per-account one.

- `follow_policy` (default `everyone`): `everyone` or `nobody`. With `nobody` nobody new can follow the account
  (`403 follows_closed`); people who already follow stay.
- `show_follow_counts` (default true): when false the follower and following numbers, and the two lists, are hidden
  from everyone but the owner.
- `song_reactions` (default `friends`): who may react to the song the account is playing: `friends`, `followers`
  (friends and people who follow) or `off`. See Song reactions.
- `listen_along` (default `friends`): who may follow the account's listening session: `everyone`,
  `friends_followers`, `friends` or `off`. It only works while `share_listening` is `friends` and no private session
  is running. See Listening along.

Images

- PNG, JPEG, WebP or GIF, checked by their first bytes, not by the declared type (`400 invalid_image`). Over the
  size: `413 too_large`.
- Each answer gives `{ url, type, animated }`. `animated` is true for a GIF with more than one frame, for an
  animated WebP and for an APNG (a PNG with an `acTL` chunk of more than one frame; its `type` stays `image/png`).
  `url` is a path on this server and has no file extension: clients must not guess animation from the name.
- Animation is for everyone: photo, banner and background accept animated images with no badge or membership, within
  the same size limits (4 MB the photo, 8 MB the banner and the background). There are no short video banners (MP4):
  the server accepts only the four image formats above.
- What clients do with animated images (the Mac app, and the Windows client should match): decode once and share the
  frames between the card and the editor preview, draw the first frame only when the system asks to reduce motion
  (or the app's own setting does), and stop animating while the window is hidden or covered or while the image is
  scrolled out of view. Frames are scaled to the size they are drawn at; an image too big to keep in memory frame
  by frame is decoded as it plays.
- An image gets a new random key every time it changes, and the old object is deleted.
- Each account has 64 MB for all its images together (`403 media_full`). `GET /v1/me` reports the use in
  `counts`.
- `GET /v1/media/:key` needs no session: whoever has the key sees the image.

Views

- `GET /v1/users/:handle` by a signed-in viewer other than the owner counts one view per viewer per UTC day.
  Blocked viewers get `404` and do not count.
- The public profile has `views` (null when `show_views` is false). The owner always sees `views` in the user and
  `views_today` in `counts`. The server does not record who viewed whom.

The live profile (friends only)

`GET /v1/users/:handle` carries three extra fields, all `null` unless the viewer is a friend of the owner (they are
`null` on the viewer's own profile too: the app already knows its own player and room):

- `note`: the quick note, `{ text, expires_at, created_at }`. Friends and the owner only.
- `now_playing`: what the person listens to, `{ track, playing, position_ms, context, updated_at }`, the same data as
  an entry of `GET /v1/friends/activity` without the user. The position was `position_ms` at the server time
  `updated_at`; a client computes where it is now (position plus the time since, while `playing`, never past
  `duration_ms`) without asking again. `playing` is false when paused or when the last update is older than the
  presence interval plus a minute ("last played"). Nothing older than 7 days.
- `jam`: `{ code }` of the room the person hosts right now and in which someone is present, or null (a room left empty
  closes by itself within 5 minutes and is not offered, and a room is offered only once its host has joined it).
  Anyone with the code can join a room (see Listening together), so the code is shown to friends only, and only
  while the person shares listening.

Privacy: with `share_listening` off, or during a private session, `now_playing` and `jam` are both `null`: a person
who hides does not leak the code of their room either. Blocked pairs get `404` as always. The three fields cost one
database round trip for a friend's profile (the presence row and the room, read together) and none for anyone else.

Other rules

- `GET /v1/users/:handle` answers `404` for unknown handles, accounts not yet verified and blocked pairs.
- Search matches the start of the handle or of the display name, ignores case, needs at least 2 characters (fewer
  gives an empty list), and returns only discoverable, verified accounts, never the caller or blocked pairs.

## Friends

Friendship is mutual: one asks, the other accepts.

| Method | Path | Notes |
|---|---|---|
| GET | `/v1/friends` | `{ friends, incoming, outgoing }` |
| GET | `/v1/friends/taste` | `{ items: [{ user_id, taste }], next_cursor }`: the shared taste of every friend who published one, paginated (`limit` 1 to 100, default 50), ordered by `user_id`. One call for the whole friends list |
| POST | `/v1/friends/requests` | `{ handle }` → `201 { status: "pending", request }`. Asking someone who already asked you accepts at once: `200 { status: "friends", friend }`. Asking twice returns the same request |
| POST | `/v1/friends/requests/:id/accept` | `200 { friend }` |
| POST | `/v1/friends/requests/:id/decline` | `204` |
| DELETE | `/v1/friends/requests/:id` | `204`, withdraw your own request |
| DELETE | `/v1/friends/:user_id` | `204` |
| GET | `/v1/blocks` | `{ items: [{ user, created_at }] }` |
| POST | `/v1/blocks` | `{ user_id }` → `204` |
| DELETE | `/v1/blocks/:user_id` | `204` |

- The target's `friend_requests` setting is enforced: `nobody`, or `friends_of_friends` without a friend in
  common, answers `403 requests_closed`. A request that was already received can still be accepted.
- A declined or withdrawn request disappears with its notification. Nobody is told.
- Removing a friend also ends playlist collaborations between the two.
- A block removes the friendship, pending requests, notifications between the two, collaborations and playlist
  follows, and hides both ways: profile, search, playlists, friend requests, leaderboards and rooms answer as if
  the other did not exist. Removing the block does not bring the friendship back.
- Limits: 1,000 friends, 200 pending requests sent, 1,000 blocks.

Quick note and status in lists

- Every `friend` in `GET /v1/friends` and every `activity entry` in `GET /v1/friends/activity` carries `status` and
  `note` (null when the person has none, or when it has expired). Both are friends-only there: these lists only hold
  friends. The status is the same one the public profile shows.
- A status or note is hidden by the server from the moment it expires, so a list read after that never carries it.
  A client that keeps a list in memory should also hide it by itself when `expires_at` has passed.
- Nobody who is not a friend sees a note: not on the profile, not in search, not in playlists, rooms or
  leaderboards, which only carry the compact user.

## Followers

Following is one-way, like on Instagram: no request, no answer, no need to be friends. It is separate from
friendship: a follower sees only what the public profile shows. What a person is listening to stays with their
friends (`/v1/friends/activity`); the one thing a follower can do with it is react, and only when the person opens
that up (`song_reactions: followers`, see Song reactions).

| Method | Path | Notes |
|---|---|---|
| PUT | `/v1/users/:handle/follow` | `204`. Already following: `204`, nothing is written |
| DELETE | `/v1/users/:handle/follow` | `204`, also when not following |
| GET | `/v1/users/:handle/followers` | paginated, newest follow first: `{ items, next_cursor }` |
| GET | `/v1/users/:handle/following` | same, the people that account follows |
| DELETE | `/v1/me/followers/:user_id` | `204`, removes one of my followers without telling them |

- A list item is a compact user plus `since` (when the follow began) and `following` (whether the caller follows
  that person, so a client can draw Follow and Following buttons without more requests).
- Use your own handle to read your own lists. An account with `show_follow_counts` off shows empty lists to
  everyone else. Blocked pairs never appear in each other's lists.
- Errors: `404` for unknown, unverified or blocked people, `400 self_follow`, `403 follows_closed`
  (`follow_policy: nobody`), `409 following_full` (at most 1,000 followed accounts), `429 rate_limited` (at most
  200 new follows per day, and the per-account limiter on the follow, unfollow, remove follower and reaction routes).
- The public profile (`GET /v1/users/:handle`) gains `followers` and `following` (numbers, or null when the person
  hides them; the owner always sees them) and `follow`: `{ following, follows_you, can_follow }`. `GET /v1/me`
  gains `counts.followers` and `counts.following`. The numbers are kept on the account, so reading a profile never
  counts rows.
- Notification `follow`: `data` is `{ count, since }` and `from` is the latest follower. While it is unread, new
  followers join the same notification (the count goes up, `from` and `created_at` move to the newest) instead of
  creating another. Someone who follows and then unfollows before it is read leaves the count again, and a
  notification left with nobody disappears. Once it is read, the next follow starts a new one. Unfollowing never
  creates a notification.
- A block removes the follows between the two people, in both directions, and the numbers are corrected. Deleting
  an account does the same for all its follows.

## Listening activity

| Method | Path | Notes |
|---|---|---|
| PUT | `/v1/me/presence` | `{ track, position_ms?, playing?, context? }` → `{ shared }` |
| DELETE | `/v1/me/presence` | `204`, stop sharing now |
| GET | `/v1/friends/activity` | `{ items: [activity entry] }` |

- Clients call `PUT` about every 30 seconds while something plays. `playing` defaults to true.
- When `share_listening` is `off` or a private session is on, nothing about the track is stored, what was stored
  is deleted, and the answer is `{ shared: false }`. Turning sharing off deletes the stored entry at once.
- `/v1/friends/activity` returns only friends who share right now. An entry older than 2 minutes has
  `playing: false` ("last played"). Entries older than 7 days are not returned and are deleted.
- `track` is a snapshot (see Tracks). `context` is `{ kind: playlist | album | artist | jam | library, id?, name? }`.
- Each entry also has `my_reaction` (the caller's reaction id to that song, or null) and `can_react` (false when the
  person has turned reactions off). See Song reactions.

## Song reactions

A friend can react to the song someone is playing, with one of seven flat signs. A person who sets
`song_reactions: followers` also accepts them from people who follow them. Nothing is stored for a person who does
not share what they listen to, and nothing happens for a song that is not on their listening row right now.

| Method | Path | Notes |
|---|---|---|
| PUT | `/v1/users/:handle/reactions/:track_key` | `{ emoji }` → `200 { emoji }`. `:track_key` is the track `key`, URL-encoded |
| DELETE | `/v1/users/:handle/reactions/:track_key` | `204`, also when there is nothing to remove |

- The ids, with the sign a client without its own drawings can show: `love` (U+2764 U+FE0F), `fire` (U+1F525),
  `bolt` (U+26A1), `clap` (U+1F44F), `headphones` (U+1F3A7), `repeat` (U+1F501), `drop` (U+1F4A7). Any other value is
  `400 invalid_emoji`.
- `404 not_found`, always the same, for: no such person, not a friend (or not a follower with `song_reactions:
  followers`), reactions off, the person not sharing right now, that song is not the one on their row. It never says
  which, so reactions cannot be used to find out what someone listens to.
- One reaction per person, per target, per track: `PUT` again with another id changes it, with the same id writes
  nothing. At most 250 people can react to the same song of the same person (`409 reactions_full`; someone already
  there can still change theirs).
- A reaction lives 24 hours. Reads ignore older ones, and the hourly cleanup deletes them.
- Notification `song_reaction`: one per person and per song; `ref` is the track key and `data` is
  `{ track_key, title, artist, count, emojis: { <id>: <n> } }` (title and artist come from the listening row, not
  from the client). `from` is the latest person who reacted. A new person bumps it to unread and makes them `from`;
  changing a reaction recounts the `emojis` and nothing else; removing one recounts, and the notification goes when
  nobody is left.
- `GET /v1/me/pulse` gains `reactions`: `{ track_key, counts: { <id>: <n> }, total }` for the song the caller is
  playing now, or null when nothing is on their listening row. It adds no request: it rides on the pulse.
- A block removes the reactions between the two people, in both directions.

## Listening along

Following someone's session: you hear what they play, from where they are, and you follow their skips and pauses.
There is no room and you cannot add anything: that is a jam (see Jams), where the host invites and chooses whether
guests add songs. Who may listen along is the person's choice (`privacy.listen_along`), and they see who is listening.

| Method | Path | Notes |
|---|---|---|
| GET | `/v1/users/:handle/session` | `200 { host, track, playing, position_ms, context, updated_at, listeners }` |
| DELETE | `/v1/users/:handle/session` | Stop listening: `204`, also when you were not listening |
| GET | `/v1/me/listeners` | `{ count, items: [{ user, since }] }`: who is listening to me now, first arrived first, up to 50 |

- `position_ms` is already brought to now (saved position plus the time since, while playing, never past the track's
  `duration_ms`). `playing` is false when the person paused, or when their last update is older than the presence
  window. `listeners` counts the people listening, the caller included.
- `404 not_found`, always the same, for: no such person, a block, `listen_along` not allowing the caller, the person
  not sharing (or in a private session), nothing on their row within the presence window, or the caller themself.
- Each `GET` keeps the caller among the person's listeners. Clients ask every 10 to 15 seconds while listening along;
  someone who has not asked for 45 seconds is no longer listening. Listening to someone else removes the caller from
  the previous person's listeners: one person at a time. The server writes at most once every 20 seconds per listener.
- `GET /v1/me/pulse` gains `listeners`: `{ count, people: [{ user, since }] }` with the first 12, or
  `{ count: 0, people: [] }`. With sharing off or a private session nobody is listening.
- `GET /v1/users/:handle` gains `can_listen_along`: true when the caller may listen along right now (allowed, and the
  person is playing). When the caller is allowed but not a friend, `now_playing` is filled too (`jam` stays friends only).
- A block removes the listening rows between the two people; deleting an account removes its rows.


## Listening time, leaderboard, seasons

Listening time is credited by the server, never claimed by the client. On each `PUT /v1/me/presence`, if the
previous call for that account said `playing: true`, the time since that call is credited, at most 90 seconds.
`DELETE /v1/me/presence` credits up to that moment and stops the clock. There is one clock per account, so several
devices do not add up. Time is credited even when sharing is off or a private session is on (then only the time is
kept, never the track).

| Method | Path | Notes |
|---|---|---|
| GET | `/v1/me/stats` | `{ total_seconds, season: { id, seconds, counted_seconds, rank }, streak_days, best_streak_days, rooms_hosted, top_playlist_followers, days }` |
| GET | `/v1/users/:handle/stats` | `{ total_hours, season: { id, rank } }` |
| GET | `/v1/leaderboard?season=&scope=&limit=` | `{ season, entries, me }` |
| GET | `/v1/seasons` | `{ items: [season with champion and top], next_cursor }`, closed seasons, newest first |

- A season is a UTC calendar month, with id `YYYY-MM`.
- `rooms_hosted` counts hosted rooms that at least 3 people joined (the `host` badge); `top_playlist_followers` is the
  follower count of the owner's most followed public playlist (the curator badges). Both feed the badge progress.
- `seconds` is the real total. `counted_seconds` is what counts for the leaderboard: at most 12 hours per UTC day.
- `days` is the last 30 UTC days, oldest first, `{ day, seconds }`, zeros included.
- Streaks are consecutive UTC days with at least 10 minutes. `streak_days` is 0 once a whole day was missed.
- `rank` is null for an account that is out of the leaderboard or has no counted time.
- `/v1/users/:handle/stats` gives whole hours. With `leaderboard` off both numbers are null. Blocked pairs get `404`.
- Leaderboard: `season` is `current` (default) or a past `YYYY-MM`; `scope` is `global` (default) or `friends`
  (the caller and their friends, ranked among themselves); `limit` is 1 to 100 (default 50). Order: counted
  seconds, then who reached that total first. Entries are `{ rank, user, seconds, look }` with a compact user. Blocked
  users are hidden from each other and keep their real rank. `me` is `{ rank, seconds }` or null.
- `look` is how the person dresses their profile, so a client can draw the entry like a small profile card:
  `{ avatar_ring, name_effect, theme, plate, banner, member }`. The same rules as the profile apply, on today's badges
  (also for closed seasons):
  - `avatar_ring`, `name_effect` and `theme` (colours, angle, `font`, `mix`) are what the profile shows to everyone:
    a decoration the person no longer unlocks is left out, a member ring style without the perks comes back as
    `solid`, a stored `dither` reads as `neon`.
  - `plate`, the member ring styles and `banner` need the member perks (an active membership or `founder`, see Member
    perks). Without them `plate` and `banner` are null. `member` says whether the person has the perks.
  - `banner` is the profile banner, `{ url, type, animated }`: the client draws it as the background of the entry
    (cropped to fill, with a dark scrim), as a still frame in lists. Only the URL travels, never image data.
  - The viewer's own row pinned outside the top 100 has no entry: the client takes the look from `/v1/me`.
- `season` in the answer is `{ id, starts_at, ends_at, final }`. A past season returns the frozen result of its
  close (top 100).
- Season close: on the first request after a month ends that touches profile, presence, stats, leaderboard or
  seasons, every unclosed past season is closed exactly once. The close freezes the top 100 among accounts with
  `leaderboard` on at that moment and awards season badges to ranks 1 to 10 that have at least 60 counted minutes.
- `/v1/seasons` items are `{ id, starts_at, ends_at, final, closed_at, champion, top }`. `top` is the first 10
  entries, `champion` the entry with rank 1 or null. Both carry `look` like the leaderboard.

## Year in music, shared

The year in music card is made on the client from its own listening history; the server never sees that history. When
the person presses Share, the client sends only what is on the card, and only the parts left on. It is a snapshot:
it stays as sent until the next `PUT` (Update).

| Method | Path | Notes |
|---|---|---|
| GET | `/v1/me/recap` | `{ recap }`, the caller's shared card or null. Includes `visibility`, `updated_at`, `public_url` (only with `everyone`) and `image` |
| PUT | `/v1/me/recap` | `{ recap, visibility, tell_friends? }` → `{ recap, told_friends }`. Shares or replaces the card |
| DELETE | `/v1/me/recap` | `204`. Removes the card, its preview image and the notifications it sent. Fine when there is none |
| PUT | `/v1/me/recap/image` | A still PNG, JPEG or WebP, at most 2 MB → `{ image }`. The card as a picture, for the link preview. Only with `everyone` (else `409 recap_not_public`, or `409 recap_not_shared`) |
| GET | `/v1/users/:handle/recap` | `{ recap }` or `{ recap: null }`. Never says whether a card exists that the caller may not see |
| GET | `/v1/recap/:handle` | Public HTML page, no token. Only for a card shared with `everyone`; otherwise `404` with a "Nothing here" page |

- `recap`: `{ period, year?, since?, total_seconds?, listener?, top_artists?, top_songs?, top_genres?, longest_streak?,
  busiest_day? }`. `period` is `year` (then `year` is required), `last_30_days` or `all_time`. `since` (`YYYY-MM-DD`)
  is where the client's history starts when it begins after the period does. `listener` is an id, never a sentence:
  `starting`, `night-owl`, `early-bird`, `daily-ritual`, `loyalist`, `on-repeat`, `explorer`, `genre-hopper`,
  `marathoner`, `steady`. `top_artists` (at most 5 names), `top_songs` (at most 5 `{ title, artist }`), `top_genres`
  (at most 3 names), `longest_streak` (days), `busiest_day` (`YYYY-MM-DD`). A part turned off is simply left out; at
  least one part must be there. Unknown keys are a `400`.
- `visibility`: `friends` (friends only, on the profile) or `everyone` (anyone with an account who can open the
  profile, plus the public page at `public_url`). Checked on every read: a block or an ended friendship hides it at
  once, and blocked pairs never see each other's card.
- Hours: when the owner has `leaderboard` off, `total_seconds` is left out for everyone else, also on the public page,
  even if the setting changed after sharing. The owner always sees it.
- `tell_friends: true` sends every friend a `recap_shared` notification (`data` is `{}`, `from` is the owner), at most
  once every 7 days per account, also across Remove and share again. An Update inside that time sends nothing. With no
  friends nothing is sent and the 7 days are not used up. Ending a friendship (or a block) removes the notification
  between the two.
- Every `PUT` deletes the preview image, since it may show parts that are now off; the client uploads it again (only
  with `everyone`). The public page leaves the image out while the owner is off the leaderboard and the card has hours.
  Preview images are stored with a 5 minute cache, not a year (`GET /v1/media/` sends it; on a direct R2 address
  the zone's own cache rules may keep a copy longer). The public page has `noindex`, a strict CSP and
  `no-store`, so it is gone at once after Remove. `public_url` uses `RECAP_PUBLIC_BASE` when set (a page on the site), else this server.

## Badges

The server knows only badge ids. Names and descriptions are the client's job. Profiles (private and public) carry
`badges`, ordered by catalogue order, then newest first, and `featured_badges`.

| Id | How it is earned |
|---|---|
| `founder`, `founder_friend`, `contributor` | given and removed by admins only. `founder` and `founder_friend` (shown as «GOAT») give the member perks and public rooms; `contributor` gives public rooms |
| `member` | active membership, with `tier` 1, 2 or 3. Removed when the membership ends. Gives the member perks and public rooms (see Member perks) |
| `supporter` | supported the project at least once. Permanent. Gives public rooms (see Member perks) |
| `early_supporter` | one of the first 100 accounts to verify their email |
| `season_champion`, `season_podium`, `season_top10` | rank 1, ranks 2 and 3, ranks 4 to 10 of a closed season. Carry `season` and `rank`; one per season, kept forever |
| `minutes_100k`, `minutes_10k`, `minutes_1k` | total listening time passed that many minutes |
| `streak_100`, `streak_30`, `streak_7` | that many days in a row |
| `curator` | a public playlist of theirs reached 10 followers |
| `curator_100` | a public playlist of theirs reached 100 followers |
| `curator_1k` | a public playlist of theirs reached 1,000 followers |
| `host` | hosted 10 rooms that had at least 3 people |
| `mover` | imported a library with `/v1/library/import` |

- The table is in catalogue order. A badge is never removed automatically, except `member`.
- Every badge awarded creates a `badge` notification with `{ badge_id, season?, rank?, tier? }`.
- Season badges are awarded only by the season close.

Admin routes (accounts listed in the `ADMIN_ACCOUNTS` configuration; everyone else gets `403 forbidden`)

| Method | Path | Body | Result |
|---|---|---|---|
| POST | `/v1/admin/badges` | `{ handle, badge, tier? }` | `201 { badges }` (`200` if nothing new) |
| DELETE | `/v1/admin/badges` | `{ handle, badge }` | `204` |

Only `founder`, `founder_friend`, `contributor`, `supporter` and `member` can be given this way
(`400 invalid_badge`). `member` needs `tier` 1, 2 or 3; giving it again changes the tier.

### Supporters

`POST /v1/hooks/bmc` receives the webhook of the Buy Me a Coffee service. The request must carry
`x-signature-sha256`, the hex HMAC-SHA256 of the raw body with the webhook secret. Without a configured secret the
route answers `404 not_configured`; with a wrong or missing signature `401 invalid_signature`. Accepted events
always answer `200 { ok: true }`, with `ignored` when nothing was done.

- `donation.created` and `recurring_donation.started` give `supporter`.
- `membership.started` and `membership.updated` with an active status give `member` with its tier, and
  `supporter`.
- `membership.cancelled`, a cancelled status or `membership.paused` remove `member`. When the cancellation takes
  effect at the end of a paid period that is still running, `member` stays until then.
- The payer is matched to an account by verified email, ignoring case. If no account has that email yet, the
  entitlement waits and is applied when an account verifies that email.
- Membership levels map to tiers through configuration (level name or id to 1, 2 or 3). Unknown levels are tier 1.
- Repeated or late deliveries do not change the result: a membership event older than the last one applied for
  that payer is ignored.
- Test events from the service dashboard, refunds and other event types are ignored.
- The server keeps only who, which badge and the tier. Of an email with no account it keeps only a hash.

## Tracks

The server has no catalogue (apart from the few featured tracks below). A track is a small snapshot the client sends and gets back unchanged:

```json
{
  "key": "isrc:GBUM71029604",
  "title": "…", "artists": [{ "name": "…" }], "album": { "title": "…" },
  "duration_ms": 215000, "isrc": "GBUM71029604", "artwork": "https://…",
  "refs": { "deezer": "…", "musicbrainz": "…" }
}
```

`key` identifies the recording, not where the audio comes from: `isrc:<code>` when known, otherwise a provider id
(`dz:<id>`, `mb:<id>`, `au:<id>`…) or `h:<hash of normalised title, artist and duration>`. A snapshot is at most 2 KB.

The server checks only what it needs: `key` (1 to 200 characters), `title` for a track, `duration_ms` (a number,
when present) and the size (`400 snapshot_too_large`). Album and artist snapshots need only `key`.

## Featured

Songs uploaded to Wavo itself, which the apps put first in «Popular right now». They are added by whoever runs the
server (`server/scripts/brano-in-evidenza.mjs`), never from the apps. No sign-in needed for either route.

| Method | Path | Notes |
|---|---|---|
| GET | `/v1/featured` | `{ tracks }`, up to 10 snapshots in order. Cached for 5 minutes |
| GET, HEAD | `/v1/tracks/:id/audio` | the audio (`audio/mp4` or `audio/mpeg`). Honours `Range` (`206`, `416`); cached for a day |

- A featured track's key is `wv:<id>` (16 characters, `a-z2-7`) and `refs.wavo` is the same id: the app builds the
  audio address from the id and its own server, never from a link inside the snapshot.
- `artwork` is a full address. `explicit` is always there.
- A track taken out of the list stays playable from playlists and likes until it is deleted.

## Library

| Method | Path | Notes |
|---|---|---|
| GET | `/v1/library?kind=&since=` | liked tracks, saved albums, followed artists. `kind` is `track`, `album` or `artist` |
| PUT | `/v1/library/:kind/:key` | body is the snapshot. Its `key` must be the key in the path |
| DELETE | `/v1/library/:kind/:key` | `204` |
| POST | `/v1/library/import` | `{ tracks?, albums?, artists? }`, up to 500 snapshots in all → `{ added }` |

- Entries are `{ kind, key, snapshot, added_at, updated_at }`, in order of change.
- Without `since` the list has everything that is in the library. With `since` it has what changed after that
  time, including removals as `{ kind, key, removed: true, updated_at }`. The last `updated_at` received is the
  next `since`. Removals are remembered for 90 days.
- Putting something that is already there updates the snapshot and keeps `added_at`.
- Import keeps the order given (the last snapshot is the most recent) and leaves existing entries as they are.
- Limit: 50,000 entries per account (`403 library_full`).

## Playlists

| Method | Path | Notes |
|---|---|---|
| GET | `/v1/playlists` | mine, the ones I collaborate on, the ones I follow. Paginated, most recently updated first |
| POST | `/v1/playlists` | `name, description?, visibility?, collaborative?, accent?` → `201 { playlist }` |
| GET | `/v1/playlists/:id` | `{ playlist, items, next_cursor }`, items paginated (500 per page by default) |
| PATCH | `/v1/playlists/:id` | name, description, visibility, collaborative, accent, pinned → `{ playlist }` |
| DELETE | `/v1/playlists/:id` | `204` |
| PUT | `/v1/playlists/:id/cover` | raw image, 4 MB → `{ cover }` |
| DELETE | `/v1/playlists/:id/cover` | `204` |
| POST | `/v1/playlists/:id/items` | `{ tracks: [snapshot], after_item? }`, up to 500 at once → `201 { items }` |
| DELETE | `/v1/playlists/:id/items` | `{ item_ids }` → `204` |
| POST | `/v1/playlists/:id/items/move` | `{ item_id, after_item? }` → `204` |
| PUT · DELETE | `/v1/playlists/:id/collaborators/:user_id` | `204` |
| PUT · DELETE | `/v1/playlists/:id/follow` | `204`, public playlists only |
| POST | `/v1/playlists/:id/copy` | `{ name? }` → `201 { playlist }`, a private copy of a playlist I can see |
| GET | `/v1/playlists/search?q=` | public playlists by name or description. Paginated (20 per page, at most 50), most followed first |
| GET | `/v1/playlists/popular` | the most followed public playlists of other people. Paginated (20 per page, at most 50) |

- `visibility`: `private` (default), `link` (anyone signed in who has the id), `public` (listed on the profile and
  found by playlist search).
- A private playlist answers `404` to anyone who is not the owner or a collaborator, on every route. A `link`
  playlist is readable by id and never listed. A playlist of a blocked pair answers `404`.
- `name` is 1 to 100 characters, `description` 0 to 300.
- Only the owner renames, deletes, changes the cover and manages collaborators. Others who can see the playlist
  get `403 forbidden`.
- Collaborators must be friends of the owner (`403 not_friends`), at most 50. They see the playlist even when it
  is private, and they add, remove and move items while `collaborative` is true. A collaborator can remove
  themselves. Adding one sends a `playlist_invite` notification.
- Adding items: `after_item` is an item id (insert after it), `null` (insert at the start) or absent (append).
  Moving: `after_item` is an item id, or `null` or absent for the start.
- Every item records who added it and when: `{ id, track, added_by, added_at }`.
- `pinned` belongs to the owner; everyone else sees `false`. `role` is `owner`, `collaborator`, `follower` or
  `viewer`. `collaborators` is present only in `GET`, `PATCH`, `POST` and copy answers, not in lists.
- Following needs a public playlist that is not already yours (`403 not_public`, `409 own_playlist`). When a
  playlist stops being public its followers are removed.
- A copy has the same items in the same order, added by the copier now. The cover is not copied.
- Limits: 10,000 items per playlist (`403 playlist_full`), 2,000 playlists per account (`403 playlists_full`),
  2,000 followed playlists.

Finding public playlists

- Search matches any part of the name or the description. It ignores case for ASCII letters only (other letters,
  such as `É`, match as written), and treats `%`
  and `_` as plain characters. Fewer than 2 characters or more than 100 give an empty list, so a client can
  search on every keystroke.
- Both lists hold only public playlists of verified accounts whose `show_playlists` is on, never those of a
  blocked pair (in either direction). Search also returns the caller's own public playlists, even with
  `show_playlists` off. Popular leaves out the caller's own playlists and empty ones.
- Order: `followers` descending, then `updated_at` descending, then `id`. The answer is `{ items, next_cursor }`
  like the other playlist lists, and `role` tells the caller where they stand (`owner`, `collaborator`, `follower`,
  `viewer`).
- Each item also has `artwork`: the artwork URL (http or https) of the first track that has one, or `null`. It is
  meant for playlists without a `cover`.
- `discoverable` covers people search only. To keep public playlists out of these lists, turn `show_playlists`
  off or make them `link`.

Activity of a playlist with collaborators

| Method | Path | Notes |
|---|---|---|
| GET | `/v1/playlists/:id/activity` | `{ items, next_cursor }`, newest first, 50 per page (at most 100) |

- Owner and collaborators only, even when the playlist is public or has followers (`403 forbidden` for anyone else
  who can see it; `404` as everywhere for a private one). A solo playlist keeps no log and answers an empty list.
- An item is `{ id, kind, user, target, count, tracks, created_at, updated_at }`. `kind` is `add`, `remove`, `move`,
  `join` (a collaborator was added: `target` is who) or `leave` (a collaborator was removed or left: `target` is who,
  `user` is who did it). `user` is null when that account was deleted. `count` is how many songs, and `tracks` are
  up to three `{ key, title, artist }` (the first ones of the entry). `id` grows by one per entry in a playlist.
- Several `add`, `remove` or `move` by the same person within 10 minutes of the previous entry become one entry
  ("Ben added 3 songs"): the count grows, `updated_at` moves. Another person's action in between starts a new one.
- Entries are written when a collaborator exists (or is added), by the routes that add, remove and move items and
  by the collaborator routes. The last 200 entries of each playlist are kept. Deleting the playlist deletes its log.
- The per-song `added_by` labels are unchanged.

## Listening together

A room where a group hears the same thing at the same moment and shares one queue.

| Method | Path | Notes |
|---|---|---|
| POST | `/v1/jams` | `{ guests_can_add?, guests_can_control?, only_friends_add?, title?, description?, public? }` → `201 { code, host, settings, title, description, public }` |
| GET | `/v1/jams` | `{ rooms: [public room] }`: the public list, see Public rooms |
| GET | `/v1/jams/:code` | `{ code, host, settings, people, track, playing, title, description, public }` |
| PATCH | `/v1/jams/:code` | `{ title?, description?, public? }`, host only → answers like `GET /v1/jams/:code` |
| POST | `/v1/jams/:code/invite` | `{ user_ids }` → `{ invited: [user_id] }` |
| POST | `/v1/jams/:code/ticket` | `{ ticket, expires_at }`, a one-use ticket, valid 30 s, to open the socket |
| GET | `/v1/jams/:code/ws?ticket=` | WebSocket. No bearer token: the ticket is the credential |

- The code is 6 characters from an alphabet without look-alikes (no 0, O, 1, I, L); lowercase is accepted. Up to
  32 people. One person with several devices counts once.
- An account hosts one room at a time. Creating another answers `409 already_hosting` with the `code` of the
  open one.
- If the host leaves, the room passes at once to whoever has been there longest. An empty room pauses and closes
  after 5 minutes.
- Guests can suggest tracks unless the host turns that off (`guests_can_add`, default true). With
  `only_friends_add` (default false) only the host's friends add, while anyone with the code can still join and
  listen; it follows the current host when the room passes to someone else. Controlling playback
  is the host's choice (`guests_can_control`, default false). The host can always do everything. A guest can
  always remove a track they added, unless it is the one playing.
- Invites reach friends only, as a `jam_invite` notification with `{ code }`. The inviter must be in the room or
  host it (`403 not_in_room`). Non-friends are skipped silently. An unread invite to the same room is not repeated.
- A used, expired or foreign ticket answers `401 invalid_ticket`. Without the `Upgrade` header: `426`. A full room:
  `409 room_full`. A kicked person: `403 kicked`. Someone blocked by the host gets `404`.
- The queue holds up to 200 tracks, 50 per `queue.add`.

### Public rooms

A room can have a title, a short description and be listed among the public rooms that `GET /v1/jams` recommends,
where anyone can find it and join. These three come with any support (`perks.rooms`, see Member perks): a one-off
donation is enough, a membership is not needed.

- `title`: 1 to 40 characters, one line, trimmed; an empty text or `null` means no title, and the answers carry
  `null`. `description`: 0 to 80 characters, one line; `null` means empty, and the answers always carry a text
  (`""` when there is none). `public`: `true` or `false` (default false).
- `POST /v1/jams` and `PATCH /v1/jams/:code` take the same three fields. Sending a non-empty title, a non-empty
  description or `public: true` needs `perks.rooms` (`403 supporters_only`; servers before 30 November 2026 asked
  for the member perks and answered `403 members_only`); empty values, `null` and `public: false` are allowed to
  everyone, so a host without the right, or who took over the room from someone with it, can still clear them.
- Only public rooms with a title are listed. A public room without a title can be saved (and a title can be
  removed from a public room): it simply stays out of the list until it has one. Errors: `400 invalid_title`,
  `400 invalid_description`, `400 invalid_public`.
- `PATCH` is for the current host only (`403 not_host`); it changes only the fields it carries and answers like
  `GET /v1/jams/:code`. An unknown room, or one whose host is in a block with the caller, is `404`.
- `GET /v1/jams` lists at most 20 open public rooms with a title, of other people: never the caller's own, never
  one whose host blocked or was blocked by the caller. Rooms with no one inside are listed too (`listeners: 0`).
  Order: `listeners` descending, then `created_at` descending (newest first; before 30 November 2026 it was oldest
  first). When there are more than 20 such rooms, the 20 asked are those with the most people inside, then the
  newest. A client is expected to reorder by how close each room's `music` is to the viewer's own taste (see
  below), keeping this order between rooms that are equally close; the server does not compare tastes.
  A closed room is gone from the list (an empty room closes after 5 minutes), and a room that does not answer in
  time (2 seconds) is left out. A room whose host no longer has `perks.rooms` (a membership ended with no donation
  behind it) leaves the list while it stays open, and comes back if the right comes back. The list is the same for
  everyone and is cached for up to 30 seconds: titles, listeners, songs and music can be that old; the caller's own
  room and blocks are always applied fresh. The route counts against the search limiter (30 a minute per account).

`public room` (in `GET /v1/jams`)

```json
{
  "code": "K7M2QX",
  "title": "Sunday slow records",
  "description": "Vinyl only, no skips",
  "host": { "id": "98aabc53-e2db-4236-b032-22842fd7556d", "handle": "ada", "display_name": "Ada", "avatar": null, "accent": "#FF8800" },
  "listeners": 4,
  "now_playing": { "title": "A track", "artist": "An artist", "artwork": "https://…" },
  "music": { "artists": [{ "name": "An artist", "tracks": 3 }, { "name": "Another", "tracks": 1 }], "album_ids": ["302127", "11205422"] },
  "created_at": 1795769010369
}
```

`listeners` is how many people are in the room right now (one person with several devices counts once).
`now_playing` is the current track of the room (playing or paused), or `null` when nothing was started: `title`,
`artist` (the first artist of the snapshot, `""` when it has none) and `artwork`, present only when the snapshot has
an http or https artwork. `title` is always a text here, since only rooms with a title are listed.

`music` is what the room plays, in short, so a client can compare it with the viewer's taste: it looks at the current
item (or the first one, when nothing was started) and the next ones, 12 tracks in all. `artists`: the first artist of
each of those tracks, counted (`tracks`), the most frequent first, ties in queue order, at most 10; the same name
written with other capitals, accents or spaces counts as one, spelled as the first track spells it. `album_ids`: the
`album.id` of those tracks, when the snapshot has one, in queue order, at most 6, so a client can look up genres in
its catalog (snapshots carry no genres). Both lists are empty when the queue is.

Socket messages are JSON with a `t` field.

Client to server: `ping { c }`, `queue.add { tracks, next? }`, `queue.autoplay { tracks, after }`, `queue.remove { id }`, `queue.move { id, after? }`,
`play { position_ms? }`, `pause`, `seek { position_ms }`, `skip { to }` (`next`, `prev` or an item id),
`settings { guests_can_add?, guests_can_control?, only_friends_add? }`, `kick { user_id }`, `host { user_id }`, `react { emoji }`, `end`.

Server to client: `pong { c, s }`, `state { rev, server_time, host_id, settings, people, queue, current }`,
`reaction { user_id, emoji }`, `error { code }`, `ended`.

- Every change sends the whole `state` to everyone, with a higher `rev`.
- Each person in `people` (and in `GET /v1/jams/:code`) is `{ user_id, handle, display_name, avatar, accent,
  avatar_ring, joined_at }`. `avatar_ring` is the photo ring of their profile, `{ color, style, decoration? }` or
  `null`, with the same rules as the profile: a decoration only while their badges unlock it, a member style
  (`gold`, `shadow`, `neon`) only while they have the member perks, otherwise `solid` with the same colour. It is read
  when the person joins: a change made while inside shows after they join again.
- `pong` carries `s`, the server time, and the `c` the client sent.
- `queue.add` appends, or with `next: true` inserts right after the current item. It never starts playback. An
  append goes before the autoplay items that have not played yet: a song someone picked comes before the filler.
- `queue.autoplay` keeps the music going when the queue runs out. The host's app picks the recommended tracks and
  sends them with `after`, the id of the last queue item it saw. Rules: host only (`autoplay_not_host`); 1 to 10
  valid tracks (`autoplay_invalid`); something is current and fewer than 2 items follow it
  (`autoplay_not_needed`); `after` is still the last item (`autoplay_stale`), so two appends never stack up (a
  second device of the host, a song added meanwhile). Tracks without `duration_ms`, and songs already in the queue
  or dropped from it recently (same `key`, or same title without tails like "(Live)" and same first artist) are
  skipped; when none is left: `autoplay_duplicates`. The items carry `autoplay: true` and `added_by: null`. When the
  room had stopped at the end of the last track, the first new item starts at once. To make room, the oldest
  played items leave the queue so it stays at 150 at most after an autoplay append. Clients ignore the `autoplay_*`
  errors.
- `queue.move` without `after` moves to the front.
- `play` with nothing current starts the first item. `play` on a track that reached its end restarts it.
- `skip` starts the target at 0, playing. `skip next` on the last item answers `error end_of_queue`.
- Removing the current item moves to the next one, at 0.
- `kick` closes that person's sockets (close code 4003) and they cannot rejoin this room. `end` sends `ended` to
  everyone and closes the room (close code 4000).
- `react` reaches everyone, the sender included. More than one every 250 ms per socket is dropped.
- Error codes: `forbidden`, `not_found`, `bad_message`, `unknown_type`, `invalid_tracks`, `invalid_track`,
  `snapshot_too_large`, `queue_full`, `empty_queue`, `nothing_playing`, `end_of_queue`, `invalid_position`,
  `invalid_settings`, `invalid_emoji`, `kicked`, `account_deleted`, and for `queue.autoplay` `autoplay_not_host`,
  `autoplay_invalid`, `autoplay_not_needed`, `autoplay_stale`, `autoplay_duplicates`.

`current` is `{ item_id, position_ms, at, playing }`: the position was `position_ms` at server time `at`. A client
estimates its clock offset from a few `ping`/`pong` round trips, computes where playback should be right now, seeks
when it is off by more than 1.5 s and nudges otherwise. The server is the only source of truth for the timeline.

When the current track should have ended (its position is past the `duration_ms` of the snapshot) the room moves
to the next item by itself. The next item starts exactly when the previous one ended. After the last item the room
stops at its end, until `queue.autoplay` brings more (the Mac app of the host sends them before the queue ends). A track without `duration_ms` never advances by itself.

## Notifications

| Method | Path | Notes |
|---|---|---|
| GET | `/v1/notifications?since=` | `{ items, next_cursor, unread }`, newest first. `since` keeps only the ones created after that time |
| POST | `/v1/notifications/read` | `{ up_to? }` → `204`. Marks as read everything up to that time (default: now) |

Kinds and their `data`: `friend_request` `{ request_id }`, `friend_accepted` `{}`, `jam_invite` `{ code }`,
`playlist_invite` `{ playlist_id, name }`, `badge` `{ badge_id, season?, rank?, tier? }`, `follow` `{ count, since }` and
`song_reaction` `{ track_key, title, artist, count, emojis }` (the last two sum up many people in one row, see
Followers and Song reactions) and `recap_shared` `{}` (a friend shared their year in music, see Year in music, shared). A notification tied to something (a request, a room, a playlist) disappears with it.
Notifications are kept 90 days.

`GET /v1/me/pulse?limit=` is what a client asks every `pulse_seconds` while its window is in front: `{ notifications,
activity, reactions, listeners, pulse_seconds, presence_seconds }`, the first two shaped like `GET /v1/notifications` and
`GET /v1/friends/activity`. New social counters and notifications ride on it: they never need a timer of their own.

## Limits

Requests are rate limited per network on the sign-in routes, per account everywhere else, and per network overall
(`429 rate_limited` with `Retry-After`). Follow, unfollow, remove follower and reaction writes have their own
per-account limiter (30 a minute). People search, playlist search, link previews and the public rooms list
(`GET /v1/jams`) share the search limiter (30 a minute per account). Bodies are capped at 256 KB, except image
uploads and the two bulk routes (`/v1/library/import` and `POST /v1/playlists/:id/items`), which accept 1.5 MB.

## Shapes

Compact user (inside lists: friends, playlist owner, leaderboard entries, notifications)

```json
{ "id": "98aabc53-e2db-4236-b032-22842fd7556d", "handle": "ada", "display_name": "Ada",
  "avatar": { "url": "/v1/media/pntw5k5qczr45bzcnt7cag5rohhp6ldd", "type": "image/gif", "animated": true },
  "accent": "#FF8800" }
```

Image: `{ "url": "/v1/media/<key>", "type": "image/png", "animated": false }`, or null.

Badge: `{ "id": "early_supporter", "awarded_at": 1795769010382 }`. A season badge adds `season` and `rank`.
`member` adds `tier`.

`user`, private view (`GET /v1/me`, verify, login, exchange)

```json
{
  "id": "98aabc53-e2db-4236-b032-22842fd7556d",
  "handle": "ada",
  "display_name": "Ada",
  "bio": "Night listener.",
  "pronouns": "she/her",
  "location": "Lugano",
  "accent": "#FF8800",
  "banner_color": "#102030",
  "avatar": { "url": "/v1/media/pntw5k5qczr45bzcnt7cag5rohhp6ldd", "type": "image/gif", "animated": true },
  "banner": null,
  "background": null,
  "theme": { "colors": ["#FF0066", "#3300FF"], "angle": 135, "mix": 65 },
  "card": { "opacity": 0.8, "blur": 12 },
  "plate": { "style": "gold" },
  "name_effect": "glow",
  "avatar_ring": { "color": "#FF8800", "style": "shadow" },
  "status": { "emoji": "🎧", "text": "headphones on", "expires_at": null },
  "note": { "text": "slow records only today", "expires_at": 1795855410369, "created_at": 1795769010369 },
  "showcase": [{ "kind": "album", "key": "h:album1", "title": "An album" }],
  "anthem": { "key": "isrc:TEST00000001", "title": "A track", "duration_ms": 180000 },
  "links": [{ "kind": "website", "url": "https://example.com/ada", "label": "Site" }],
  "badges": [
    { "id": "member", "tier": 2, "awarded_at": 1795769010413 },
    { "id": "early_supporter", "awarded_at": 1795769010382 },
    { "id": "season_podium", "season": "2026-10", "rank": 2, "awarded_at": 1793491200000 }
  ],
  "featured_badges": [{ "id": "season_podium", "season": "2026-10" }, { "id": "member" }],
  "created_at": 1795769010369,
  "views": 0,
  "discord": null,
  "email": "ada@example.com",
  "email_verified": true,
  "has_password": true,
  "taste": null,
  "needs_handle_review": false,
  "language": "en",
  "privacy": {
    "share_listening": "friends",
    "private_until": null,
    "friend_requests": "everyone",
    "discoverable": true,
    "show_playlists": true,
    "leaderboard": true,
    "show_views": true,
    "show_discord": false,
    "share_taste": false,
    "follow_policy": "everyone",
    "show_follow_counts": true,
    "song_reactions": "friends",
    "listen_along": "friends",
    "taste_audience": "friends"
  }
}
```

`taste` is the person's own shared taste (see Shared taste), or null.

`discord` is `{ "username": "..." }` when Discord is connected. `email` is null for an account created through
Discord without a verified email.

`GET /v1/me` wraps it:

```json
{
  "user": { },
  "counts": { "friends": 1, "friend_requests": 0, "playlists": 0, "unread_notifications": 3,
              "media_bytes": 66, "media_allowance_bytes": 67108864, "views_today": 0, "followers": 3, "following": 7 },
  "handle_changes_left": 2,
  "perks": { "member": true }
}
```

`plate`, `background` and `card` are `null`, and a `gold`, `shadow` or `neon` ring shows as `solid`, while the
person does not have the member perks (see Member perks); the same holds in the public view.

`user`, public view (`GET /v1/users/:handle`): the same fields from `id` to `created_at`, then

```json
{
  "views": 1,
  "discord": null,
  "taste": {
    "top_artists": [{ "name": "Daft Punk", "weight": 1 }, { "name": "Justice", "weight": 0.6 }],
    "top_genres": [{ "name": "Electro", "weight": 1 }],
    "updated_at": 1795769010447
  },
  "relation": "friend",
  "request_id": null,
  "now_playing": { "track": { "key": "isrc:TEST00000002", "title": "Another track", "duration_ms": 180000 },
                   "playing": true, "position_ms": 42000, "context": null, "updated_at": 1795769010448 },
  "jam": { "code": "K7RM2X" },
  "followers": 3,
  "following": 7,
  "follow": { "following": true, "follows_you": false, "can_follow": true }
}
```

`relation` is `self`, `friend`, `request_sent`, `request_received` or `none`. `request_id` is set for the two
request relations. `views` is null when hidden, `discord` is null unless `show_discord` is on, `taste` is null unless
the viewer is the person or a friend of someone who shares it. `followers` and `following` are null when the person hides
them (see Followers). The public view has no `email`, `language`, `privacy`, `has_password` or `needs_handle_review`. `note` (it sits with
`status` in the common part), `now_playing` and `jam` are null unless `relation` is `friend` (`note` is also shown when
it is `self`); see "The live profile".

`friend` (in `friends`): a compact user plus `since`, `status` and `note`

```json
{ "id": "98aabc53-e2db-4236-b032-22842fd7556d", "handle": "ada", "display_name": "Ada", "avatar": null,
  "accent": "#FF8800", "since": 1795769010425,
  "status": { "emoji": "🎧", "text": "headphones on", "expires_at": null },
  "note": { "text": "slow records only today", "expires_at": 1795855410369, "created_at": 1795769010369 } }
```

Friend request (in `incoming` and `outgoing`; `user` is the other person)

```json
{ "id": "440381ff-e37e-4e93-9cdf-cf711d68d62a",
  "user": { "id": "da2c75f2-89bf-4d35-a506-18aa493b97f0", "handle": "cara", "display_name": "Cara", "avatar": null, "accent": null },
  "created_at": 1795769010438 }
```

`playlist`

```json
{
  "id": "d49e2ae7-05d2-49c0-80c1-7bbbeee0b7e2",
  "name": "Morning",
  "description": "To wake up",
  "visibility": "public",
  "collaborative": true,
  "accent": null,
  "cover": null,
  "owner": { "id": "98aabc53-e2db-4236-b032-22842fd7556d", "handle": "ada", "display_name": "Ada", "avatar": null, "accent": "#FF8800" },
  "item_count": 1,
  "followers": 0,
  "role": "owner",
  "pinned": false,
  "created_at": 1795769010442,
  "updated_at": 1795769010445,
  "collaborators": [
    { "id": "b5fbc7c6-5ef9-4f43-b168-0076a1ea86f8", "handle": "ben", "display_name": "Ben", "avatar": null, "accent": null }
  ]
}
```

`playlist item` (also the shape of a room queue item)

```json
{
  "id": "3djfryoc2ixsiuxcojmi",
  "track": { "key": "isrc:TEST00000001", "title": "A track", "duration_ms": 180000 },
  "added_by": "b5fbc7c6-5ef9-4f43-b168-0076a1ea86f8",
  "added_at": 1795769010445
}
```

`added_by` is a user id, or null when that account no longer exists.

`activity entry`

```json
{
  "user": { "id": "98aabc53-e2db-4236-b032-22842fd7556d", "handle": "ada", "display_name": "Ada", "avatar": null, "accent": "#FF8800" },
  "track": { "key": "isrc:TEST00000002", "title": "Another track", "duration_ms": 180000 },
  "playing": true,
  "position_ms": 42000,
  "context": { "kind": "playlist", "id": "d49e2ae7-05d2-49c0-80c1-7bbbeee0b7e2", "name": "Morning" },
  "updated_at": 1795769010448,
  "status": { "emoji": "🎧", "text": "headphones on", "expires_at": null },
  "note": null,
  "my_reaction": "fire",
  "can_react": true
}
```

`notification`

```json
{
  "id": "dd78fe49-5836-4538-af2a-cac9ab0c05ba",
  "kind": "playlist_invite",
  "from": { "id": "98aabc53-e2db-4236-b032-22842fd7556d", "handle": "ada", "display_name": "Ada", "avatar": null, "accent": "#FF8800" },
  "data": { "playlist_id": "d49e2ae7-05d2-49c0-80c1-7bbbeee0b7e2", "name": "Morning" },
  "created_at": 1795769010444,
  "read": false
}
```

`from` is null for `badge` notifications.

Leaderboard (`GET /v1/leaderboard`)

```json
{
  "season": { "id": "2031-03", "starts_at": 1930089600000, "ends_at": 1932768000000, "final": false },
  "entries": [
    {
      "rank": 1,
      "user": { "id": "98aabc53-e2db-4236-b032-22842fd7556d", "handle": "ada", "display_name": "Ada", "avatar": null, "accent": null },
      "seconds": 18000,
      "look": {
        "avatar_ring": { "color": "#AA3355", "style": "neon", "decoration": "gems" },
        "name_effect": "shimmer",
        "theme": { "colors": ["#6E7FD8", "#D07AA8"], "angle": 135, "font": "serif" },
        "plate": { "style": "neon" },
        "banner": { "url": "/v1/media/banners/98aabc53.jpg", "type": "image/jpeg", "animated": false },
        "member": true
      }
    },
    {
      "rank": 2,
      "user": { "id": "1c396963-a02c-4b66-a467-c52f12d58872", "handle": "bruno", "display_name": "Bruno", "avatar": null, "accent": null },
      "seconds": 14400,
      "look": { "avatar_ring": null, "name_effect": "none", "theme": null, "plate": null, "banner": null, "member": false }
    }
  ],
  "me": { "rank": 4, "seconds": 3600 }
}
```

Stats (`GET /v1/me/stats`)

```json
{
  "total_seconds": 95,
  "season": { "id": "2031-03", "seconds": 95, "counted_seconds": 95, "rank": 1 },
  "streak_days": 0,
  "best_streak_days": 0,
  "days": [{ "day": "2031-02-09", "seconds": 0 }, { "day": "2031-03-10", "seconds": 95 }]
}
```

Room `state` message

```json
{
  "t": "state",
  "rev": 4,
  "server_time": 1795769017347,
  "host_id": "e83c5244-86ab-4c78-a098-b662af946972",
  "settings": { "guests_can_add": true, "guests_can_control": false, "only_friends_add": false },
  "people": [
    { "user_id": "e83c5244-86ab-4c78-a098-b662af946972", "handle": "ada", "display_name": "Ada",
      "avatar": null, "accent": "#FF8800", "joined_at": 1795769017338 },
    { "user_id": "0a0cc902-5967-410e-9849-9e04670bc030", "handle": "ben", "display_name": "Ben",
      "avatar": null, "accent": null, "joined_at": 1795769017344 }
  ],
  "queue": [
    { "id": "zznzslfa2oe6vskshedc",
      "track": { "key": "isrc:TEST00000001", "title": "A track", "duration_ms": 180000 },
      "added_by": "e83c5244-86ab-4c78-a098-b662af946972",
      "added_at": 1795769017347 }
  ],
  "current": { "item_id": "zznzslfa2oe6vskshedc", "position_ms": 0, "at": 1795769017347, "playing": true }
}
```

`people` is ordered from who has been there longest. `current` is null when nothing was started.
