# Mac app and the real server: working notes

Wiring the Mac app to the server through PlayerCloud. State first, then what is left, then mismatches.

## State (2026-11-27, end of session)

Server on 8788 stopped, its data folder deleted, `lsof -i :8788` empty, no app process left. Build clean
(`PLAYER_BUILD_DIR=$HOME/Library/Caches/player-build-server Scripts/build.sh`). Nothing committed.

### Wired
- `Stato/Server.swift` (`Server.comune`): one `APIClient` built lazily. Base URL: env `SERVER`, else
  `@AppStorage("server")`, else `Marchio.server`. `ClientIdentity(Marchio.nome, Marchio.versione, Host name)`.
  Session store: `Portachiavi` (Keychain generic password, service = bundle id, account `sessione`); in `SCATTO`
  runs an in-memory store so the real Keychain session is never touched. Launch: `avvia(app)` loads catalog charts
  for Home, then `controlla()` = health + `restoreSession()`. States `controllo / irraggiungibile / pronto`.
  Session events: `.expired` / `.signedOut` -> `staccato()` clears account, profile, friends, rail, liked keys,
  presence; the window falls back to the sign-in view by itself (Finestra gates on `account == nil`).
  `entrato(user)` syncs first (liked keys -> `lettore.preferiti`, playlists -> `app.playlist`, friends listening ->
  `app.amici`, profile -> `app.profilo`, `Scaffale.cambiata`) and only then sets `account`, so pages never compare
  hearts before they arrive. Friends listening refresh every 60 s while signed in.
  Presence: `racconta()` (fed by `AppModel.raccontaAlServer`) queues into one task that calls
  `PresenceReporter.update` in order; the reporter does the 30 s cadence. Sign-out calls `reporter.clear()` first.
  Callbacks: `apri(url)` handles `<schema>://accesso?ticket=` (exchange) and `<schema>://discord?ticket=` (link).
  `sonda()` probes the Discord start URL without following redirects so the browser opens only on a 302.
- `Stato/ServiziServer.swift`: `Testi` (server error code -> plain English), `alServer {}` wrapper,
  `Converti` (CompactUser -> Persona with a stable tint when no accent, badges, name effects, link kinds, showcase
  albums, image files), `ServerAccount` (@Observable).
- `Stato/ServiziServerSociale.swift`: `ServerSociale` (friends, requests resolved by request id OR person id,
  search, my profile, others' profiles, profile save with every field + 3 image uploads, privacy, leaderboard,
  past seasons).
- `Stato/ServiziServerLibreria.swift`: `ServerLibreria` (playlists with items cached by `updated_at`, owner,
  collaborators, visibility, follow/unfollow, items with who added them, cover upload, add/remove/move, liked
  songs, saved albums and followed artists keyed by catalog id `dz:...`).
- `Stato/Portachiavi.swift`: the Keychain `SessionStore` (legacy keychain: the data-protection one needs a
  provisioning profile the app does not have).
- `Stato/ProvaServer.swift`: headless proof (see below).
- `AppModel.init` (2 lines at the end): `if Server.scelto { Server.comune.collega(self) }` replaces only account,
  sociale, libreria (catalogo, impostazioni = `ImpostazioniVere`, jam stay as set); `raccontaAlServer` set.
  `Server.scelto`: false in `SCATTO` runs without `SCATTO_SERVER=1`, false with `DATI_PROVA=1` (DEBUG), else true.
- `Avvio.swift`: `.task` real (`Server.comune.avvia`) vs demo (`Dimostrazione.carica`); `.onOpenURL`;
  `handlesExternalEvents` on view and scene; Scatto runs `ProvaServer.esegui` when `Server.scelto`;
  `playlist:prova` / `persona:prova` resolve to what the proof created.
- `Viste/VistaAccesso.swift`: brand only while checking; "Can't reach the server" + Try again + (DEBUG) Use demo
  data; email not verified -> code step with that email; DEBUG "Use the local code N" under the code boxes (fills
  them); Discord has its own busy flag and returns right after opening the browser; resend shows errors; server
  messages (Discord callback, session expired) show under the password. `PROVA_ACCESSO=server` signs up for real.
