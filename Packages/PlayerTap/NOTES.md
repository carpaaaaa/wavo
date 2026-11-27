# PlayerTap notes

Running log. Newest state at the top of each section.

## Status (2026-11-27)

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
  "Search" browser, one for WebThumbnailExtension, all with the same bundle id). So the bundle id alone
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
    helper's responsible == app pid. Rule used: `responsible(helper) == ownPID || responsible(helper) == responsible(ownPID)`.
    Other browsers' helpers resolve to their own app (e.g. the Search browser pid), never to ours.
  - Parent pid is useless: every helper has ppid 1 (launchd, XPC services).
  - Audit token: there is no public way to read another process's audit token without a Mach/XPC
    connection to it. Not usable.
  - LaunchServices display name (`NSRunningApplication(processIdentifier:).localizedName`) of the helper
    is "<host name> Graphics and Media": "observe Graphics and Media" for ours, "Search Graphics and Media"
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

## Done and verified
(nothing yet)

## Done, not verified (never executed)
(nothing yet)

## Left
- Design (next).
- Step 3 build: TapTargets, SystemTap, silence safety, TapController, tapcheck.
- Tests.
