# Shared fixtures

Inputs and expected outputs produced by the Swift packages themselves, so that every other client (the Windows
client first) can check that it gives the same results. Each file is written by `spec/genera`, a small SwiftPM
package that calls only public APIs of `PlayerModels`, `PlayerCore`, `PlayerDSP` and `PlayerAudio`.

## Regenerate

From the repository root:

```
swift run --package-path spec/genera
```

Add `-c release` to make it run in about a second instead of forty (the loudness signals are slow in debug). An
argument writes somewhere else: `swift run --package-path spec/genera genera /some/folder`. The output is
deterministic: two runs give identical files. Regenerate after changing any of the functions listed below, and look
at the diff: a changed number is a changed behaviour that every client has to follow.

## Format

- JSON, pretty printed, keys sorted. Each file starts with `header`: what it covers and the tolerance to use.
- Numbers are written with full round trip precision. Values that are `Float` (32 bit) in Swift are written as the
  exact double of that float: EQ gains and `gainLimitDB`, the drawn EQ curve (`curveDB`), `FadeCurve` gains,
  `samplePeakDB`, `truePeakDB`, `Decibels.floor` and `decibels[].linearFloat`. Compare them with a float tolerance
  (about 1e-5), never with the double ones. Everything else is a double.
- Non finite doubles are strings: `"Infinity"`, `"-Infinity"`, `"NaN"` (System.Text.Json reads them with
  `JsonNumberHandling.AllowNamedFloatingPointLiterals`). Silence measures `"-Infinity"` LUFS.
- `null` means the Swift value was `nil`.
- The long and medium dash characters appear only as JSON escapes (`\u2014`, `\u2013`), because the house rules do
  not allow them in any file. A JSON reader turns them back into the real characters.
- All lyrics are invented. Nothing comes from real songs.

## Traps for a port

- Rounding: Swift `rounded()` rounds half away from zero; .NET `Math.Round` rounds half to even unless told
  otherwise (`MidpointRounding.AwayFromZero`). `lyrics-choice.json` has half way cases (`cacheKey` with 212.5 and
  -0.5, `getURL` duration, `shifted` with 0.125 s).
- Integer division truncates toward zero in both languages (`track-keys.json` has negative durations).
- Text folding is Foundation's `folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive])`
  followed by a filter on `CharacterSet.alphanumerics` and `lowercased()`. `normalize.json` records what it does with
  ß, ø, ł, Turkish İ and ı, й, kana, full width letters and the fi ligature; .NET normalisation will not match by
  accident.
- `"\r\n"` is one line break for the LRC reader (`lyrics-lrc.json`, CRLF case).
- Math functions (`sin`, `pow`, `log10`, `tan`) may differ in the last bit between platforms: use the tolerance in
  each header, never exact equality on doubles that went through them.

## Files

