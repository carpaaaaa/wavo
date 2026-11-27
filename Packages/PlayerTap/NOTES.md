# PlayerTap notes

Running log. Newest state at the top of each section.

## Status (2026-11-27)

Built and unit tested; the Core Audio tap path has never run (see "Done, never executed"). `swift test`: 64 tests pass.

- Picked up an interrupted attempt. Found: `AudioProcesses.swift`, `HAL.swift`, `RateConverter.swift`,
  a 9-line `tapcheck/main.swift`, one placeholder test.
- Review of what was there:
  - `HAL.swift`: property read/write helpers and a listener wrapper. Good, kept.
  - `AudioProcesses.swift`: process list via `kAudioHardwarePropertyProcessObjectList`, list listener,
    lineage via `responsibility_get_pid_responsible_for_pid` resolved with `dlsym`. Good, kept (extended).
  - `RateConverter.swift`: ring buffer plus windowed sinc resampler with a fill controller. Design is sound,
    untested so far. Kept, to be covered by tests.
  - `tapcheck`: list only, placeholder.

## Step 1: observation (run 2026-11-27, macOS 27.3, `swift run observe`)

Tool: `Sources/observe` (silent `WebDeck`, `blockAds: true`, off screen, one cold page load, ~6 s of
playback, then pause 3 s, then `invalidate`). Raw output kept out of the package. Exit after 13.5 s, no window,
app never active, no process left (checked with `pgrep`).

- **The audio is rendered by the WebKit GPU process** ("Graphics and Media"):
  bundle id `com.apple.WebKit.GPU`, executable
  `/System/Volumes/Preboot/Cryptexes/OS/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU`
  (WebKit lives in the OS cryptex). Our deck spawned three helpers (GPU, Networking, WebContent); only the
  GPU one has a Core Audio process object. WebContent and Networking never appear in the audio process list.
- One GPU process per host app, shared by all its web views (observed: one for our deck, one for the
  WebKit browser that was open, one for WebThumbnailExtension, all with the same bundle id). So the bundle id alone
  cannot tell ours from another browser's.
- `kAudioProcessPropertyIsRunningOutput`: false when `load` returned (deck already `playing`), true 1.5 s
  later. **It stays true after pause (still true 3 s after pause) and 1 s after `invalidate`.** So it is not
  a "sound is playing" signal; at most "the helper has an output running". The caller's
  `audioIsPlaying(_:)` is needed. (Inaudible test: the deck sits at -100 dB, the helper still runs output.)
- Ownership:
  - `responsibility_get_pid_responsible_for_pid` (resolved with `dlsym(RTLD_DEFAULT, ...)`) exists and
    works. For our GPU helper it returned the pid of the process responsible for *us*: the observe tool is a
    command line tool, so its own responsible process is the app that launched it (here the terminal host),
    and the helper inherits that. In a real app bundle launched normally the app is responsible for itself, so
    helper's responsible == app pid. Rule used: `responsible(helper) == ownPID`; only when we are not our own
    responsible process (a command line tool), also `responsible(helper) == responsible(ownPID)` for helpers
    that started after us (so the launching app's own older helpers stay out). Own pid always excluded.
    Other browsers' helpers resolve to their own app (e.g. the open browser's pid), never to ours.
  - Parent pid is useless: every helper has ppid 1 (launchd, XPC services).
  - Audit token: there is no public way to read another process's audit token without a Mach/XPC
    connection to it. Not usable.
  - LaunchServices display name (`NSRunningApplication(processIdentifier:).localizedName`) of the helper
    is "<host name> Graphics and Media": "observe Graphics and Media" for ours, "<browser name> Graphics and Media"
    for the browser. Used as the **fallback** when the responsibility function is missing: the display name
    starts with our own display name plus a space, and the helper started after us. Weaker (name collisions,
    the suffix is localized), so it is only a fallback; if neither works the tap reports `unavailable`.

## Step 2: research (sources at the end of the section)

From the SDK headers (Xcode 27 SDK, `CoreAudio/CATapDescription.h`, `AudioHardwareTapping.h`, `AudioHardware.h`):
- `AudioHardwareCreateProcessTap(CATapDescription*, AudioObjectID*)` / `AudioHardwareDestroyProcessTap`:
  macOS 14.2+, not on iOS.
