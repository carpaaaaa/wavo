# PlayerAudio: defect fixes (2026-11-27)

Baseline before any change: `swift test` green, 65 player tests in 11 suites (about 89 s) plus the 94 DSP tests.

Method: for each defect a test was added first and run against code without the fix (it had to fail), then the
fix, then the test again. New player tests are in `Tests/PlayerAudioTests/FixTests.swift`, inside the serialized
`OneAtATime` suite. `Tests/PlayerAudioTests/CuttingServer.swift` is a loopback HTTP server that stops serving a
file at a given byte (403 or dropped connection; the last bytes can stay free because the player reads them at
open time), so network failures are reproduced without leaving the Mac. Where a test uses a new API
(`onFailed`, `bufferingTimeout`) the property was first added as an unused stub, so the test compiled and failed
for the real reason. Where a test was written after its fix, "failed before" means: failed with only that code
path switched off (the original code had none of it), then passed with it on.

## Status

| # | Defect | Test (FixTests) | Failed before | Passes after |
|---|--------|-----------------|---------------|--------------|
| 1 | Scheduling window loses the transition | `unSaltoDentroLaFinestraRifàIlPassaggio`, `cambiareLaDissolvenzaDentroLaFinestraLaRifàSubito` | yes (`[itemEnded, transition]`; switch at A=10.49 s instead of < 9) | yes |
| 2 | Cancel during arming leaves fades armed | `annullareMentreSiArmaToglieLeDissolvenze` | yes (A level 0.87 at 7 s, 0.26 at 8.5 s) | yes |
| 3 | Failures invisible to callback users | `gliErroriArrivanoAncheAllaChiamata`, `dopoUnSeguitoRottoIlSeguitoVieneChiestoDiNuovo` | yes (no callback; `onNeedsNext` once, no transition) | yes |
| 4 | No buffering timeout | `unRifiutoAMetàBranoDiventaUnErroreDopoLAttesa` | yes (still buffering after 20 s) | yes |
| 4 | Failed-to-end notification ignored (simulated) | `seIlBranoCorrenteSiRompeArrivaLErrore` | yes, path off | yes |
| 4 | HTTP status missing from open-time failures | `unIndirizzoCheNonCÈDiceIlSuoStatoHTTP` | yes, path off | yes |
| 5 | Crossfade stuck on outgoing stall | `seLUscenteSiFermaLaDissolvenzaFinisceELaCodaRiparte` (real stall) | yes (queued `prepareNext` never ran) | yes |
| 5 | Same, outgoing stuck without notice / outgoing fails (simulated) | `seLUscenteSiFermaSenzaAvvisare...`, `seLUscenteSiRompe...` | yes, paths off | yes |
| 6 | Failed deck stays dead | `dopoUnErroreIlDeckRifàIlLettoreESuona` (seam only) | could not be made to fail, see below | yes |
| 7 | Skip to loading next + its failure sets `.ended` | `unSaltoVersoUnSeguitoRottoNonFermaIlBrano`, `unSaltoVersoUnSeguitoRottoMentreCaricaNonFermaNiente` | yes (`.ended` while A kept playing; during initial load A ended up paused) | yes |
| 8 | Skip during crossfade jumps incoming to full | `unSaltoDuranteLaDissolvenzaPortaSuIlNuovoBranoConUnaRampa` | yes (step 0.386 in 10 ms) | yes (worst step 0.077) |
| 9 | One-tick stale position after a transition | `subitoDopoIlPassaggioPosizioneEDurataSonoDelNuovoBrano` | yes (position 3.0, duration 5.0) | yes |
| - | Tap context leaks when `MTAudioProcessingTapCreate` fails | `seIlTapNonNasceIlContestoNonResta` | yes (weak ref still alive) | yes |
| - | Unexpected tap format: crossfade at full level then hard stop | `unBranoASeiCanaliSfumaColVolumeDelLettore`, `unBranoASeiCanaliEntraColVolumeDelLettore` (real 6-channel WAV) | yes (outgoing stayed 1.0; incoming, path off) | yes |
| - | Album mode used the first estimate forever, nothing for tracks measured before switching it on | `accendereIlModoAlbumUsaLeMisureGiàFatte`, `laStimaDAlbumSiAggiornaConIBraniNuovi` | yes (gain stayed -6 dB, expected -3.26) | yes |
| - | (found) `prepareNext` from `onTransition` unloaded the outgoing deck mid-crossfade | `unSeguitoChiestoAlPassaggioAspettaLaFineDellaDissolvenza` | yes (old emit order) | yes |

