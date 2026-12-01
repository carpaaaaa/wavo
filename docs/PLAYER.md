# Player rules

How the player behaves, written so that a new client can be built from this file, `docs/API.md`, `spec/` and the
shared fixtures in `spec/fixtures/`, without reading the Mac code. Every section names the Swift files it comes from.
Constants are exact. Where the code is ambiguous or two places disagree, the section says so under "Unclear".

The Mac app keeps the player state in `apps/mac/Sources/App/Stato/` (paths below are relative to that folder unless
they start with `Packages/`). Functions that are covered by fixtures say which file.

## 1. Track identity

Sources: `Packages/PlayerModels/Sources/PlayerModels/Matching.swift`, `Track.swift`,
`Packages/PlayerCore/Sources/PlayerCore/Discovery/SongIdentity.swift`.

- **Track key** (`TrackKey.best`): `isrc:<CODE>` when an ISRC of 12 or more characters is known (uppercased, only
  letters and digits kept); otherwise the catalogue key `<prefix>:<id>` (`dz:`, `it:`, `au:`, `ia:`, `yt:`, `file:`);
  otherwise `h:<hex>` where hex is FNV-1a 64 bit (offset `0xcbf29ce484222325`, prime `0x100000001b3`) over the UTF-8
  of `key(artist) + "|" + key(title) + "|" + seconds`, with `seconds = (durationMs / 1000) / 2 * 2` in integer
  division (0 when unknown), printed in lowercase hex without leading zeros. Fixture: `track-keys.json`.
- **Normalisation** (`Normalize`): `fold` replaces `$`, `!`, `@` by `s`, `i`, `a` when they sit between two letters
  ("Ke$ha", "P!nk"), then folds diacritics, case and width, keeps only Unicode alphanumerics and lowercases.
  `cleanTitle` removes harmless tails (bracketed `feat/ft/featuring/with/remaster(ed)/mono/stereo/deluxe/bonus/
  explicit/clean/album version/single version/original mix/radio edit`, ` - ` tails with the same words except
  feat, ft, featuring, with, explicit and clean, and a trailing `feat. ...`, `ft. ...` or `featuring ...`). Title
  similarity in the matcher uses the tokens of `cleanTitle`. `key = fold(cleanTitle(s))`. `tokens` splits the folded text on
  anything that is not a letter or digit. `versionFlags` are the version words present as whole tokens:
  live, acoustic, remix, instrumental, karaoke, demo, cover, sped up, slowed, reprise, edit, extended, unplugged.
  `firstArtist` cuts at `, & + ; / x feat. ft. featuring with and e`. Fixture: `normalize.json` (87 strings).
- **Same recording** (`TrackMatcher`): equal ISRC (12+ chars, case insensitive) scores 1. Otherwise
  `0.45 * title + 0.35 * artist + 0.20 * duration`, where title and artist are token similarities (shared tokens over
  the union; 1 when the tokens joined are equal), artist is the max of the full line and `0.95 *` the first artist,
  duration is 1 within 2 s, falling linearly to 0 at 10 s, 0.5 when either side is unknown or zero. Plus 0.05 (capped
  at 1) for the same album key. Times 0.6 when the version flags differ. Capped at 0.5 when title < 0.5 or
  artist < 0.34. Verdict: `same` at 0.85 or more, `maybe` at 0.65 or more, else `different`. Different ISRCs do not
  lower the score. Fixture: `matcher.json`.
- **Same song** (`SongIdentity`): `fold(baseTitle(title)) + "|" + fold(firstArtist(primary artist))`, where
  `baseTitle` is `cleanTitle` then cut at the first ` (`, ` [`, ` - ` or the spaced en and em dash, only if that marker
  is not at position 0. A title that folds to nothing uses `track.key` instead. This is the identity behind every
  "never repeat" rule below. `artistKey = fold(firstArtist(primary artist))`. Fixture: `song-identity.json`.

## 2. Queue

Source: `Lettore.swift`.

- The queue is an ordered list of tracks plus the current track. The position of the current track is
  `firstIndex(of: current)` using full `Track` equality, so a track that appears twice resolves to its first copy
  (next and previous then behave as if playing the first one). This is how the code works, not a design choice that
  the code states.
- **Play a track with a list**: the list becomes the queue (just the track when the list is empty), the shuffle
  memory is dropped, any pending autoplay request is cancelled, the autoplay marks are cleared, the list is shuffled if
  shuffle is on, and the track starts.
