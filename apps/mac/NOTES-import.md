# Library import: working notes

Wiring the PlayerImport package into the Mac app. Newest state first.

## Sign in with the account (2026-11-27, late night): the only route in the sheet

carpa: "voglio che mi loggo con l'account e da lì le importo". The first screen of Import is now three rows,
Spotify, YouTube Music, Apple Music, each with Connect; files and links fold under "Use a file or a link instead".
No client IDs anywhere (`AccessoYouTube.swift` removed, the client ID fields gone; the package code stays).

- Spotify (`AccessoSpotify.swift`, PlayerImport `SpotifyWebLibrary`): the real Spotify page in a Wavo window
  (separate persistent WebKit store). Our script runs only on open.spotify.com, never on the sign-in pages: it watches
  the web player's own `pathfinder` requests (operation, headers, body) and the app repeats them from the page with
  other `uri`/`offset`/`limit`: `libraryV3` (flat, playlists, Liked Songs count, albums, artists), `fetchPlaylist`
  (50 per page, also counts with `limit 1`), `fetchLibraryTracks`. Signed in = cookie `sp_dc` in the store (name
  only). The public Web API is NOT usable with the web token: 429 "API rate limit exceeded" even on a public
  playlist (tested 27 nov). Registered apps: 5 users max since Feb 2026. Against Spotify's terms, carpa chose it.
  Proven live (no sign-in): the script learns `fetchPlaylist` on a public playlist and the page repeats it for
  another playlist at offset 25, limit 50: status 200, 25 songs. Not proven: `libraryV3`, `fetchLibraryTracks`,
  the `sp_dc` check (need carpa signed in). Operations renamed with a new version (`libraryV4`) still match.
