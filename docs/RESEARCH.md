# What the big players do well and badly

Notes from a study of the main music services (late 2026), and what this project takes from each.

## Service by service

**Spotify.** Best at social (shared sessions, friend activity, blends, collaborative playlists), device handoff and
discovery. Loudness normalisation is clear and documented (three levels, measured to ITU-R BS.1770, with a
limiter on the loud one). Weak points: a heavy desktop client built on a browser engine, a library interface that
keeps changing, a crossfade that does not really turn off, shared sessions that end when the host leaves and need a
paying host.

**Apple Music.** Best lyrics (word by word, backing vocals on their own line, translations), a native Mac app,
smart playlists with rules. Weak points: almost no social life, automatic transitions that often land off the beat,
a poor Windows app.

**YouTube Music.** The widest catalogue (remixes, live recordings, covers) and a radio people rate highly. Weak
points: no desktop app, lyrics behind a paywall for free listeners, generated filler in recommendations, no
lossless, no shared listening.

**SoundCloud.** Comments pinned to a moment of the track, music that exists nowhere else, a direct line between
artists and listeners. Weak points: uneven quality and metadata, no real desktop app.

**Deezer.** An endless personal radio the listener can steer, a group mix that works for people on other services,
labels on generated music. Weak points: unreliable downloads and casting.

**Tidal.** Audio quality, credits for everyone who worked on a track, exclusive output to a converter. Weak points:
thin recommendations and social features, basic features that arrived late.

## What this project takes

| Area | Decision |
|---|---|
| Loudness | three targets (quiet -19, normal -14, loud -11 LUFS), BS.1770 measurement, limiter, plus an album mode |
| Transitions | crossfade from 0 to 12 seconds where 0 is really off, gapless albums, no crossfade inside the same album |
| Equaliser | ten bands with presets, automatic gain so boosts never distort, settings remembered per output device |
| Lyrics | word by word when the source has real timings, free for everyone, with a per track offset and compensation for device latency |
| Listening together | join by link or code, guests can always add tracks, the host chooses who controls, the room survives the host leaving, no paid tier |
| Friends | mutual friendship, activity visible only to friends, a private session, sharing can be turned off entirely |
| Profiles | avatar and banner (animated images allowed), accent colour, status, a showcase of pinned music |
| Handles | one `@handle` per person, lowercase letters, digits, `_` and `.`, separate from the display name; identity survives a rename |
| Playlists | custom cover (animated allowed), description, private, by link or public, collaborators, who added what |
| Library | tracks identified by recording so the library survives a change of source; full export |
| Import | from public links and from the export files every service lets you download, with a report of what was matched, what is uncertain and what is missing |
| Desktop | a native app, light on memory, fast to open |

## Needs nobody covers well

A light native desktop client. Local files, a personal server and streaming in one library. Good sound and good
social features in the same app. Shared listening that works across services and without a paying host. Presence
that is opt in and granular. Lyrics without a paywall. A real off for crossfade. Ownership and export of your data.