- **Next (pressed)**: the following track; at the end of the queue: with repeat all, the first track; with autoplay
  active (section 4), nothing starts now, the player waits for new tracks and asks for them at once; otherwise the
  first track (wrap around). Repeat one does not apply to a pressed next.
- **Track ended by itself**: repeat one replays it; else the following track; at the end: repeat all goes to the first
  track, autoplay waits for new tracks, otherwise playback stops.
- **Previous**: if the position is past 3 s, seek to 0. Else the track before; at the first track with autoplay
  active, seek to 0; at the first track without autoplay, wrap to the last track.
- **Play next** inserts after the current track (plays at once when there is no current track). **Add to queue**
  appends (plays at once when there is no current track). **Remove** one upcoming track records its song identity as
  "removed by hand" (never suggested again this session); removing the very next track also clears the prepared track.
  **Clear upcoming** removes everything after the current track and records all of them as removed. **Move** reorders
  upcoming tracks. **Jump to** plays a track already in the queue.
- **Prepared next track**: the next track (as an automatic end would choose it) is resolved in advance and handed to
  the engine that is playing now, so the change has no wait or can crossfade. If it resolves to the other engine,
  nothing is prepared and the engines switch when the current track ends. Never in a jam.
- **Repeat** cycles off, all, one. Turning repeat on cancels any pending autoplay request; turning it off asks for
  more if needed.

## 3. Shuffle

Sources: `Lettore.swift` (`mescola`), `Scaffale.swift` (`suona(_:casuale:in:)`).

- On: the current queue is remembered as the original order, then everything after the current track is shuffled
  with the system random generator (the current and earlier tracks stay). Off: the remembered original order is put
  back as the whole queue.
- Autoplay arrivals are appended to both the queue and the remembered order; a failing autoplay track is removed from
  both. Tracks added with play next or add to queue, and removals by hand, change only the shuffled queue: turning
  shuffle off brings back removed tracks and drops tracks added while shuffled. Documented as the code behaves.
- The shuffle buttons on album, playlist, artist and genre pages shuffle the list first and then switch shuffle on, so
  the remembered "original" order is already shuffled: turning shuffle off does not restore the page order.
- Shuffle is random by design; there is no fixture for it.

## 4. Autoplay (queue that never ends)

Sources: `Lettore.swift`, `AppModel.swift` (`trovaAltri`), `Packages/PlayerCore/Sources/PlayerCore/Discovery/Discovery.swift`.

- **Active** when the setting is on (stored as `continuaConSimili`, default true), not in a jam, repeat is off, and a
  provider is set. Shown in the queue panel as "Autoplay on/off"; arrived tracks sit under an "Autoplay" heading.
- **When to ask**: at every track start, when autoplay is switched on, when repeat is switched off and when leaving a
  jam, if fewer than 4 tracks remain after the current one and no request is running. Also at once when next is
  pressed at the end of the queue or the last track ends (the player is then "waiting").
- **What is asked**: 10 tracks, continuing from the last track of the queue (or the current one), so the radio drifts
  slowly. Songs to avoid: every song started in this session (kept until the app quits), every song in the queue, every
  song removed by hand, and the songs of the last 150 history entries (section 8). Recent artists: the last 6 of the
  last 12 started tracks' artist keys, plus the artist keys of the last 2 queue tracks. Taste: the top 6 artists of
  `Taste.topArtists` over the listening history only (no hearts, follows or albums here).
- **On arrival**: tracks whose song identity is already started, queued or removed (or repeated within the batch) are
  dropped; the rest are appended and marked as autoplay; the next track is prepared; if the player was waiting, it
  plays the next track. If autoplay stopped being active meanwhile (jam, repeat, switch), nothing is added. An answer
  from an older request (a new queue or a cancel happened since) is ignored.
- **When the catalogue fails**: discovery never throws; it returns fewer tracks or none. With none, nothing is added
  and a waiting player stops at the end of the queue. A request that has not answered after 25 s is abandoned (a
  waiting player stops waiting); the next track start or the next press of next asks again.
- **Unplayable autoplay track** (no source has it, outside a jam): it is removed from the queue and the player moves to
  the next one; if it was the last, the player waits and asks for more.

### Discovery rules (`Discovery.more`)

Fixture: `discovery.json` (with the exact sequence of catalogue requests).

