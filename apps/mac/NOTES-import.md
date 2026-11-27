# Library import: working notes

Wiring the PlayerImport package into the Mac app. Newest state first.

## State (2026-11-27)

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