- `CATapDescription(stereoMixdownOfProcesses:)`: mix of the listed process objects, mono sources duplicated.
  `isPrivate`: tap visible only to the creating process. `muteBehavior`: `.unmuted` (tap and hardware),
  `.muted` (tap only), `.mutedWhenTapped` (hardware gets the audio until another client *reads* the tap;
  while reading, the hardware gets nothing). `processRestoreEnabled` (macOS 26) restores processes by bundle
  id: NOT used, because every host's GPU helper has the same bundle id.
- `kAudioTapPropertyDescription`: header says it "can be used to modify and set the description of an
  existing tap". `kAudioTapPropertyFormat`: ASBD of the tap stream. `kAudioTapPropertyUID`: the UID used in
  the aggregate's tap list.
- Aggregate keys: `kAudioAggregateDeviceUIDKey`, `NameKey`, `IsPrivateKey` (private aggregates die with the
  process), `IsStackedKey`, `MainSubDeviceKey`, `SubDeviceListKey` (array of `[kAudioSubDeviceUIDKey: uid]`),
  `TapListKey` (array of `[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: 1]`),
  `TapAutoStartKey` (start waits for the first tapped audio; NOT used: we want the IOProc clocked by the
  output device all the time so the watchdog means something).
- `kAudioHardwarePropertyTranslatePIDToProcessObject`: pid to process object (unknown pid gives
  `kAudioObjectUnknown`, not an error).

From Apple's sample article "Capturing system audio with Core Audio taps":
- Add `NSAudioCaptureUsageDescription` to Info.plist.
- "The first time you start recording from an aggregate device that contains a tap, the system prompts the
  user" (so the prompt comes at `AudioDeviceStart`, not at tap creation).
- Taps can be private; taps can mute the process output so all of it goes to the tap.

Field reports (Apple developer forums and public code using the API), not Apple documentation:
- Without consent, tap creation still succeeds and the tap delivers exact zeros. So success of the calls
  proves nothing; only non-zero samples prove capture.
- Taps can fall into an all-zero state mid-session while the source is audible; only a full rebuild (tap
  and aggregate) recovers it.
- Teardown order that avoids trouble: `AudioDeviceStop`, `AudioDeviceDestroyIOProcID`,
  `AudioHardwareDestroyAggregateDevice`, `AudioHardwareDestroyProcessTap`.
- In the aggregate's input buffer list, the sub-device's own input buffers come first, then the tap's.
  So the tap buffer index = number of input buffers of the output device (0 for speakers). Searching by
  channel count picks the wrong buffer on duplex devices.
- A stereo mixdown must be placed on the device's stereo pair
  (`kAudioDevicePropertyPreferredChannelsForStereo`), which need not be channels 1 and 2; fall back to the
  first two when the device does not say or says nonsense.
- An IOProc *block* formed inside a `@MainActor` context inherits the isolation in Swift 6 and traps on
  the IO thread. We use the C function IOProc with a context pointer: no closure, no isolation.
- `AudioDeviceStop` was seen blocking for many seconds in one report: Core Audio calls stay off the main
  thread (the engine has its own serial queue).
- After granting the permission in System Settings, macOS 27 reportedly applies it only after the app is
  relaunched. Ad-hoc signed builds: the grant is tied to the exact build, a rebuild can lose it.
- Sample rates: with the output device as main sub-device the aggregate runs at the device's nominal
  rate; the tap usually has the same rate (the process plays to the same device). Mismatch handling is not
  documented; reports differ on whether drift compensation resamples. Plan: read the actual format of the
  aggregate's tap input stream and of its output stream after building; equal: direct; different: our
  `RateConverter`. Rebuild on any nominal rate change.

System Settings pane: the Privacy & Security extension of macOS 27.3
(`/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex`) contains the reveal anchor
`Privacy_AudioCapture`, titled "Allow applications to record your system audio" in its search terms. URL:
`x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture`. Not opened here (it would
put a window on screen). Older systems: anchor not verified, use `Privacy_ScreenCapture`
("Screen & System Audio Recording" pane holds the audio-only list on macOS 15).

Sources:
- https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps
- https://developer.apple.com/documentation/coreaudio/audiohardwarecreateprocesstap(_:_:)
- https://developer.apple.com/documentation/coreaudio/catapdescription
- https://developer.apple.com/documentation/bundleresources/information-property-list/nsaudiocaptureusagedescription
- https://developer.apple.com/forums/thread/825780 (all-zero buffers, full rebuild)
- https://developer.apple.com/forums/thread/798941 (tap list belongs to the aggregate)
- SDK headers listed above (read locally).