- `Viste/VistaProfilo.swift`: `Profilo.giorniNoti` (default true); the "days in a row" cell hides when false
  (others' profiles from the server: the server does not publish streaks). Design otherwise unchanged.
- `project.yml`: PlayerCloud package + dependency.

### Proven (headless, own server on 127.0.0.1:8788, DEV_RETURN_CODES=1)
Run: `SCATTO=<png> SCATTO_SERVER=1 SERVER=http://127.0.0.1:8788 SCATTO_VISTA=home <app binary>` (the proof refuses
to run without `SERVER`; hard deadline 240 s, `SCATTO_SCADENZA` changes it).
Last full run (with `PROVA_SCADENZA=1`): 29/29 steps ok, facts in
`/private/tmp/claude-501/-Users-carpa-Desktop/4e86993c-18dd-48d4-8990-fce67175b9d2/scratchpad/server-app/prova-finale.png.json`:
keychain round trip, wrong sign-in text, unverified account + right password -> `EmailDaConfermare` with its email,
taken handle text, sign-up + dev code, wrong code text, verify, handle checks, profile save
(every field, avatar/banner/background uploaded, read back raw from `/v1/me`), playlist (public, collaborative,
cover, 2 tracks), likes/album/artist, second account, friend request + accept, unknown handle text, collaborator
adds a track ("added by Ben"), presence via `app.raccontaAlServer` -> reporter -> friend sees it and A sees the
friend, leaderboard credits ~6 s (global + friends), past seasons, friend profile with now playing, private session
-> `shared:false` and the friend sees nothing, search + follow a friend's public playlist, decline and withdraw by
person id (the VistaPersona path), Discord "isn't set up yet" with no browser opened, stray callback message, app
state (rail, friends listening, liked keys), a like saved from "another device" survives
`Scaffale.allineaPreferiti` and reaches the player. `PROVA_SCADENZA=1`: session revoked from another device -> account nil,
"You were signed out. Sign in again." (capture `scadenza.png`).
Captures checked (all in `<scratchpad>/server-app/`): `prova2.png` (home), `profilo.png`, `amici.png`,
`libreria.png`, `libreria-brani.png`, `classifica.png`, `playlist.png`, `persona2.png`, `accesso.png`,
`accesso-codice.png` (dev code hint), `accesso-irraggiungibile.png` (SERVER on a closed port), `scadenza.png`.
Liked songs were intact on the server after the library capture (Scaffale.allineaPreferiti did not un-like).
Demo mode untouched: `SCATTO` profilo and accesso with `SERVER` set but no `SCATTO_SERVER` drew the demo world and
the server log gained no lines. Closed port + `SCATTO_SERVER=1` + home: health fails, `usaDatiDiProva()` switches to
demo (account `carpa`, 8 rail playlists), capture `chiuso-home.png`. No `com.carpa.solco` (now `com.carpa.wavo`) Keychain item left behind.
Listening amounts are seconds, so the leaderboard reads "0 min": real, not a display bug.

### Gotchas
- Server limit codetry 30/h per network (verify + reset): each proof run uses 4 verifies, so after ~7 runs on one
  server you get "Too many tries. Wait N seconds". Restart the server with a fresh data folder.
- Do not use `Packages/PlayerCloud/Scripts/server-locale.sh` for this: it is hardwired to 8787 (the PlayerCloud
  live tests) and its stop deletes `server/.wrangler`. Start by hand: schema with `wrangler d1 execute DB --local
  --persist-to <tmp> --file schema.sql`, then `wrangler dev --local --port 8788 --ip 127.0.0.1 --inspector-port
  9339 --persist-to <tmp> --var DEV_RETURN_CODES:1`. Kill only your own pid tree.
- In files that import PlayerCloud, bare `Badge` is the app's type; the server's is `PlayerCloud.Badge`.
- Hearts: `ServerLibreria` remembers the server's liked keys; every fetch adds keys new on the server to
  `lettore.preferiti` and removes keys gone from it, `imposta(preferito:)` keeps the set current. Without this,
  `Scaffale.allineaPreferiti` deleted likes made on another device when Library opened.
- Playlist tile cache trusts `updated_at`: the server bumps it on item add/remove/move, cover and PATCH
  (`server/src/playlists.js`), not on collaborator changes (the playlist page always reads fresh).

## Left to do
- Jam (`ServizioJam`) still demo. Needs: `POST /v1/jams` (409 already_hosting carries `code`), `GET /v1/jams/:code`,
  ticket + `JamClient` socket (state/rev, clock offset from ping/pong, seek if off by more than 1.5 s), invites
  (`POST /v1/jams/:code/invite`, friends only), people as `Persona` via `Converti.persona`, queue items as
  `VoceRaccolta` (added_by -> Persona). The Home friends panel always shows a fake "invites you to a jam" card; real
  invites are `jam_invite` notifications (`NotificationsPoller`). ProvaJam uses the demo "carpa" persona.
- Import (`ServizioImpostazioni.importa`) still demo. Needs: `POST /v1/library/import` (500 snapshots per call,
  `importLibrary(allTracks:)`), create playlists + `addPlaylistItems(allTracks:)`, then `Scaffale.cambiata`.
- No UI to link Discord (Settings only has the Discord presence toggle). `ServerAccount.collegaDiscord()` and the
  `discord?ticket=` callback are wired, untested against a configured server.
- Changing the server address in Settings applies on the next launch (or on Try again while signed out).
- Not proven headless: the real windowed launch path (same code as the proof), account deletion with a password
  (it asks with a system alert), Discord with a configured server, `onOpenURL` reaching the single open window
  (`handlesExternalEvents` set on view and scene, callback logic itself proven through `Server.apri`).
- `needs_handle_review` (new Discord accounts may confirm the proposed handle once for free) has no UI.

## Mismatches between views and server
- `elimina()` has no password; the server needs it. The service asks with an `NSAlert` + secure field; accounts
  without a password (Discord) confirm with the handle, as the page already asks.
- Free-text "Your name on Discord" has no server field. The server only has the linked Discord account and
  `privacy.show_discord`. Non-empty text -> `show_discord: true` (if linked), empty -> false; typing a name without
  a linked account gives a plain error.
- Link kinds: app has generic kinds (sito, social, video, musica, codice, altro), server has precise ones. To server
  the host decides (instagram.com -> instagram...), else sito -> website, rest -> other; an unchanged URL keeps its
  stored kind. Back to the app precise kinds map to the generic ones; "other" guesses from the host.
- Others' profiles: no season hours in public stats (taken from the top-100 leaderboard if there, else 0), no
  streak (cell hidden), no friend count, no mutual friends (section stays hidden).
- Collaborators cannot edit items from the UI: views gate on `Raccolta.mia` (owner only); "Add to playlist" lists
  only owned playlists. No UI to add collaborators (the proof uses the API directly).
- Private session needs an end time: the switch sets `private_until = now + 6 h` (`ServerSociale.durataSessionePrivata`)
  only when it flips. The copy says nothing "counts toward the leaderboard"; the server still credits time.
- `privacy.show_playlists`, `banner_color`, showcase entries of kind track/artist/playlist: no UI.
  Saving the profile rewrites the showcase from the app's albums, so non-album entries set by another client drop.
- A login answering `email_not_verified` carries no `dev_code` (the server sent a new code by itself).
- Presence context (playlist/album) is not sent: the player does not say where a track was started from.
- Server images have no file extension: animated GIF covers in `CopertinaViva` (which checks `.gif`) show still. Profile photos and banners no longer have this problem (see Profile identity below): they are read by their bytes.
- Discord-only accounts have no email: Settings shows it empty.

## Profile identity (28 Nov): moving images, photo decorations, links

- `Design/ImmagineAnimata.swift`: `Immagine` (the view every profile image uses) draws GIF, animated WebP and APNG through ImageIO, decided
  by the bytes, never the file name. `SequenzaImmagine` decodes once at the size it is drawn (steps of 256, 512, 768, 1024 px so the card and the
  editor preview share the frames), all frames in the background when they fit in 40 MB, else one frame ahead keeping three. `VistaAnimata`
  runs one timer with the frame delays and only while the image shows: it stops when the window is hidden, covered or miniaturized, when the app
  is hidden, when the image scrolls out (`onScrollVisibilityChange` plus the clip view of the enclosing scroll view). With reduce motion (system
  or the app's `riduciEffettiProfili`) it keeps the first frame. Measured: about 1% of one core while a 660x240, 36 frame GIF plays, debug build.
- `Design/DecorazioniFoto.swift`: 11 flat decorations drawn with `Canvas`, in the ring color, one slow light pass on appear and on hover.
  The catalogue and unlock rules are `AvatarDecoration` in PlayerCloud (a test compares them with `server/src/decorations.js`).
  `Profilo.Anello` gained `linea` (false = decoration only) and `decorazione`.
- `Design/LegamiScheda.swift`: link pills (`LinkInfo` in PlayerCloud reads platform and handle from the address), drawn glyphs, hover card for
  YouTube, Spotify and SoundCloud. The card asks the server only when pointed at (`ServizioSociale.anteprimaLegame`) and `AnteprimeLegami`
  keeps the answers for the session. The editor preview passes `legamiVivi: false`: unsaved links are unknown to the server.
- Test switches (DEBUG): `PROVA_ANIMA_T=<s>` (frame at that time, no timer), `PROVA_ANIMA_FORZA=1` (timer even in the off-screen window),
  `PROVA_DECORAZIONE=<id|none>`, `PROVA_ANELLO=none|line|double`, `PROVA_DECORAZIONE_T=<0..1>` (light pass frozen), `PROVA_LEGAME_APERTO=<n>`
  (hover card open), `PROVA_ANTEPRIMA=lenta` (never answers), `PROVA_SENZA_BADGE=1`, `PROVA_INDIZIO=<id>`, `PROVA_SCORRI=1` (editor scrolled
  to the bottom), `PROVA_GIF=<file>` (already there: photo, banner and background).
- Not done: short MP4 banners. The server takes only the four image formats and an MP4 needs its own sniffing, duration and size rules and an
  AVPlayerLayer; it is not cheap or safe enough for this round.

## The live profile (28 Nov)

Now playing card, written status with emoji, quick note. Server part: `server/src/live.js`, `server/src/note.js`, migration
`server/migrations/2026-11-28-note.sql` (run it BEFORE deploying: the friends and activity queries name the column).
- `GET /v1/users/:handle` carries `note`, `now_playing`, `jam` (friend only, only while the owner shares listening). The app no
  longer calls `GET /v1/friends/activity` from `ServerSociale.altro()`: it needs the new server for a friend's card to show.
- `GET /v1/friends` and `GET /v1/friends/activity` carry `status` and `note` per friend.
- App: `Stato/ProfiloVivo.swift` (`Vivo` on `Profilo`, `Persona`, `AmicoInAscolto`), `Design/SchedaVivo.swift` (note bubble,
  status pill, now playing card, Listen with me / Join their jam button), `Viste/ModificaVivo.swift` (Status tab of the
  profile editor, curated emoji grid), `Viste/StrisciaNote.swift` (notes row on Friends).
- The card moves from `position_ms` plus `updated_at` and makes no request. An open friend profile follows the existing pulse
  through `Profilo.aggiorna(da:)`. The lyric line of a friend's song is read with the normal lyrics cache (nothing goes to
  Wavo's server).
- Status and note are saved one at a time (`ServizioSociale.imposta(stato:)`, `imposta(nota:)`), and only when changed: saving
  the rest of the profile never restarts the status expiry or the note's 24 hours.
- Listen with me (`JamVera.ascolta`): opens my room (or reuses the one I host), queues the friend's track right after the
  current one, skips to it, seeks to the friend's estimated position, invites the friend. The friend joins only by accepting.
  If I am a guest in a room I cannot control, it says so instead of changing someone else's music.
- Proof against a local server: `ProvaServer` step `live_profile` (13e), 18 checks.