1. Count 0 returns nothing. A budget of 18 catalogue requests per call. The seed song is added to the songs to avoid.
2. The seed artist id: its own id when it has the catalogue prefix (`dz:`), else a search (limit 5) for its first
   artist name, accepted only on an exact folded name match (a homonym is worse than nothing); ids found or not found
   are remembered for the actor's life.
3. Main pool: the artist radio (40 tracks), then up to 4 related artists (shuffled), 4 top tracks each (top asks for 10).
4. Taste: up to 2 taste artists (shuffled), skipping the seed artist, 20 radio tracks each. Woven in: one taste track
   after every 4 main tracks, leftovers at the end.
5. Selection over the pool in order, in passes: at most 1 track per artist and no recent artists; then 2 per artist,
   no recent artists; then 2 per artist with recent artists allowed; then 3 per artist. A song to avoid, or one already
   picked, never passes.
6. Not enough: add 5 top tracks of up to 3 related artists of up to 3 related artists of the seed (both shuffled) and
   select again. Still not enough: add the charts (shuffled) and select again.
7. Spread: walk the result and, when a track has the same artist as the one before, swap it with the next track by
   another artist (only for results of 3 or more).
8. Catalogue answers are cached for 1 hour per answer (related, top, radio, charts). Failed answers are not cached.

Other discovery calls used by the Home: `becauseYouListen` (budget 10; up to 8 related artists, never the artist
itself, 3 top tracks each, same selection and spread), `mix` (budget 8; radio of the first 4 taste artists, 12 each,
one from each list in turn), `similarArtists` (budget 8; related artists of the first 4, one from each list in turn,
skipping ids and folded names in `excluding`). The catalogue is Deezer first and iTunes second (`CatalogRouter`:
ids with a prefix go only to their owner; otherwise the second is asked when the first throws).

### Home recommendations (`Scoperta.swift`)

A Home built less than 10 minutes ago with fewer than 3 new history entries is kept. Sections and their order keys:
Recently played (0, last 20 distinct songs), Popular right now (10 for a listener with no history, else 100; 16
chart tracks), Picked for you (20; `mix`, 16), Because you listen to the first and second taste artists (30 and 60;
12 each), Your most played (40; only when at least 4 songs were played 2 or more times; 20), Artists you might like (50;
12, excluding followed artists and the taste artists), Trending in each of the top 3 genres (70, 80, 90; 16), the
first genre's albums (105), Popular albums (110), Popular playlists (120), Browse by genre (200). Songs already in the
last 150 history entries or liked are avoided. Taste uses up to 8 artists (plays, hearts, follows, saved albums).
Genres come from the history (section 8) or default to Pop 132, Rap/Hip Hop 116, Rock 152.

## 5. Taste

Source: `Packages/PlayerCore/Sources/PlayerCore/Discovery/Taste.swift`. Fixture: `taste.json`.

- `topArtists`: each play weighs `0.5 ^ (days / 21)` (half life 21 days; future dates count as 0 days), each liked
  track 2, each followed artist 3, each saved album 1.5. Artists are grouped by `fold(firstArtist(name))`; the first
  reference with an id replaces one without. Empty keys are skipped. Sorted by weight descending, then name ascending.
- `topGenres`: each item adds its weight to each of its genres (id 0 ignored); sorted by weight, then id.

## 6. Sources and engines

Sources: `Lettore.swift` (`accendi`, `avvia`), `Nucleo.swift`,
`Packages/PlayerCore/Sources/PlayerCore/Sources/SourceResolver.swift`, `PreviewSource.swift`, `PlaybackSource.swift`,
`Packages/PlayerWeb/Sources/PlayerWeb/YouTubeMusicSource.swift`, `WebResolutionCache.swift`. See also the source table
in `docs/ARCHITECTURE.md`.

- **Order**: web player (`youtube`), Audius, Internet Archive, Preview. The listener can reorder and switch sources off
  (saved as `SourceResolver.Settings` JSON `{order, disabled}`); preview only sources always go last whatever the order.
- **Time limits**: 6 s per source, 15 s for the web player (it may have to open the site first). A slow source never
  blocks the others.
- **Memory** (file `sources-memory.json`): who answered for a track key is remembered 30 days and tried first next
  time (with its stored reference, so no search), unless it is preview only or now disabled. "Not found" is remembered
  6 hours per source; a timeout or error 2 minutes, in memory only. At most 5000 entries. Concurrent requests for the
  same key share one resolution.