| File | What it covers |
|---|---|
| `normalize.json` | `Normalize.key / fold / tokens / firstArtist / versionFlags / cleanTitle` on 87 strings (accents, full width, kana, ligature, "Ke$ha", "P!nk", "$uicideboy$", "AC/DC", feat. and remaster tails, version words, composite artists). `versionFlags` is sorted. |
| `matcher.json` | `TrackMatcher.score / verdict` on 28 pairs (ISRC rules, duration 1 to 11 s apart, album bonus, version words on one side, "(Radio Edit)", "blink182" against "blink 182", stage names, full width) and `best` on 4 lists. |
| `track-keys.json` | `TrackKey.hashed` (16), `isrc` (5), `best` (5), `provider` (1). |
| `song-identity.json` | `SongIdentity.baseTitle`, `key(title:artist:)`, `key(track)` (falls back to `track.key` when the base title folds to nothing) and `artistKey` on 20 titles, including the dash tail markers. |
| `lyrics-lrc.json` | `LRC.parse` on 10 texts (tags, blank timed lines, repeated stamps, time formats, enhanced LRC, mixed, non Latin, CRLF, pace), `WordTiming.weight` (20 words), `estimate` (6), `pace` (6). |
| `lyrics-lyricsfile.json` | `LyricsFile.lrc` on 7 `lyricsfile` documents (two indentation styles, syllable glue, quoting, closing stamps, too few words, `wordsRequired` off) and `LRC.parse` of the result. |
| `lyrics-ttml.json` | `TTML.document` on 7 documents: duet with agents, syllables, background vocals, skipped translation, two divs and every time format; lines only; several words in one span; untimed text; spans without end; `br`; invalid inputs. |
| `lyrics-timing.json` | `LyricsOffsets.seconds` (6), `DurationOffset.guess` (11), `TimedWord.progress` (3 words, 8 times), `Lyrics.rows / stanzas / index` (3 texts), `LyricsClock.state / activeLines` (13 positions, 2 offset settings). |
| `lyrics-choice.json` | lrclib names (`LRCLIB.clean / key / firstArtist`, 87), `cacheKey` (6), URLs (4), `stanzaStarts` (5), `candidates / best` by playback duration (5 queries over 9 records), `LRCVersions.choose / pick` (11 scenarios), `shifted` (5), `LRCLIB.result` (7), and `LRCLIBProvider.lookup` end to end with canned HTTP answers (11 scenarios; the same search answers give a different version for durations 200, 214, 229 and 260). |
| `lyrics-service.json` | `LyricsService` with two fake providers: who is asked and which answer wins (7 scenarios), cache lifetimes. |
| `eq.json` | For every preset of `spec/eq-presets.json` (22) at 32000, 44100 and 48000 Hz: per band RBJ coefficients (normalised by a0) and whether the band is active, combined response at 24 frequencies, `peakDB`, `autoPreampDB`, `effectivePreampDB`, drawn curve. Plus 30 single band cases with their response and 5 `EQSettings` clean ups. |
| `loudness.json` | `LoudnessMeter` on 12 synthetic signals (1 kHz sines at known levels, mono with and without dual mono, silence, a signal shorter than a block, relative and absolute gate, true peak between samples, two pink-ish noises) with integrated, momentary, short term, sample peak and true peak; `KWeighting` coefficients and response at 3 rates; `loudness(energy)`. The noise generator is defined exactly in the file (`noise.algorithm`) with its first values. |
| `normalization.json` | Targets, `NormalizationGain.gainDB` on 192 combinations (target, measured loudness, true peak, limiter), `albumLUFS` (5), ReplayGain and decibel helpers. |
| `fades.json` | `FadeCurve` gains (linear and equal power, 9 points), `FadeEnvelope.gain / overlapShare` (15 positions), `TransitionPlanner.plan` (12 cases with the envelopes in samples at 44100 Hz), `needsNextLead` (6), `AntiClickRamp` length (3). |
| `taste.json` | `Taste.topArtists` (5 cases, fixed `now`) and `topGenres` (3). |
| `discovery.json` | `Discovery.more(after:)` on a fake catalogue (10 scenarios, with the exact sequence of catalogue requests), `becauseYouListen`, `mix`, `similarArtists`. The scenarios never shuffle a list longer than one element, so they do not depend on the random generator. |

## Not covered (internal in Swift)

These are not public, so the generator cannot call them directly; they are exercised only through the public
functions above: `Discovery.select / spread / weave / roundRobin` and its random generator, `WordTiming.spread`,
`TrackMatcher.similarity`, `TrackKey.fnv1a`, `Normalize.lettereDArte`, `LRCVersions` families and defects,
`LRC.leadingTag / seconds`, `TTML.seconds`, `PreviewSource.isExpired`, the `LyricsCache` file format. `PlayerWeb`
(web engine crossfade, web loudness, `WebEqualizer`) is not a dependency of the generator; its rules are written in
`docs/PLAYER.md`. The Mac app's queue, autoplay and history live in the app target, not in a package, so they are
documented only.