## Details

1. The scheduling task is now kept (`schedulingTask`, `schedulingID`); `cancelScheduled` cancels it and frees
   the slot at once, and the task's cleanup only touches state it still owns. `seek` cancels again when the seek
   lands (a plan made in flight used the old clock). Extra defect found while testing: right after a seek the
   outgoing clock is stopped for 150 to 300 ms, `hostTime(forMediaTime:)` is nil, and the arming task took the
   "too late" path and set `lateForSchedule`, so the crossfade was dropped for good (about 1 run in 3). Now a
   stopped clock means "retry next tick" (`Deck.isClockRunning`, checked before scheduling and in the task).
2. `armedFromIndex` remembers an armed pair from `arm` on; `cancelScheduled` disarms it even when nothing is
   scheduled yet, and pauses the incoming deck only if it was started. A stale task returns after every await
   without touching the decks.
3. `onFailed` added; `emit` calls it for every `.failed`. After a failed prepare `askedNext` is reset, and the
   event is emitted last so the callback can already prepare another track.
4. `bufferingTimeout` (default 15 s, 0 or less disables), remote items only: while `.buffering` with the
   buffered end not moving, or while `.playing` with the position not moving, for longer than the timeout, the
   engine fails with "stopped waiting for the network after N s". Waiting time is summed per tick, at most 0.5 s
   per tick, so a sleep/wake does not count as waiting. Local files are never timed out (a player paused by the
   system must not turn a healthy file into `.failed`). `AVPlayerItem.failedToPlayToEndTimeNotification` is
   observed per deck. All failures of the current track go through one path (`failActive`).
   HTTP status, what AVFoundation exposes (checked with the loopback server):
   - open time, 404: an underlying CoreMedia error says "HTTP 404: File Not Found"; the status is now parsed
     from such text (`Deck.httpStatus(in:)`) and added to the message, e.g. "... (HTTP 404)";
   - open time, 403: nothing usable (AVFoundation -11849, OSStatus -12873, no text);
   - mid-stream on a progressive download, 403 or dropped connection: the item stays `readyToPlay`, `error` is
     nil, the error log is empty, the access log has no status, no failed-to-end notification. So the timeout
     message has no status there. A mid-stream 404 was not tried. The error-log status branch is unverified.
5. The overlap now ends early (incoming fade-in released with a 150 ms ramp, outgoing retired) when the outgoing
   deck posts a stall, fails (notification or failed status), or does not advance for 1.5 s while playing. The
   queued `prepareNext` then runs. Real-stall test: the server truncates every response at 5.5 s of audio and
   refuses ranges beyond it (64 KB free tail); A runs dry inside the 4 to 8 s overlap and the overlap finishes
   inside 3 s, before A's natural end (4 s after the switch). With the stall branch and the watchdog off it
   fails. AVPlayer usually stalls before it ever asks past the cap, so refusals are not asserted.
6. `Deck.player` is now rebuilt (same flags, volume, mute, output device) on the next load after any failure,
   or when its status is `.failed`. Not reproducible: no attempt produced `AVPlayer.status == .failed`
   (nonexistent output device, non-audio file, corrupt header, open-time and mid-stream 403); the device case
   fails the item only, and the same player then plays a good item. So the rebuild is defensive and the real
   path is unverified.
7. A failed prepare only turns a natural end that was waiting for it into `.ended` (`endedWaitingForNext`, set in
   `naturalEnd`); a skip asked while the track played, or while it was still loading, leaves it alone and
   reports the failure.
8. New `DeckControl.fadeInReleaseToken`/`fadeInReleaseSeconds`: the tap narrows the running fade-in so it starts
   from its current gain at its own position and reaches unity in 150 ms (computed in the tap because only it
   knows where it is working; if it is stopped it does it at the restart). On skip the outgoing deck fades out
   over the same 150 ms, delayed by the tap lead so the two meet. The engine clears the fade-in about 1 s later,
   and on seek and on a solo start, so a backward seek never lands before a fade-in start (silence).
9. `tick()` reads the active deck after the overlap step.