## Design (planned before building)

Layers, each testable without Core Audio except the last one:
1. `TargetSelector` (pure) + `TapTargets` (follows the process list): our WebKit helpers only.
2. `TapRenderer` (IO thread): reads the tap buffer, optional `RateConverter`, `ProcessingChain`
   (`.blockBounded`, so no added delay), output ramp, writes the device's stereo pair, zeroes the rest,
   publishes stats (callback count, signal seen) through `LatestValue`; parameters arrive the same way.
3. `TapPolicy` (pure state machine on time): listening (unmuted, our output silent) / engaged
   (muted when tapped, our output on). Decides engage, release, teardown, rebuild, needsPermission.
4. `TapEngine` (one serial queue): executes the policy against a `TapBackend` protocol; build order,
   rollback on failure, teardown order (unmute, ramp out, stop IO, destroy IOProc, aggregate, tap; every
   step attempted even if an earlier one fails), rebuild on device, rate, tap format, target changes.
5. `SystemTapBackend`: the real Core Audio calls. Compiled, never executed here (needs the permission).
6. `TapController` (`@MainActor @Observable`): what the app uses.

Mute strategy: every tap is created `.unmuted`. Engage = set `kAudioTapPropertyDescription` with
`.mutedWhenTapped` (documented as writable). `.mutedWhenTapped` is chosen over `.muted` because the HAL
then restores the original by itself whenever our IOProc stops reading (crash, stall, device loss). If the
live switch fails, fallback: rebuild with a `.mutedWhenTapped` tap, allowed only after this session has
already seen signal, with a short proof window (no signal within it: tear down).
Review changes adopted: the rebuild-muted fallback is OFF by default (opt-in config and a `tapcheck` flag),
because a tap created muted is muted before it has proved signal; by default a failed live switch tears
down and reports `unavailable`. The live switch is read back and only a read-back of `.mutedWhenTapped`
counts. "No callbacks" (watchdog) and "callbacks carrying zeros" (permission) are separate verdicts.
`audioIsPlaying(true)` means "audible, non-zero output expected" (a muted or zero-volume deck must not be
reported as playing). The `responsible(ownPID)` ownership branch only applies when we are not our own
responsible process, and the helper must have started after us.