- **A source accepts a candidate only with verdict `same`** (section 1). The web source searches with
  `cleanTitle(title) + " " + firstArtist(primary artist)`, picks the highest scoring `same` row (audio track rows win a
  tie by 0.001), and caches the video per track key (`youtube-resolutions.json`: found 180 days, not found 7 days, at
  most 5000). Searches are throttled to 2 per second; after an error it waits 1, 2, 4 s and so on up to 60 s, and a
  wait longer than 3 s fails at once.
- **Engine choice**: a playable whose source id is `youtube` plays on the web engine (hidden web views of the official
  player); anything else plays on the file engine. Starting on one engine stops the other.
- **Failures**: no source has it: "Can't find this song" (or the autoplay rule in section 4). Web player blocked:
  "This song needs a YouTube sign-in" or "This song can't be played here"; failed: "Can't start this song". File engine
  error while playing: "Can't play this song", the source memory for the track is forgotten, and after 1.5 s the player
  moves on as if the track had ended (not in a jam). A prepared web track that the site refuses is removed from the
  queue and the following one is prepared.
- **Presence on the web player** (`Packages/PlayerWeb/Sources/PlayerWeb/WebPresence.swift`, `WebPageScripts.presence`):
  the hidden page never sees a key or the mouse, and the site sends its own idle time (`window._lact`, the time of the
  last input in milliseconds since 1970) with every track it asks for. Measured on 28 November 2026: under 35 minutes
  nothing happens; from 35 to 40 minutes the site schedules a "Video paused. Continue watching?" pause in the middle of
  the track, when 40 minutes are reached; from 40 minutes it pauses the track right after it starts (measured on tracks
  loaded and started on a deck; prepared and crossfaded transitions were not measured). So the client
  writes the person's real idle time into the page (`_lact = now - idle`) in the same script as every load and play,
  and every 10 s while a deck plays; never backwards, never before the page has set `_lact` itself, and not at all
  when the idle time is unknown. On macOS the idle time is the session's time since the last input event. A person
  really away for 40 minutes still gets the site's pause, which the player shows as paused.

## 7. Preview fallback and "Find full version"

Sources: `PreviewSource.swift`, `Lettore.swift` (`cercaVersioni`, `suonaVersione`, `testoSenzaTempiSeAnteprima`),
`YouTubeMusicSource.swift` (`versions`, `rankVersions`, `choose`), `Viste/LettoreBarra.swift`.

- The preview source uses the preview URL the track carries unless it expires within 60 s (`exp=<unix seconds>` in
  the URL, 9 to 11 digits); otherwise it re-reads the track from the catalogue, and last searches the catalogue
  (limit 8, only results with a preview, verdict `same`). It returns `isPreview = true`, `durationMs = 30000`.
- While a preview plays: the notice is "Preview only"; timed lyrics are turned into plain text (each line's words
  joined by spaces, lines joined by newlines), because a 30 s excerpt has no known position in the song; the real
  duration check for lyrics (section 9) is skipped.
- **Find full version** is offered when only a preview plays, outside a jam, and there is no notice other than
  "Preview only". It lists up to 8 versions from the site: searches with the normal query and the clean title, each
  with the songs filter and without, and keeps rows whose title tokens cover at least 80% of the wanted clean title
  tokens and that contain every token of the wanted first artist (in the title or the uploader); rows longer than
  1.6 times or shorter than 0.6 times the known duration are dropped. Order: official rows first, then by penalty
  (version marks the wanted title does not have: instrumental, karaoke, cover, mashup, loop, hour, hours cost 3;
  remix, live, acoustic, demo, unplugged, reprise, edit, extended, lyrics cost 2; slowed, reverb, nightcore, sped, 8d,
  bass, boosted and the other version words cost 1), then search order.
- Choosing a version stores it as the web source's answer for that track key, forgets the resolver memory, and
  restarts the track. If 15 s later the same track shows a notice other than "Preview only", the choice is forgotten.

## 8. Listens and local history

Sources: `Lettore.swift` (`inizia`), `Cronologia.swift`, `AppModel.swift` (`haSuonato`).

- **A listen counts** when, checking every 5 s for at most 60 checks (5 minutes), the same track is still current and
  the position is at least `min(30, max(10, 0.5 * duration))` seconds. Duration is the engine's when known, else the
  catalogue's, else 0 (threshold 10 s). It counts once per start. Position based: paused time does not count, a seek
  forward does. Note that "started" (used for autoplay avoidance) is recorded at once, "listened" only at the threshold.
