# PlayerCloud: live integration notes

Running log of the live integration work (newest last). If you pick this up, read "State" first.

## State
- Started 2026-11-27. Offline suite: 157 tests reported passing by the previous session (not yet re-run).
- Live suite: not written yet.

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