## Done and verified
- `TargetSelector` / `TapTargets` (`TapTargets.swift`): unit tested with injected process lists (ours vs other
  apps' helpers, own pid excluded, launched-by-another-app case, display-name fallback, helper restart).
- `IOLayout.plan` (pure): tap buffer after the device's own inputs, interleaved / non-interleaved tap,
  mono tap, preferred stereo pair across buffers, fallback to the first two, mono output. Tested.
- `OutputRamp`: counts samples (exact 0 and 1 at the ends). Tested.
- `TapRenderer` on synthetic buffer lists: output silent until turned on, signal counting (zeros are not
  signal), **bit-identical to a `ProcessingChain(.blockBounded)` with the same EQ and limiter**, stereo pair
  placement with the other channels zeroed, tap read after a device input buffer, missing tap buffer is
  silence and counted, limiter and preamp arrive through the handoff, rate conversion 44.1 to 48 kHz keeps
  pitch (1000 crossings per second) and level.
- `RateConverter`: **fixed a bug in the inherited code**: at priming it left only `cushion` samples ahead of
  the read point, so the first full block underran, and re-priming after a hole jumped backwards (audio
  heard twice). Now it starts only when a whole block plus the cushion is available, and after a hole it
  waits in place. Tested: unity is a pure 128-sample delay, uneven blocks at 44.1 to 48 kHz run without holes.
- `TapPolicy` (pure state machine): silent tap never engages and reports permission after 2 s of zeros with
  callbacks flowing; signal plus "playing" engages; signal without "playing" does not; playing then stopping
  before 2 s gives no verdict; no callbacks is never blamed on permission; longer grace for the first
  callback; watchdog tears down when muted (0.5 s), harmless when listening; muted tap silent 2 s while
  playing (30 s paused) releases; after two silent rebuilds it stays listening (a long digital silence such as a
  hidden track must not switch the feature off) and re-engages when sound returns; new session forgets the
  permission; muted-from-start fallback must prove itself. Tested.
- `TapEngine` + `LivePath` against `FakeBackend` (records every call; audits at every call that the original
  is never muted while our output is off): waits for the helper then builds unmuted; engages only with
  signal and "playing"; silent tap never mutes and ends in `needsPermission` with full teardown; `stop()`
  order is unmute, ramp wait, stopIO, destroyIOProc, destroyAggregate, destroyTap; failed unmute skips the
  ramp and still destroys everything; engine dropped without `stop()` still tears down (LivePath deinit);
  watchdog tears down without waiting and retries; muted tap silent releases live; build failures roll back
  (retries 1/2/4 s then `unavailable`; permanent errors at once); failed live mute stays unmuted and reports
  `unavailable` (no tap is ever created muted by default); opt-in muted-rebuild fallback and its proof
  window; output device change rebuilds after a 0.2 s calm; sample rate change rebuilds; helper death and
  restart followed; another app's helper ignored; EQ, limiter, preamp pushed into every new renderer
  before IO starts. Tested.
- `TapController` (synchronous engine + fake backend + injected URL opener): default off and touches
  nothing; switch on listens, then active with sound; switch off tears down and unmutes; `stop()` keeps the
  switch and `start()` resumes; silence while playing gives `needsPermission`, `openPrivacySettings()` opens
  `...?Privacy_AudioCapture` (through the injected opener, never the real one), `start()` retries; settings,
  limiter, preamp reach the renderer; permanent failure reported as `unavailable`; `start()` while working is
  a no-op (no audible rebuild); coming back to the app retries once, only in `needsPermission`. Meters
  (`TapMeter`) move only when active. Tested.

## Done, never executed (needs the permission or a real tap)
- `SystemTapBackend.swift`: every Core Audio call that creates or uses a tap: `AudioHardwareCreateProcessTap`
  with a private stereo mixdown, the live mute switch through `kAudioTapPropertyDescription` with read-back,
  `AudioHardwareCreateAggregateDevice` (output device as main sub-device, tap with drift compensation, no
  tapautostart), stream layout and format reading (`describePath`), latency estimate, IOProc creation
  (C function, renderer retained until the IOProc is destroyed), start, stop, destroy, listeners for default
  output, service restart, nominal rate, device alive, stream configuration, tap format.
  Only `defaultOutputDevice()` and the process listing are safe to run without a prompt.
- `EngineRunner` real mode (serial queue + 50 ms timer) and `TapController()` convenience init.
- `TapRenderer.render` called from a real IO thread (tested only on the test thread with synthetic buffers).


## What the app must do
- Info.plist: `NSAudioCaptureUsageDescription`, suggested English text:
  "This lets the equalizer shape music played by the web player. The audio stays on this Mac."
- Create one `TapController()` on the main actor. Restore `isEnabled` from preferences (default off) and set
  `settings` (the same `EQSettings` as the native player), `limiterEnabled`, `preampDB` (extra gain before the
  EQ, for loudness matching; the EQ's own preamp stays inside `settings`).
- Call `audioIsPlaying(true)` when the web deck starts producing audible sound (state `playing` and not muted,
  volume above zero, not a muted ad) and `audioIsPlaying(false)` on pause, end, load, buffering, mute,
  volume zero. A muted deck delivers zeros: reporting it as playing for 2 s gives a false `needsPermission`.
- Show `state`. `needsPermission`: offer `openPrivacySettings()`, then `start()`; tell the person the app may
  need to be reopened after granting (reported for macOS 27, unverified here). `unavailable(reason)`: show
  the reason, offer `start()` to retry.
- First run: the system prompt appears when the IOProc first starts with a tap, which is when our helper
  first has opened audio after enabling (often the first playback after launch, not the moment of the
  switch). While the prompt is open the tap gives zeros, so the first run almost always ends in
  `needsPermission` after 2 s. Built in: when the app becomes active again in that state (closing the prompt
  or coming back from System Settings does that), the controller retries once by itself
  (`NSApplication.didBecomeActiveNotification`). The app can still offer a button that calls `start()`.
- Lyrics: delay the lyric clock for web playback by `latency` seconds while `state == .active` (0 otherwise).
- Call `stop()` in `applicationWillTerminate` (the system also cleans private taps and aggregates when the
  process ends, and `.mutedWhenTapped` stops muting as soon as nobody reads the tap).

## First manual run (owner), with `swift run tapcheck`
1. `tapcheck` lists audio processes; the web player's helper is `com.apple.WebKit.GPU` with "ours" = yes
   only when listed from inside the app; from a terminal, pick the pid of any player (e.g. the GPU helper of a
   browser playing music) and run `tapcheck --tap <pid> --preset bass_boost --seconds 20`. The permission
   prompt names the terminal app.
2. Settle the three open questions:
   - **Live mute switch**: does the state reach `ACTIVE` with `mute strategy: live`, and is the original
     really silent (only the processed sound, no doubling, no gap)? If it ends `unavailable (could not mute
     the original audio)`, the live switch does not work: retry with `--allow-muted-rebuild` and decide.
   - **Callbacks while idle**: run with `--idle-after 8 --seconds 30`; reach ACTIVE with music playing; when
     the tool prints "now reporting 'not playing'", pause the music. `callbacks/s` must stay near rate/buffer
     (for example ~94 at 48 kHz and 512 frames). If it drops to 0 while paused, the watchdog tears down on
     every pause while muted (safe, the original comes back, but it rebuilds on resume: tell me).
   - **Tap buffer**: `tap in buffer N`, `input buffers`, `tap bytes`, and `signal/s` above 0 while music
     plays. With speakers N should be 0; with a device that has inputs (headset, interface) N should equal its
     input stream count. `missing` must stay 0.
   - **Permission prompt**: what the tool prints while the prompt is open (expected: zeros, then
     "needs permission"), and whether after "Allow" a second run works at once or only after relaunching the
     terminal.
3. Also check: `latency` against the ear (lyrics), a device switch while running (rebuild, then ACTIVE again),
   Ctrl-C restores the original, and a **Bluetooth headset with a microphone** as output (see uncertainties).

## Uncertainties
- Whether `kAudioTapPropertyDescription` can switch `.unmuted` to `.mutedWhenTapped` on a live tap (header
  says writable; not executed). Read-back guards against a silent no-op.
- Whether the read-back object of `kAudioTapPropertyDescription` is returned retained (taken unretained: at
  worst a small leak per switch).
- Order of input buffers in the aggregate (device inputs first, then tap) comes from field reports.
- Whether the aggregate delivers the tap at the tap's rate or at the device rate when they differ; the code
  reads the aggregate's tap stream format and converts only if it differs from the output stream.
- Whether the IOProc keeps running while the tapped process is silent (no `tapautostart` is used, so it
  should, clocked by the output device).
- Capture latency is an estimate (input latency + safety offset + stream latency + one buffer).
- The `Privacy_AudioCapture` anchor was found in macOS 27.3 only; before macOS 26 the code opens
  `Privacy_ScreenCapture`.
- Rebuilds on every device change reconfigure the output device; with Bluetooth this may glitch.
- Output devices that also have inputs (a Bluetooth headset with a microphone): the aggregate includes the
  device's input streams, and starting it may open the microphone and drop the headset to its call profile
  (low quality). Check in the first run (printed rates, sound quality). If it happens, the candidate fix is
  `kAudioDevicePropertyIOProcStreamUsage` to switch off the device's own input streams for our IOProc; not
  implemented blind.
- First run ends in `needsPermission` almost always (prompt open, zeros); mitigated by the retry on
  activation, unverified.
- The display-name fallback for ownership is a heuristic (only used if the responsibility lookup vanishes).
- Energy: while enabled the IOProc runs all the time (keeps the output device awake). Possible later
  improvement: stop the IO after a long pause and restart on `audioIsPlaying(true)`.

## Files
- `Sources/PlayerTap/`: `AudioProcesses.swift` (process list, lineage), `HAL.swift` (property helpers,
  listeners), `TapTargets.swift` (selection, following), `IOLayout.swift` (buffer plan), `RateConverter.swift`,
  `TapRenderer.swift` (IO thread work, ramp), `TapPolicy.swift` (silence safety), `TapBackend.swift`
  (protocol and types), `TapEngine.swift` (engine, `LivePath`), `SystemTapBackend.swift` (real Core Audio,
  never executed; layout errors are permanent only for non-float formats, empty reads are retried),
  `TapMeter.swift` (levels, spectrum), `TapController.swift` (app API, engine runner).
- `Sources/observe/`: step 1 observation tool (depends on PlayerWeb; the library does not).
- `Sources/tapcheck/`: manual check.
- `Tests/PlayerTapTests/`: fakes (`FakeSystem.swift`, `FakeBackend.swift`, `Buffers.swift`) and tests.

## Left
- Nothing in code. The owner's first manual run (above) decides the open questions.