Tap leak: the retained context is released when creation fails (`makeTap(flags:)` takes the flags so a test can
force the failure; no crash, so the system does not call finalize on a failed create).

Unexpected tap format: a 6-channel float WAV reaches the tap as 6 non-interleaved channels and is marked
unusable. Now `prepare` logs it (`os.Logger`, subsystem `PlayerAudio`, category `tap`), the engine exposes
`isProcessingUnavailable`, and fades for such a deck are done with the player volume (equal-power, over the
whole overlap, both directions; on skip or early finish a 150 ms ramp). `Deck.rampVolume` now follows elapsed
time instead of counting sleep steps (the steps overshoot and a 2 s ramp ran about 30% slow), and caps a long
ramp at 400 steps. Not done: downmixing multichannel to stereo in the tap. The tap must output the channel count
it receives, so a "downmix" means a stereo mix in channels 0/1 and silence elsewhere; that depends on the channel
layout and would break real multichannel outputs, so it is not cheap. Limits of the fallback: no EQ,
normalization or limiter for that track, and a pause in the middle of such a crossfade ends the volume fade
(resume plays at full level). "Not Float32" could not be produced (the system always delivered Float32 here), so
that branch is unverified.

Album mode (made correct, not just documented): the estimate is fetched again every time a track of that album is
measured or looked up (also for tracks already measured, which covers switching the mode on), and only applied
when it changed; a value given with `setAlbumLoudness` wins over the estimate. Docs of `albumMode` and
`setAlbumLoudness` say this.

Comments: "Dieci millisecondi" (the pause ramp is 12 ms) fixed; the handoff "tre volte su quattro" (TapContext and
TransitionTests) now says 23 of 23 in tests, not guaranteed (13 runs by the review, 10 more here, all succeeded).
`.buffering` and `onNeedsNext` docs mention the timeout and the repeated request.

Found while testing (fixed, tested above): `beginOverlap` emitted `.transition` before recording the overlap, so a
`prepareNext` called from `onTransition` went straight through, unloaded the outgoing deck and loaded the next
track into it. The event is now emitted after the overlap is recorded, and `finishOverlap` emits `.itemEnded`
after the decks are settled.

## Public API additions (all additive)

- `AudioEngine.onFailed: (@MainActor (EngineItem?, String) -> Void)?`
- `AudioEngine.bufferingTimeout: TimeInterval` (default 15; 0 or less waits forever)
- `AudioEngine.isProcessingUnavailable: Bool` (read only)

No cases were added to public enums. Behaviour changes visible to callers: failure messages may end with
"(HTTP nnn)"; `.itemEnded` after a crossfade now arrives after a queued `prepareNext` has started.
Internal additions: `Deck.rebuildPlayer()`, `Deck.playerRebuilds`, `Deck.noteFailure()`, `Deck.onFailed`,
`Deck.isClockRunning`, `Deck.tapLead`, `Deck.needsVolumeFades`, `Deck.refreshStats()`, `Deck.lastHTTPStatus`,
`TapContext.makeTap(flags:)`, `DeckControl.fadeInReleaseToken`/`fadeInReleaseSeconds`.

## Unverified

- A real `AVPlayer.status == .failed` (defect 6): never produced; the rebuild is tested through the seam only.
- HTTP status for mid-stream failures and from the error log: AVFoundation exposed none in the cases tried.
- The tap-format branch for non-Float32 input.
- The outgoing-failure and stuck-outgoing paths are tested only with simulated triggers.
- What reaches the speakers after the tap is taken on trust (as in the existing tests): the tests read tap
  output, player volume and clocks.

## Final runs

Full `swift test`, twice in a row on the final code, both green (87 player tests in 12 suites, 22 of them new,
plus the 94 DSP tests). Tails:

Run 1:
```
✔ Test run with 94 tests in 13 suites passed after 24.697 seconds.
✔ Suite OneAtATime passed after 182.962 seconds.
✔ Test run with 87 tests in 12 suites passed after 182.962 seconds.
```
Run 2:
```
✔ Test run with 94 tests in 13 suites passed after 18.681 seconds.
✔ Suite OneAtATime passed after 174.359 seconds.
✔ Test run with 87 tests in 12 suites passed after 174.359 seconds.
```
No test process left running afterwards (`pgrep` empty). The player suite went from about 89 s to about 178 s.