- **History** is local only, never sent to the server, one file per account: `Cronologia-<key>.json` and
  `Conteggi-<key>.json` where key is `account-<id with only letters, digits and ->` or `locale` before sign-in;
  `Generi.json` is shared. Dates are seconds since 1970. Off screen and in tests it stays in memory.
- A listen of the same track key within 60 s of the newest entry is ignored (jam realignment, repeat). The history
  keeps the newest 600 entries. Play counts are per song identity, forever, up to 2000 songs; above that, the least
  played (then oldest) are dropped, 100 more than the excess.
- Writes are debounced by 2 s. A file that cannot be decoded is moved aside to `.bak`, never deleted.
- Derived values: recent songs = identities of the newest 150 entries (autoplay and Home avoid them); last N distinct
  songs; most played = count 2 or more, by count then last play; top genres = newest 300 entries, each weighted
  `0.5 ^ (days / 21)`, with the album's genres (asked once per album and remembered, empty included).

## 9. Lyrics

Sources: `Lettore.swift` (`cercaTesto`, `controllaDurataTesto`), `Nucleo.swift` (`righe`),
`Packages/PlayerCore/Sources/PlayerCore/Lyrics/*.swift`, `Viste/VistaTesto.swift`.

### Which lyrics

- Providers in order: lrclib, then a TTML service. A provider is asked only if the previous ones gave no real word
  timing. Best answer: the first with real word timing, then the first with timed lines, then plain text, then
  instrumental, then none. Fixture: `lyrics-service.json`.
- lrclib: the exact request (`/api/get` with title, artist, album when not empty, duration rounded to whole seconds)
  and the wide searches (`/api/search` with the clean title and the artist, plus the first artist alone when it
  differs) run together. Candidates are search results with synced lyrics whose `key` title matches, whose artist
  matches loosely (equal, either contains the other, or contains the first artist) and whose duration is within 4 s.
  If the exact answer is missing or has no synced lyrics (and is not instrumental), the candidate with the closest
  duration replaces it (the first candidate when the duration is unknown). Then `LRCVersions.choose`: a record with a
  word file (`lyricsfile`) is used first (the exact one, then the others by closeness of duration; it must be within
  2 s when both durations are known) unless the broken version check would replace it; otherwise the broken version
  check on the line version. A version is replaced only when it has 3 or more defects (lines needing less than
  0.08 s per syllable with 4+ syllables, plus lines that 2 other agreeing syncs place more than 1 s away) and another
  family of the same edition (shift within 2 s) has at most a third as many; the replacement is moved by the median
  shift so the text stays where the original was. A status other than 200 or 404 on the exact request, or every search
  failing, turns an empty result into "unavailable" instead of "not found". Fixture: `lyrics-choice.json`.
- **Chosen by the real playback duration**: the first request uses the catalogue duration. As soon as the source gives
  a duration (`Playable.durationMs`), and again when the engine knows it (after load on the web engine, 1.5 s after
  load on the file engine, 1.5 s after an automatic transition), if it differs by more than 1.5 s from the duration the
  current lyrics were chosen for, the lyrics are requested again with the real duration. Previews never do this. If
  the new request returns no timed lines while some are shown, the old ones stay. The duration is part of the cache
  key, so this is a separate cache entry. `lyrics-choice.json` shows the same search answers giving four different
  outcomes for durations 200, 214, 229 and 260.
- Cache (one file per cache key, schema 1): real word timing never expires; estimated words 30 days; none 7 days;
  any answer given while a provider was unavailable 1 day. An expired answer is still given when there is nothing
  newer. If the new answer is empty and a provider was unavailable, the previous answer (even expired) is returned and
  nothing is stored; if a provider was unavailable and the previous answer ranks better, the previous one is kept. The
  in memory copy is emptied when it passes 200 answers. Cache key: `key(artist)|key(title)|rounded duration` with lrclib's own
  `key` (no width folding, no stage name letters), duration rounded half away from zero, 0 when unknown.

### Parsing and estimated word times

Fixtures: `lyrics-lrc.json`, `lyrics-lyricsfile.json`, `lyrics-ttml.json`.

- LRC: one or more `[mm:ss]`, `[mm:ss.xx]`, `[mm:ss.xxx]` or `[mm:ss:xx]` stamps per line; tags like `[ar:...]` are
  not stamps. Word stamps `<mm:ss.xx>`. A blank timed line closes the phrase before it (`closed`). Word timing is real
  only when every line has word stamps.
