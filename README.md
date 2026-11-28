# Wavo

A music player that is light, native and open source. One library for every place your music lives, lyrics that
follow the song word by word, an equaliser that remembers your headphones, friends, and rooms to listen together.

The name is provisional and lives in one file (`marchio.json`).

> Early work in progress. The server and the core packages are being built; the Mac app comes next.

## What is here

| Folder | What |
|---|---|
| `server/` | accounts, profiles, friends, playlists and listening rooms (Cloudflare Workers) |
| `Packages/PlayerModels` | tracks, albums, artists, matching between catalogues |
| `Packages/PlayerCore` | lyrics, catalogue, playback sources, queue |
| `Packages/PlayerAudio` | equaliser, loudness, crossfade, playback |
| `Packages/PlayerCloud` | client of the server, rooms, import from other services |
| `apps/mac` | the Mac app |
| `apps/windows` | the Windows client, in C# with Avalonia ([details](apps/windows/README.md)) |
| `spec/` | data shared by every client |
| `docs/` | [architecture](docs/ARCHITECTURE.md), [server API](docs/API.md), [research](docs/RESEARCH.md) |

## Try it

```sh
cd server && npm install && npm test        # the server, in a local simulator
cd Packages/PlayerModels && swift test      # same for PlayerCore and PlayerAudio
```

## Licence

GPL-3.0. See [LICENSE](LICENSE).
