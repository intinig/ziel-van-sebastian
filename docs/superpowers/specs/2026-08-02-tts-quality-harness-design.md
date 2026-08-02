# TTS Quality Harness — Design

Automated replacements for two things a human currently has to listen for:
whether prosody survives a batch boundary, and whether the shipping voice
pronounces both English and Italian intelligibly.

## Problem

Task 9 Step 5 of the fish.audio plan validates speech quality by ear. That
gate has failed us three separate ways in one session:

- A reported artifact ("every pause it kinda restarted the pacing as if it
  was a new sentence") could not be attributed to an input, because unrelated
  background gateway traffic was being spoken during the test.
- Two "zero problems" readings were false: one `grep -c` counted an app that
  never spoke, another read a lagging billing endpoint.
- Reproducing a suspected artifact requires a human in the room for every
  attempt, which makes iteration impossibly slow.

Batching exists to buy prosody continuity — one request is one generation, and
fish has no cross-request conditioning. Nothing currently proves that property
holds, or notices when it stops holding.

## Goals

1. Gate every commit on the property batching exists to protect: audio does not
   degrade more at generation boundaries than it does at ordinary sentence
   boundaries.
2. Make voice-language quality measurable on demand, in both English and
   Italian, without a listener.
3. Fail loudly when the measurement itself stops working, rather than passing
   quietly.

## Non-goals

- **Naturalness or accent quality.** The intelligibility check measures whether
  words survive, not whether the voice sounds good. A thick but parseable
  accent passes. Explicitly accepted: "a little regional inflection is fine."
- **Judging a voice in absolute terms.** Every number this harness produces is
  relative to a pinned baseline of itself. It detects degradation; it never
  certifies quality. Choosing a voice remains a human listening once, per
  voice — not per commit.
- **Per-language voice selection.** `SpeechConfig` keeps a single fish
  `referenceId`. The harness reports per-language scores so a human can choose
  a voice; it does not select one at runtime.
- **Provider drift in the gating path.** The committed guard runs on recorded
  fixtures and cannot see fish changing its own prosody. A separate live script
  regenerates fixtures when that is suspected.

## Architecture

Two guards, deliberately separated by what they require to run.

| | Seam continuity | Bilingual intelligibility |
|---|---|---|
| Runs in | `CoreTests`, via `make test` | `make check-voices` |
| Requires | fixtures only | `Vendor/` (gitignored) + 141 MB Whisper model |
| Hermetic | yes | no — `XCTSkip` when prerequisites absent |
| Gates commits | yes | no |

`make test` is currently ~8 s and hermetic. Linking whisper into it to satisfy
a check that must skip on a bare checkout would tax every run for nothing, so
the language check is a deliberate invocation. Voices change rarely; batching
code changes often.

## Seam continuity

### What a seam is

Clips are played in order. A seam is the boundary between consecutive clips,
and is one of two kinds:

- **within-generation** — both clips came from one fish response, split by
  `SpokenAudioSplitter`. Fish carried prosody across this boundary.
- **across-generation** — the clips came from different fish responses. Fish
  could not carry prosody across this boundary.

### Measurements

Per seam, computed over the playback-order concatenation:

- **pitch reset** — median F0 of voiced frames in the 200 ms after the seam
  versus the 200 ms before, expressed in semitones: `12 * log2(after / before)`.
  A fresh declarative contour at the start of a new generation appears here.
- **energy step** — RMS difference in dB across the same two windows.
- **gap** — length in seconds of the contiguous low-energy run spanning the
  seam, where "low energy" is 30 dB below the passage median frame RMS.

F0 uses autocorrelation over 40 ms frames at a 10 ms hop, searching 60–350 Hz,
with a frame counted voiced when its normalised autocorrelation peak exceeds
0.35. When either window contains no voiced frame, that seam contributes no
pitch datum but still contributes energy and gap data.

### Why it is a differential

Within-generation seams are the control group, drawn from the same passage,
voice, and language as the across-generation seams they are compared against.
That removes any need for absolute per-voice or per-language thresholds, and
keeps the guard valid when the voice changes.

### Calibration — the test of the test

The metric is validated against two poles that can be manufactured on demand:

- one generation per sentence — every seam is an across-generation seam, the
  worst case by construction
- realistic batching — most seams are within-generation

**Calibration assertion:** median `|pitch reset|` over the all-across pole must
be at least twice the median `|pitch reset|` over the realistic fixture's
within-generation seams. If that separation collapses, the metric is no longer
measuring prosody continuity and the suite fails with that stated reason,
rather than reporting no regression.

**Regression assertion:** for each realistic fixture, median `|pitch reset|`
over across-generation seams stays at or below 1.5× a baseline constant. The
baseline is measured once during implementation and written into the test as a
named constant with the measured value and date in a comment. The spec fixes
the rule; implementation fixes the number.

## Bilingual intelligibility

Synthesize known text with fish, transcribe with the vendored Whisper via the
existing `Sources/VoiceGatewaySTT/WhisperSTT.swift`, and compare.

- **Word error rate** — Levenshtein distance over words after normalisation
  (lowercase, punctuation stripped, whitespace collapsed), divided by reference
  word count. Fails when WER exceeds 1.25× a per-language baseline recorded at
  implementation.

  **There is deliberately no absolute WER threshold.** WER scores the whole
  round trip, so it charges the voice for the transcriber's mistakes too. The
  local model is `ggml-base.bin`, the small multilingual one, which is not
  especially accurate and is weaker on Italian than on English. A good Italian
  voice could score in the low tens of percent purely from base-Whisper
  mishearing it, and the same voice would score differently again after a model
  swap. Any absolute cap would therefore be measuring the transcriber as much
  as the voice.

  Two consequences, both intended. WER here is a **relative** signal only: it
  can say "this voice got worse than it was", never "this voice is good". And
  **the two languages' scores are not comparable to each other** — English will
  read better than Italian even when both voices are equally good. Each
  language is only ever compared against its own baseline.

  Changing the Whisper model invalidates both baselines. They must be
  re-recorded, and the model filename is stored alongside them so a mismatch is
  detectable rather than silently shifting the numbers.

  **Baselines pin whatever they are recorded against.** A relative-only guard
  cannot tell a good starting point from a bad one, so if the voice is already
  poor at English when the baseline is taken, the harness will faithfully
  defend that poorness forever. Recording a baseline therefore requires one
  human listen to confirm the starting point is acceptable. That listen happens
  once per voice, not once per commit, and it is the last remaining human gate
  by design.
- **Language identification** — Whisper's detected language must equal the
  intended language of the fixture.

Skips with an explicit reason when `Vendor/` or the model is absent. A skip is
never a pass: `make check-voices` reports skipped checks distinctly.

## Fixtures

Three recordings, 24 kHz 16-bit mono, roughly 3 MB total.

| # | Language | Batching | Used for |
|---|---|---|---|
| 1 | Italian | realistic (1 + 4, as the coordinator batches) | regression, calibration control, ASR |
| 2 | Italian | one generation per sentence | calibration pole |
| 3 | English | realistic | regression, ASR |

Only Italian carries both poles. Calibration validates the metric, and the
metric is language-agnostic arithmetic, so a second calibration pair buys
nothing.

Each fixture is a directory holding one raw SSE response per generation, in
playback order, plus a `manifest.json` giving language, the source sentences,
and the sentence count per generation. Storing raw SSE rather than decoded PCM
means the fixture exercises `FishAudioFetcher.parseResponse` and
`SpokenAudioSplitter` — the real path — and stays regenerable and
self-describing.

Fixtures stay at 24 kHz rather than being downsampled: `SpokenAudioSplitter`
does frame arithmetic at the native rate and carries a known deferred finding
that its boundary conversion truncates rather than rounds. Analysing a
resampled copy would hide exactly that class of bug.

## Components

- `Sources/Core/ProsodyMetrics.swift` — platform-free pure functions: F0
  estimation, RMS in dB, silence-run length, and
  `measureSeams(clips:generations:sampleRate:)` returning per-seam
  `{kind, pitchResetSemitones, energyStepDb, gapSeconds}`.
- `Tests/ProsodyMetricsTests.swift` — pins the DSP against synthetic signals
  independently of any fixture: a generated 200 Hz tone must read 200 Hz, pure
  silence must read unvoiced, a known amplitude step must read the right dB.
  Without this, a broken F0 estimator would make every seam look continuous.
- `Tests/ProsodyContinuityTests.swift` — calibration and regression assertions
  over fixtures.
- `Tests/VoiceLanguageTests.swift` — skip-guarded ASR round-trip.
- `scripts/record-tts-fixtures.swift` — regenerates all fixtures against live
  fish, reading the API key from the gitignored `config.json`. Never writes the
  key to a tracked file, an argv, or an environment variable.
- `Makefile` — a `check-voices` target running only the intelligibility test
  target, keeping `make test` free of the whisper link.

## Error handling

- A fixture that fails to parse fails the test naming the fixture — it is never
  skipped as "no data", which would reproduce the false-zero failure mode this
  harness exists to eliminate.
- Seams with no voiced frames on either side are excluded from pitch statistics
  and counted in a reported exclusion tally. If exclusions exceed half the
  seams, the test fails: the passage is unsuitable and the result meaningless.
- The recording script fails loudly on HTTP 402, the out-of-credit case already
  handled in `FishAudioFetcher`.

## Testing

`ProsodyMetrics` is pure arithmetic over arrays and is unit-tested with
synthetic input, so the DSP is pinned separately from the fixtures. The
fixture-driven tests then verify the property. Calibration guards the metric;
synthetic tests guard the arithmetic; the regression bound guards the code
under change.

## Deferred

- Naturalness scoring. No cheap objective proxy exists; a human remains the
  judge of whether a voice sounds right, and that judgement is needed once per
  voice, not once per commit.
- Provider-drift detection in the gating path. Covered only by deliberately
  rerunning the recording script.