- Estimated words: weight of a word = vowel groups (Latin vowels with common accents, y included), at least 1, or
  letters / 2.5 when there are no vowels, plus 0.35 after final punctuation `, ; : . ! ? …`. Natural length =
  weight * 0.27 + 0.2 s, stretched up to 1.4 times but never past the time to the next line minus 0.12 s; with a known
  local pace (the 30th percentile of seconds per syllable over the 3 lines before and after with weight 2 or more,
  or the whole song when fewer than 3, clamped to 0.11 to 0.45) it is also capped at `weight * pace * 1.05 + 0.1`.
  The time is split by weight; the last word weighs 1.3 times.
- The lrclib word file and TTML give real word times; TTML also gives syllables, voices (`v1`, `v2` alternating per
  person in declaration order, `group`), background vocals and stanza boundaries.

### Timing on screen

- Lyrics time = position + user offset - output latency (`Lettore.posizioneTesto`). The current line is the last
  one with `start - 0.12 <= time`. A word fills linearly from its start to its end (fully lit once started when its end
  is not after its start). The Mac view does not use syllables, pauses or `LyricsClock`.
- User offset: buttons move it by 100 ms ("Lyrics earlier" positive, "Lyrics later" negative), the label resets it to 0;
  the player clamps it to plus or minus 10 000 ms. It is saved per track key in `lyrics-offsets.json` (where the store
  clamps to plus or minus 60 000 ms and removes zero).
- Output latency: the system default output's device latency + safety offset + stream latency, in frames over the
  nominal sample rate, plus the web equaliser tap's latency when the tap is active. Read once at each track start.
- Tapping a line seeks to `line start - user offset + latency`, so the line is heard when it lights up.

In the package but not used by the Mac app: `LyricsClock` (state with line, word, syllable aware progress and the next
change time), `Lyrics.rows` (pauses longer than 3.2 s shown as rows), `Lyrics.stanzas`, `DurationOffset.guess` (a
proposed offset from a duration difference between 1.5 and 30 s). Fixture: `lyrics-timing.json`.

## 10. Crossfade, gapless and fades

Sources: `Packages/PlayerWeb/Sources/PlayerWeb/WebEngine.swift`, `FadeCurve.swift`,
`Packages/PlayerAudio/Sources/PlayerAudio/TransitionPlanner.swift`, `AudioEngine.swift`, `Deck.swift`,
`Packages/PlayerAudio/Sources/PlayerDSP/Fades.swift`, `AppModel.swift`.

Mac settings (Sound page): crossfade 0 to 12 s, default 6 s; "same album without pauses" (smart crossfade) on by
default. Zero means really off: the next track starts when the current one ends.

| | Web engine | File engine |
|---|---|---|
| Decks | 2 web views; the idle one loads the next track paused | 2 decks with scheduled start |
| Ask the app for the next track | remaining <= 12 + crossfade + 10 s | remaining <= max(30, crossfade + 10) s |
| Load the next track | remaining <= 12 s + effective crossfade; Windows also once the current track has played 4 s (`EarlyPrepareAfter`) | as soon as it is prepared |
| No crossfade when | crossfade 0; smart on and both have the same album id (no check for an empty id); current duration < 2 * crossfade + 1 | crossfade 0; smart on and same non empty album id |
| Length of the crossfade | starts when remaining <= crossfade and > 0.3 s, lasts the remaining time | at most half of each track; shortened to start no earlier than now + 0.45 s; under 20 ms becomes gapless |
| Curve | equal power on gain: `g = sqrt(from^2 * (1 - w) + to^2 * w)`, `w = sin^2(p * pi / 2)` | `sin(t * pi / 2)` in, `cos(t * pi / 2)` out (float32) |
| Gapless | the next track plays when the current ends; if not loaded yet, it starts as soon as it is | the next deck starts at the exact host time of the end |
| Pressed next, previous or jump (the Mac app calls `load`) | the prepared deck is stopped and dropped, the active deck loads the new video: no fade. Windows: next uses the prepared deck when it holds that track already loaded and paused (`TrySkipToPrepared`), so it plays at once | the new track loads on the other deck while the playing one fades out in 0.15 s; the prepared track is dropped |
| Other | a seek during a crossfade ends it; a paused crossfade waits; old deck stopped at fade + 0.6 s | optional silence trim (not used by the Mac app); 10 ms anti click ramps on start, pause and seek; non manual switch fades 0.012 s |