- YouTube Music (`ImpostazioniVere.collega(musica:)`, PlayerWeb `WebPageScripts.browse`, PlayerImport
  `YouTubeMusicWebLibrary`): the same sign-in as the web player. If not signed in, the existing "Sign in to YouTube"
  window opens and Connect waits for it. Library pages are asked from the deck's page like the site does
  (`/youtubei/v1/browse`, `FEmusic_liked_playlists`, `VL<id>`, `VLLM`, with the site's `SAPISIDHASH` header);
  includes "Liked music" (count from the page header), which the Data API never gave. Disconnect only stops reading
  the library: the web player keeps its sign-in (Premium). Not proven live (needs carpa signed in).
- Apple Music (`AccessoAppleMusic.swift`): MusicKit, system permission (`NSAppleMusicUsageDescription`), library
  playlists with their songs (ISRC when the song has it). Needs MusicKit turned on for com.carpa.wavo in the Apple
  developer portal (carpa). Not proven (permission would go to Claude's terminal).
- YouTube parsing now also checked on a real answer (27 nov, signed out, public playlist of 248 songs): fixtures in
  `Fixtures/youtube-web/`. Real header reads "8.8M views • 248 tracks • 19 hours" (views skipped); the right
  continuation is the shelf's `continuationItemRenderer`, not the section list's `nextContinuationData` (suggestions).
  A row whose artist links to an artist page keeps its title as is; only channel uploads get the "Artist - Title" split.
- Cancel: "Cancel" in the sheet (or closing it) stops the wait and closes the sign-in window (task cancellation).
- Spotify signed in: cookie `sp_dc` OR a `library*` request seen (only the signed-in player asks for it).
- Raw answers of the last connection go to Application Support/Wavo/RegistroImport (max 60 per service, wiped at
  each Connect): if a first real try reads nothing, the files there show what the service answered.
- Protocol: `collega(musica:)`, `scollega(musica:)`, `collegato(_:)` with `ServizioMusica`. Captures:
  `PROVA_IMPORTA=account` (Spotify connected, YouTube waiting), `PROVA_IMPORTA=altri` (files open).
- Tests: PlayerImport 122 green (6 YouTube web, 4 Spotify web, one with a real, trimmed `fetchPlaylist` answer in
  `Fixtures/spotify_web_fetchPlaylist.json`), PlayerWeb 46 green.

## YouTube Music account (2026-11-27, night)
- Official YouTube Data API v3 + Google sign-in on the real Google page (PlayerImport `GoogleAuth`, `YouTubeLibrary`;
  app `AccessoYouTube.swift`, reusing `RitornoLocale` from `AccessoSpotify.swift`, now with a path parameter).
  Client type Desktop app, PKCE, redirect `http://127.0.0.1:<port>/` (Google accepts loopback for desktop clients,
  nothing to register). Scope `youtube.readonly` only; token in memory (1 hour, no refresh).
- Rows: `y:liked` "Liked videos" (the account's likes playlist, usually LL: YouTube Music likes land there with
  ordinary video likes; non-music videos end up missing), `y:p:<id>` every playlist of the account, with thumbnail.
  Private or removed videos are left out with a warning. Artist = uploader channel ("Artist - Topic").
- Setup for carpa: Google Cloud project "Wavo" -> enable YouTube Data API v3 -> Credentials -> OAuth client ID ->
  Desktop app -> paste client ID and secret in Import -> YouTube Music account. Consent screen: add the
  youtube.readonly scope; it is "sensitive", so until Google verifies it users see "Google hasn't verified this app"
  (carpa as test user is fine). Quota 10,000 units/day per project, 1 unit per 50 songs.
- Proven: package tests (overview with pages, items with a private video, API turned off, quota, sign-in URL and token
  exchange) with fake HTTP; sheet captures `PROVA_IMPORTA=youtube`. Not proven: a real Google sign-in (needs the client).
- Saved in UserDefaults: `youtubeClientID`, `youtubeClientSecret` (a desktop client secret is not secret by Google's own
  rules; never put it in project files).

## State (2026-11-27, evening): choose before importing

### Flow
- Sheet: source (files, link, Spotify account) -> Continue -> "Choose what to import" (every list found, all selected,
  Select all / Select none, cover or a flat sign, count on the right) -> Import N lists -> progress -> result.
- Protocol (`Servizi.swift`): `anteprimaImportazione(file:link:)`, `importa(scelte:avanzamento:)`, `collegaSpotify(clientID:)`.
  The old `importa(file:link:)` stays (reads and imports everything: harness, `provaSenzaFinestre`).
- Engine: `leggi` keeps the read (`Lettura`), `importa(scelte:)` filters BEFORE matching (`ImportBundle.selecting`),
  then the old pipeline (`scrivi`). Row ids: `f<n>` file/link collections, `s:liked`, `s:p:<id>`, `s:albums`, `s:artists`.

### Providers (honest routes only)
- Spotify data export, Apple Music library XML, CSV/M3U/text: already readable; no covers in these files.
- Spotify account (official Web API, PKCE, no secret): needs carpa's own app. Create at developer.spotify.com/dashboard,
  tick Web API, redirect URI `http://127.0.0.1/callback` (loopback, any port allowed), paste the client ID in the sheet
  (saved in UserDefaults `spotifyClientID`; token only in memory). Development Mode since 2026: owner needs Premium,
  5 users max, tracks only for playlists you own or collaborate on. Others' playlists show as rows you can't pick, with
  "add your Spotify data export". `AccessoSpotify.swift` has its own loopback receiver (PlayerCloud's only takes tickets).
- YouTube Music Takeout: playlist files list video ids only. Now they become rows (count = videos); titles are filled
  only for chosen lists: first from the library songs CSV of the same archive, then YouTube oEmbed (public, one per
  video, 4/s) or, with UserDefaults `chiaveYouTube` (YouTube Data API v3 key), `videos.list` 50 at a time.
  Private/removed videos stay untitled and count as missing. Takeout does not export "Liked music" (Google says so);
  library songs show as "Library songs" and become hearts.
- Deezer: public API, covers now carried (`picture_xl`, `cover_xl`); profile links read all public playlists.
- Tidal, Amazon, SoundCloud: no self-serve export with playlists found; CSV from the user is the route.

### Proven
- PlayerImport `swift test` 107 green (rows, selecting, artwork, Takeout id-only playlists, YouTube titles via fake
  oEmbed and Data API, Spotify overview without reading tracks). Server `npm test` 251 green.
- Real files (Spotify export + Takeout folder, inputs in the shared notes folder `importa-scelta/inputs`):
  preview 8 rows; with `PROVA_IMPORTA_TOGLI="Focus,Followed artists"` the report shows neither was matched or written;
  Night drive 4/0/1 with titles from the library and oEmbed (the fake id counted missing).
- Captures: `PROVA_IMPORTA=scelta` (+ `PROVA_IMPORTA_TUTTO=1` for the long demo list), `spotify`, real files, light/dark.

### Not proven
- Spotify connect end to end (needs carpa's client ID and Premium). Collaborator diff against a live server
  (`ServerLibreria.imposta(collaboratori:in:)` uses the tested PUT/DELETE routes).

## State (2026-11-27, afternoon)

### Wired
- `Stato/CatalogoImportazione.swift`: `ImportCatalog` adapter over `nucleo.catalogo` (plain "artist title" track search,
  ISRC lookup, `enrich` only for Deezer ids through `LinkImporter.deezer`). Also finds saved albums (direct `dz:` id, or
  search with a strict title/artist score) and followed artists (exact folded name). No app types: the scratch harness
  compiles this exact file.
- `Stato/Importazione.swift`: the engine. Reads files (off the main actor) and/or a link, runs `ImportMatcher` with
  progress ("Title, Artist"), looks up albums/artists, writes through `any ServizioLibreria`:
  playlists (matched songs only, in order; missing ones are left out and counted), likes (`imposta(preferito:)`, in
  reverse so the source order shows), saved albums, followed artists. Returns `EsitoImportazione` with per-list counts,
  up to 3 candidates per unsure song, plain English warnings. Keeps the last session for `risolvi`.
  Also only uses service types, so the harness compiles it too.
- `Stato/ImportazioneApp.swift`: glue. `Importazione.app` (weak, set by the sheet), library read at call time,
  hearts pushed into `lettore.preferiti` before writing (otherwise `Scaffale.allineaPreferiti` would unlike them),
  `Scaffale.comune.cambiata(app)` after an import or a choice (library pages and rail reread). Two engines: `comune`
  (record on disk) and `diProva` (demo library, record in memory). DEBUG: `PROVA_IMPORTA_RESOCONTO=<path>` writes a JSON
  report; `Importazione.provaSenzaFinestre(file:)`.
- `ImpostazioniVere.importa/risolvi`: forward to the engine; only the fake `PROVA_IMPORTA` link goes to the demo.
- `Viste/FoglioImporta.swift`: no visual change. Registers the app on appear, cancels the import on disappear,
  `PROVA_IMPORTA_DA=<file>[:<file>]` makes the `PROVA_IMPORTA` states run on real files.

### Rules
- No duplicates: a song already in the target playlist (same key, ISRC or catalogue ref) is skipped; same for likes,
  saved albums, followed artists.
- Playlist reuse: only if a previous import of the same source (origin + source URL + folded name, per library and
  account) created it, it still exists, is mine and has the same title. A hand-made playlist with the same name is never
  reused. Record: `~/Library/Application Support/Wavo/Importazioni.json`.
- An unsure song whose candidate is already in the playlist (chosen in a previous import) counts as found.
- `risolvi`: adds the chosen song, then `sposta` right after the nearest earlier song of the source that is in the
  playlist (`nil` = top). Likes: just the heart.
- Cancel: closing the sheet cancels the task; the matcher run is cancelled through `withTaskCancellationHandler`;
  writes check for cancellation between steps.

### Proven (headless, real public catalogue)
- Harness: `scratchpad/import-app/harness` (SwiftPM, links the three app files above plus `Servizi.swift`, fake library
  that does not dedupe on its own). Inputs in `scratchpad/import-app/inputs`.
  - First pass, 5 files, 28 songs + 2 albums + 2 artists, 5.4 s: Road trip 8/0/0, Focus 3/0/0, Sunday morning 2/1/0,
    Night drive 4/0/0, Kitchen radio 5/1/1, Liked songs 3/0/0, Saved albums 2/0/0, Followed artists 2/0/0
    (found/unsure/missing).
  - Resolve: "Clocks" (title-only, middle of the list) landed at position 3, between Karma Police and Superstition.
  - Second pass on the same files: library unchanged; resolved songs count as found.
  - Cancel right after matching starts: stopped, library unchanged.
  - Deezer playlist link (100 songs): 100/0/0 in 12.5 s. Spotify public playlist link: 97/2/1 plus the 100-songs warning.
  - Deezer ids without ISRC or duration (3-row CSV): all 3 at score 1.000 with `isrc:` keys, so `enrich` runs.
- App off-screen captures (`SCATTO`, real files via `PROVA_IMPORTA_DA`): choice, progress, result with review.
  Same numbers as the harness for those 3 files. With `YourLibrary.json`: the rail reread (imported playlist on top)
  and the player knew the 3 new hearts (`PROVA_IMPORTA_RESOCONTO`). Old `PROVA_IMPORTA=esito` (fake link) still shows
  the demo result.

### Wired, not run
- `provaSenzaFinestre` (needs the `Avvio` line), cancel on sheet close (code path only), the on-disk record, anything
  against the real server library.

### Left
- One line in `Avvio.swift` to reach `provaSenzaFinestre` (see report). Cleaner still: set `Importazione.app` in
  `AppModel.init` instead of from the sheet.
- Stale comments outside my files: `AppModel.init` and the `ImpostazioniVere` class doc still say the import is the demo.
- Matcher limits (package, not here): artist spelled with symbols ("Ke$ha" vs "Kesha") is missed; compilations can win
  an ISRC lookup (Take Five came back on "100 ans de jazz", same recording).
- Albums/artists use the 3-request catalogue search; a big saved-albums list is slow (about 2 minutes per 300).
- The sheet headline sums every list ("11 songs found" counts albums and artists): needs a list kind in
  `EsitoImportazione` (Servizi.swift, not mine).
- `PROVA_IMPORTA_DA` and `PROVA_IMPORTA_RESOCONTO` are not yet listed in the `Prova` doc in ServiziProvaSociale.swift.
- `risolvi` cannot report errors (the protocol does not throw): a failed write leaves the song out silently.

## Log
- Session start. Read PlayerImport public API and the app services.
- Engine, adapter, glue written; app builds clean (no warnings in these files).
- Harness runs; added "already chosen" handling, singular wording of package warnings, demo engine with memory record.
- Captures done; link tests done.
