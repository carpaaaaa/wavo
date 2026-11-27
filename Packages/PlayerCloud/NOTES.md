# PlayerCloud: live integration notes

Running log of the live integration work (newest last). If you pick this up, read "State" first.

## State
- Live suite done and green: `Scripts/server-locale.sh test` -> 17 tests in `LiveServerTests`, all passed
  (about 4 s against a fresh local server). Offline `swift test` -> 174 tests in 15 suites, the 17 live ones skipped.
- No client bug found by the live run; no public API change; fixtures already matched the real server (see below).
- Not covered live: Discord sign-in/link success paths (needs a configured Discord app), account deletion, admin
  badge grant by a real admin, season close and season badges (needs a month boundary), member/supporter webhook,
  media allowance (64 MB), `JamClient` stale-socket timer, banner/background size limits beyond the avatar one,
  `revokeBadge`, a room advancing by itself at the end of a track (DO alarm), and running the live tests in an order
  other than source order (each test sets up what it needs, but only source order was actually run). The Discord
  success paths were only checked by reading the client against `server/src/discord.js`.
- Open decision for the app: `handle_change_limit` (429, no `Retry-After`, wait of days) maps to `.rateLimited`, so
  `isTransient` is true; a retry loop keyed on `isTransient` would retry it. Left as is (public API unchanged).

## Log
- Read package layout, `Scripts/server-locale.sh`, `LiveSupport.swift`, server `package.json` and `wrangler.jsonc`.
- Offline baseline: `swift test` -> 157 tests in 14 suites passed.
- `Scripts/server-locale.sh start|stop` works as written (wrangler 4.168, health ok in ~2 s, stop frees 8787,
  wrangler removes its own `server/.wrangler/tmp/*`). Findings:
  - state files live in `.build/server-locale` on the iCloud-synced Desktop: leftovers `pid 2`, `dati 2`,
    `wrangler-nostra 2` from the previous session show iCloud can duplicate/rename them, and then `stop` would not
    find the pid. Plan: keep state in `$TMPDIR` and make `stop` also kill our own listener on 8787.
  - `server/.wrangler` (empty `tmp/`) was created by the previous session (`wrangler-nostra 2` = si). To remove at the end.
  - server honours `X-Test-Now` only with `TEST_CLOCK=1` (src/clock.js): plan to start with `--var TEST_CLOCK:1`
    so the presence test can move time through a fake clock shared by `PresenceReporter` and the transport.
- Server limits relevant to a live run on one IP: RL_AUTH 60/min (signup, verify, login, resend, forgot, reset,
  handle check, jam ws), codereq 10/h (resend + forgot), codetry 30/h (verify + reset), signups 50/day.
- TEST_CLOCK probe with curl: two `PUT /v1/me/presence` with `X-Test-Now` 30 s apart -> stats 30 s. Honoured.
- Script rewritten: state (pid, data path, flags) in `$TMPDIR/playercloud-server-stato-8787`, logs stay in
  `.build/server-locale/`, `--var TEST_CLOCK:1` added, wrangler logs into the temp data folder, `stop` also kills an
  orphaned listener on 8787 only if its command line has `playercloud-server.`, removes only the `server/.wrangler/tmp`
  entries born during the run, new `test` subcommand (start, `LIVE_SERVER=1 swift test --filter LiveServerTests`,
  stop via trap). It mirrors `npm run setup`/`npm run dev` with a temp `--persist-to`; it does not call them.
- Wrote `Tests/PlayerCloudTests/LiveTests.swift`: one `@Suite(.serialized, .enabled(if: LIVE_SERVER=1))`
  `LiveServerTests`, 11 tests (accounts, handles, friends+activity+privacy, PresenceReporter+stats with a ManualClock
  stamped into X-Test-Now, profile+images+public view, playlists, library, notifications+poller, leaderboard+badges,
  jam with two real JamClients, Discord not configured). `LiveSupport.swift` gained a recording transport
  (`LIVE_RECORD_DIR` -> jsonl of every response and socket frame), bounded waits, `LiveWorld` friendship helpers.
- Run with: `LIVE_RECORD_DIR=<dir> Scripts/server-locale.sh test`
- Live run 1 (11 tests): all passed first time. Jam: guest `expectedPosition` within 3 to 8 ms of the truth computed
  from the local send time (play, seek, pause, still paused, resume, skip).
- Fixture check: recorded every real response and frame (`LIVE_RECORD_DIR`) and compared recursive key sets and
  types against all 70 files in `Fixtures` (script kept outside the package). Every fixture matches the real shape;
  only differences are variants of the same route (e.g. `library` with or without `since`). No fixture edited.
- Added 6 more live tests to look for bugs where they hide: handle change limit, other privacy switches, auto accept
  plus blocks, cursor paging (`Pagination.collect`/`pages`), limits (2048 byte snapshot boundary with 2 byte
  letters, `Snapshot.fitting`, 4 MB + 1 avatar -> 413 `payloadTooLarge`, 501 items split by `importLibrary(allTracks:)`
  and `addPlaylistItems(allTracks:)`, missing room), and a second jam (queue add/next/move/remove, settings,
  guest control, skip item/prev/end_of_queue, reactions to all, host transfer, kick plus 403 on rejoin, forced socket
  drop -> automatic reconnect, second device counted once, raw socket sees close code 4000). Guest clock skewed by
  +4.5 s in the first jam: estimated offset -4.5 s within 0.1 s, positions still within 150 ms. All 17 green.
- Doc vs server differences met: repeated friend request answers 200 (table says 201 for pending); link urls are
  rewritten by `URL.href` (trailing slash); colours are stored uppercase; `handle_change_limit` is a 429 without
  `Retry-After` (client maps it to `.rateLimited`, which `isTransient` calls transient); `queue.add` with `next` and
  nothing current inserts at the front; `resend` within 60 s of the last code answers 202 with no `dev_code` even
  in dev mode (asserted); `TEST_CLOCK`/`X-Test-Now` only documented in code and wrangler.jsonc.
- Script fix after a real risk: another `wrangler dev` on 127.0.0.1:8788 (not started by this work, persist dir in
  a shared scratchpad) runs from the same `server/` folder, so `stop` now leaves `server/.wrangler` untouched while
  any other wrangler from that folder is alive. `server/.wrangler` (empty `tmp/` left by the previous session) was
  left as found; its current `tmp/` entries belong to the 8788 server.
- End checks: nothing listens on 8787, no `playercloud-server.*` folder in `$TMPDIR`, no em or en dashes in
  Sources, Tests, Scripts, NOTES.md.