In a crossfade each file deck's limiter keeps its share of the ceiling, `g / (g + g_other)` (`FadeEnvelope.overlapShare`),
so the sum never clips. Fixture: `fades.json` (file engine curves, envelopes and `TransitionPlanner.plan`).

A gapless web transition announces the transition before the end of the old track (both clients since 1 December
2026): the other order made the app start the next track again from the top, over the one that had just started.

Windows only, measured on 1 December 2026 with `tools/Diag --app --fluidita`:

- **Stalls** (`WebDeck` guard, every 0.5 s while a deck should play): position frozen in loading or buffering within
  5 s of the end for 2.5 s ends the track as if the page had said so (the page sometimes never sends `ended` at the end
  of the file, and the next track never started); frozen for 8 s anywhere else asks the page for the same video again
  from that position, once per load, without a new load (whoever waits for it keeps waiting).
- **Play or pause while a track is still being found and loaded** applies to that track, not to the one before (which
  may still be playing): the button shows the intent, a pause makes the track arrive paused (`Carica(parte: false)`),
  and a second press within 600 ms of the start is ignored (the second click of a double click). Pressing play again on
  the track that is still loading only replaces the queue.
- **Hovering a track row for 250 ms** resolves it in the background (once per track), so a click skips the search.

## 11. Loudness

Sources: `AppModel.swift`, `Packages/PlayerAudio/Sources/PlayerDSP/Normalization.swift`, `Loudness.swift`,
`AudioEngine.swift`, `Packages/PlayerWeb/Sources/PlayerWeb/WebEngine.swift`, `WebDeck.swift`, `Resources/sound.js`.

Targets (Sound page "Volume"): Off, Quiet -19 LUFS, Normal -14 LUFS (default), Loud -11 LUFS.

| | Web engine | File engine |
|---|---|---|
| Measured loudness | what the page declares: `LUFS = -14 + loudnessDb` | stored analysis, else the source's `loudnessLUFS`; analysis runs on local files only (policy `localFiles`) |
| Gain | `clamp(target - measured, -24, +12)` dB | `NormalizationGain.gainDB` (below) |
| Applied as | the element volume (`fade * output * min(1, 10^(gain/20))`): it can only lower, never raise | a gain stage before the equaliser and limiter, gliding 5 s when found mid track, 0.5 s on a setting change |
| No measurement | no gain | no gain |

`NormalizationGain.gainDB`: `gain = target - measured`; a positive gain is capped so that true peak + gain stays at or
below -1 dBTP (true peak assumed 0 when unknown, so no boost), except for Loud with the limiter on; then clamped to
[-30, +20] dB; 0 when off or the measurement is not finite. Album mode exists in the engine but the Mac app leaves it
off. Limiter: ceiling -1 dBFS, look ahead 5 ms, release 100 ms. Fixtures: `normalization.json`.

Measurement is ITU-R BS.1770-4: K weighting (shelf 1681.97 Hz, +4.0 dB; high pass 38.14 Hz, both from the analog
prototypes so they work at any rate), 400 ms blocks every 100 ms, absolute gate -70 LUFS, relative gate -10 LU,
histogram of 0.1 LU, a mono file counts as two equal channels, true peak by 4 times oversampling. Fixture:
`loudness.json`.

## 12. Equaliser and per device memory

Sources: `Packages/PlayerAudio/Sources/PlayerDSP/EQModel.swift`, `Biquad.swift`, `GraphicEQ.swift`,
`PlayerAudio/AudioEngine.swift`, `PlayerAudio/EngineTypes.swift`, `Viste/VistaSuono.swift`, `AppModel.swift`.

- Ten bands at 31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000 Hz; first a low shelf and last a high shelf
  (Q 0.7071), the rest peaking (Q 1.414); RBJ cookbook coefficients. A band above 0.45 times the sample rate is off.
  Gains are clamped to plus or minus 12 dB (the Mac sliders also round to 0.5 dB). The automatic preamp lowers the
  gain by the peak of the whole curve above 0 dB; the effective preamp is the lower of the manual and the automatic
  one. Changes glide over about 20 ms. Presets: `spec/eq-presets.json`. Fixture: `eq.json`.
- Mac defaults: equaliser on, flat; web equaliser (system audio tap on the web player, macOS only) off and the only
  sound setting saved (`eqWeb`). The other Sound page values are not saved and reset at launch.
