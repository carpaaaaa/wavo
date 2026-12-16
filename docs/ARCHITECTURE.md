# Architecture

Wavo is a music player built around four ideas.

1. **Your library is yours.** A track is identified by the recording (its ISRC when known), never by the place the
   audio comes from. Playlists, likes and history keep working when a source goes away or a new one is added, and
   they can be exported or moved at any time.
2. **Sources are interchangeable.** Where the audio comes from is a plugin with one small job: given a track, say
   whether you can play it. The player, the lyrics, the equaliser, friends and rooms do not care which one answered.
3. **One small server, almost no audio.** Accounts, profiles, friends, shared listening and playlists live on a server
   every client talks to. The only audio it serves is the few featured tracks uploaded to Wavo itself
   (`server/src/featured.js`); everything else never passes through it.
4. **One behaviour on every platform.** Everything that must sound or behave the same everywhere (equaliser
   curves, loudness targets, the room protocol, the look) is written down as data in `spec/` and `docs/`, so a new
   client can be written without reading another client's code.

## Layout

```
marchio.json          the product name, in one place
spec/                 data shared by every client (equaliser presets, later design tokens)
docs/                 API.md (server contract), this file, RESEARCH.md
server/               Cloudflare Worker: accounts, friends, playlists, rooms
Packages/
  PlayerModels/       tracks, albums, artists, matching between catalogues (Foundation only)
  PlayerCore/         lyrics, catalogue, sources, queue (Foundation only)
  PlayerAudio/        PlayerDSP (pure maths) + PlayerAudio (playback on Apple platforms)
  PlayerWeb/          a source that plays through the official web player in a hidden web view (Apple only)
  PlayerImport/       import from other services: exported files, public APIs, public links (Foundation only)
  PlayerCloud/        client of the server API and of the rooms (Foundation only)
  PlayerTap/          the equaliser on the web player's audio, through a system audio tap (macOS only)
apps/mac/             the Mac app (SwiftUI)
apps/windows/         the Windows client (C# on .NET 10, Avalonia): every module translates one of the above
design/               boards and visual work
```

Module names are neutral on purpose: renaming the product touches `marchio.json` and nothing else.

## Platforms

| Platform | Interface | What is reused |
|---|---|---|
| macOS (now) | SwiftUI | everything |
| iPhone, iPad | SwiftUI | every package; the audio engine already targets iOS |
| Windows | Avalonia (C#, .NET 10), in `apps/windows` | the server, `spec/` (checked by `tests/Spec.Tests`), `docs/PLAYER.md`, the room protocol, the web player's scripts (`deck.js`, `sound.js`, `guard.js`) unchanged; every Swift package is translated to C# with its tests; playback runs on NAudio (files) and WebView2 (web player), where Web Audio receives the page's samples, so the equaliser runs inside the page |
| Linux | Avalonia, from the Windows client | the same C# libraries; the web player would need a different web view |

## Catalogue and sources

Browsing (search, albums, artists, charts) uses public metadata APIs and returns `Track` values. Playing goes
through `SourceResolver`, which asks the enabled sources in the order the listener chose and remembers who answered.

| Source (default order) | What it plays | Engine |
|---|---|---|
| Web player | the official YouTube Music web player in a hidden web view, controlled by the app; ads blocked by default | web |
| Audius | an open catalogue of independent artists | files |
| Internet Archive | only items with an open licence, live concert trading collections and public domain records | files |
| Preview | the 30 second preview from the catalogue, when nothing else has the track (lyrics are shown without timing) | files |
| Personal server | an OpenSubsonic compatible server (written, not yet in the app: it needs a settings form) | files |
| Local files | not yet | files |

Two engines play: the web engine (the hidden web views) and the file engine (`PlayerAudio`, two decks with crossfade,
gapless, loudness and the equaliser). The source that answers decides the engine. The web player gets a longer time
limit the first time (it has to open the site), and the app warms it up at launch.

The equaliser works on both: directly in the file engine, and on the web player's audio through a system audio tap
(`PlayerTap`, off by default, needs the System Audio Recording permission; it never mutes the original audio unless the
tap is really delivering sound).

A source is any type that implements `PlaybackSource` (`resolve(track)` and optionally `search`). New sources can be
added without touching the rest of the app.

## Lyrics

`LyricsService` looks for the best timing available and stops at the first real word level result: word timed
lyrics, then line timed lyrics with estimated words, then plain text. Several versions of the same lyrics are
compared and a broken one is replaced only when the evidence is strong. `LyricsClock` turns the playback position
into the current line and word, taking into account a per track offset set by the listener and the output latency
of the device (Bluetooth headphones play late, the words should not).

## Audio chain

Per deck: loudness gain, fade envelope, ten band equaliser, limiter. Two decks allow crossfade and gapless albums.
Loudness is measured to ITU-R BS.1770 with three targets (quiet, normal, loud) and an album mode. Equaliser presets
are in `spec/eq-presets.json`. Settings can be remembered per output device.

## Listening together

A room is a Durable Object with one WebSocket per person. The server owns the timeline: it stores where playback
was at a given server time, clients estimate their clock offset and correct themselves. Guests can add tracks; the
host decides who controls playback; the room survives the host leaving. See `docs/API.md`.