- **Per device memory** (file engine, setting "Remember for each output", default on): the device key is the chosen
  output's UID, else the system default output's UID. When the equaliser changes, its curve is stored for the current
  key. When the setting is switched on, the current curve is stored for the current key. When the output changes, a
  stored curve for the new key is applied if it differs; with none stored, the current curve is stored for it. If the
  chosen output disappears, the system default is used.

Unclear: the Mac app rebuilds the engine settings from the Sound page on every change with an empty device map, and
the engine replaces its settings wholesale, so remembered curves last only until the next settings change; nothing
saves them to disk, and a curve applied on an output change is not shown on the sliders. Whether that is intended is
not stated in the code.

## 13. Jam (client side)

Sources: `JamVera.swift`, `Lettore.swift` (`Stanza`, `allinea`), `Packages/PlayerCloud/Sources/PlayerCloud/Jam/`
(`JamClient.expectedPosition`, `JamClock.swift`). Protocol and server timeline: `docs/API.md`.

- In a room the room owns the queue and the clock. Player commands go to the room: play (from the local position, or
  0 without a track), pause, seek (clamped to the track), next, previous (past 3 s it seeks to 0 instead), "play now"
  (add after the current item, then skip to it if something is playing, else play), add (next or at the end). Refused
  commands show a sentence (`TestiJam`).
- The client aligns every second and on every room state: it takes the expected item and position
  (`JamClient.expectedPosition`: the server position plus the time elapsed since, using the measured clock offset).
  No item: pause if playing. A different item: start it, jumping to the expected position once loaded when that is
  past 1 s; if the room is paused, pause 2 s later. Same item: do nothing while loading; if the room plays and the
  local position is more than 1.5 s away, seek; then match play or pause.
- In a room: no autoplay, no prepared next track, a track end does nothing locally (the next state decides), failing
  tracks are not skipped locally, "Find full version" is hidden. `SyncAdvice` in PlayerCloud (40 ms tolerance, up to
  4% speed nudges, seek past 1.5 s) is not used by the Mac app, which only seeks.

## 14. System controls

Source: `RiproduzioneDiSistema.swift`. Play and pause act only when they change the state; toggle, next, previous
(with the 3 s rule) and seek map to the player commands. The system shows title, artist line, album, the engine
duration (or the catalogue one) and the artwork, downloaded after the first update.

## 15. Presence and pulse

Sources: `Server.swift`, `Packages/PlayerCloud/Sources/PlayerCloud/Presence/PresenceReporter.swift`,
`server/src/cadence.js`, `docs/API.md`.

- The player reports (track, position, duration, playing and not loading) at each start, toggle, seek and notice. The
  reporter calls `PUT /v1/me/presence` at once when something really changes (another track, play or pause, another
  context, a jump of more than 3 s from where playback would be), then every heartbeat while playing, once on pause,
  never twice within 5 s; on errors it retries after 5 s doubling up to 60 s.
- The heartbeat starts at 30 s and is replaced by `presence_seconds` from `GET /v1/me/pulse` (server default 300 s,
  bounded 30 to 600). The pulse itself runs right after sign-in, then every `pulse_seconds` (default 120 s, bounded 20
  to 900), only while the app is frontmost and someone used keyboard or mouse in the last 10 minutes; on coming back to
  the app it runs at once, at most once per minute. The server values are authoritative: read them, do not hard code.

Unclear: `docs/API.md` (Listening activity) still says clients call `PUT` "about every 30 seconds" and that the server
credits at most 90 seconds per call, while `server/src/cadence.js` credits up to `presence_seconds + 60` seconds and
defaults to 300 s. `docs/API.md` also has no entry for `GET /v1/me/pulse`. The code in `cadence.js` is what runs.

## 16. Not used by the Mac app

`PlaybackQueue` in PlayerCore (the Mac player keeps its own queue), `LyricsClock`, `Lyrics.rows` and `stanzas`,
`DurationOffset`, `SyncAdvice`, the file engine's album mode and silence trim, `LyricsOffsetStore.outputLatencyMs`
(the app computes latency itself), and `skipToPrepared` on both engines (web: the old deck ramps to 0 in 0.12 s,
linear, and stops after 0.2 s; file: the old deck fades in 0.15 s and the prepared track starts at once). A new client may use them; their behaviour is in the fixtures where public.
