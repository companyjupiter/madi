# Changelog

Madi uses Semantic Versioning for public releases. Downloadable binaries live on
the `stable` release channel; retired binaries remain represented by permanent
source tags and release notes. See [docs/RELEASE.md](docs/RELEASE.md) for the full
release and provenance policy.

## Unreleased

- Madi on Windows records live meetings from the microphone, the system audio or both,
  tells speakers apart, translates and summarizes, with the Mac's screens. It runs the
  Mac's Zig speech engine on the CPU and needs a processor with AVX2; older ones still
  transcribe files. Not yet tried on a range of real PCs.
- On Windows, integrated and discrete graphics from any maker can take over the slowest
  part of speech recognition. Madi measures each chip once, checks its result against the
  CPU, and keeps the CPU when it is faster. This happens beside a running meeting.
- On Windows, transcription and translation no longer compete for every core, processors
  with 8-bit dot products (AVX-VNNI, AVX-512 VNNI) use them for both, and an integrated
  graphics chip takes the encoder even when it is a little slower than an idle CPU.
- On Windows, graphics chips can use half precision, which they compute faster, and quiet
  audio no longer makes the live preview of a sentence take 2.6 times as long.
- On Windows, telling speakers apart in a live meeting also runs on the graphics chip and
  in fewer steps, so it no longer holds up every sentence. Speaker names appear up to
  1.4 seconds later than before. Previews follow each other sooner, and one that runs
  away into invented words is cut off instead of blocking the meeting for seconds.
- On Windows, music, noise or echo can no longer hold a meeting up for half a minute. A
  finished sentence that turned into endless invented words was written out to the limit
  and then thrown away; now it stops as soon as it repeats itself or is longer than
  anyone can speak. In tests the transcripts stayed the same.
- On Windows, a live meeting catches up faster when the PC slows down. Once finished
  sentences take longer than 4 seconds to appear, the gray preview pauses and leaves them
  the engine, until they take less than 3. Speakers are worked out while a sentence is
  still being spoken, so it no longer waits for them, with the live preview off as well.
- Recordings longer than 30 seconds no longer lose sentences that were cut in two every
  30 seconds: each part now ends in a pause when its last 12 seconds hold one, and where
  they are quietest when background noise or fast talking leaves no clear pause. When
  someone else starts talking right after such a cut, their first words are less often
  given to the previous speaker.
- On Windows, translation can run on a discrete graphics chip as well. Madi measures it
  against the CPU once and uses the faster one. An integrated chip is left to speech
  recognition and the CPU translates, because the two together were too much for it. The
  translation model is loaded when the recording starts, and translating no longer holds
  back the live preview.
- On Windows, the speech model is loaded when the app opens, so a recording starts without
  waiting for it. **Copy diagnostics** in Settings collects loading times, speeds and the
  graphics chips, without any words, audio or file names.
- On Windows, the first start after an update no longer spends minutes compiling speech
  recognition for the graphics chip: it ships compiled. Madi starts with the first variant
  that is fast enough and looks for a faster one while it is idle. A gauge shows
  **Preparing graphics** while Madi measures the chip and loads the speech model onto it,
  and recording works meanwhile.
- On Windows, transcripts are saved to `madi` in the Documents folder, **Past meetings**
  reopens them, and **Export** writes Markdown, SRT, VTT, text or JSON.
- Copying a line now works on Windows, and a failed save or copy no longer replaces the
  transcript with an error message.
- Live meetings on the Mac now tell speakers apart with NVIDIA's Nemotron 3
  Diarization, while people are still speaking. On seven test recordings the
  speaker error fell from 22.4% to 14.8% on average. Accuracy on real Korean
  meetings and speed on 8 GB Macs are not measured yet. See
  [engine/metal/PORT_NEMOTRON.md](engine/metal/PORT_NEMOTRON.md).
- The model (107 MB) comes from NVIDIA's Hugging Face page: with the speech model on
  a first install, and in the background after an update. Until it is here, and for
  audio files or a speaker count you set yourself, Madi separates speakers as before.
- Text that is still being recognized is grouped by speaker.
- The speaker panel of the Swift app is back at the left of the transcript, which 1.0.0
  left out without saying so. It shows how many speakers were found, each one's talking
  time and share, and a graph of the talk over time in the speakers' colors. It works
  during a recording, after it and in a reopened meeting. Click a name to rename the
  speaker, or the graph to go to that moment.
- Fixed wrong speaker names in the saved transcript when macOS ended system audio
  capture before Madi stopped it. Madi treated the end of the stream as a failure,
  skipped the engine's last pass over the speakers and applied a partial set of
  corrections to the whole meeting. The words were not affected.
- Speaker names and text corrected after a meeting ends are now written to its
  auto-saved Markdown. A new name was lost when you left the meeting, and so was
  corrected text when translation was off.
- Saved and exported transcripts now use the speaker numbers on screen. The same
  person could be "Speaker 3" on screen and "Speaker 0" in the file. A reopened
  transcript keeps the numbers written in it.
- Fixed the **Content / Detail** switch being cut off by the files panel when the Mac
  window is at its smallest width. The toolbar above the transcript now uses a second
  row when its buttons do not fit on one.

## [1.0.2] — 2026-12-27

- Past meetings now open from the first screen on the Mac. **Past meetings** at the
  top right shows the same files, stats and folder controls as an open transcript.
- A translation can be corrected in the Detail view, like a source line. The source
  and the other languages do not change, and the auto-saved Markdown is updated.
- Removed the **Diagnostics** section from Settings. Its debug capture switch
  recorded nothing in the Tauri app. Saved preferences that contain it still load.
- Fixed the Mac title bar turning dark after a meeting opened when the app was set to
  light and macOS to dark, or the reverse.
- Fixed the **Detail** button running past its control in the English app.
- The documentation now covers Windows x64, which transcribes WAV files with word
  timestamps. There is no published Windows download yet; build it from source.
- The user manual now matches the current Mac app. It no longer describes the
  command palette, meeting Q&A, recap cards, live summaries and other features
  that are not in 1.0.
- The manual has a new chapter for Windows in all four languages, and install steps
  for the DMG and Homebrew. The dictation chapter is gone.
- The README is rewritten around the Tauri app on both platforms. The engine guide
  and measurements moved to [docs/ENGINE.md](docs/ENGINE.md), and older versions to
  [docs/VERSION_HISTORY.md](docs/VERSION_HISTORY.md).

## [1.0.1] — 2026-12-23

- The speech engine now builds with Zig 0.17.1 instead of 0.14.1. Transcripts
  do not change. `engine/cuda`, which Madi does not build, is unchanged.
- Fixed words missing from the end of a segment, and results that changed from
  run to run, while another app was using the GPU. Two threads of the speech
  encoder's attention step shared one memory slot without waiting for each
  other. This affected Macs that use the Metal 4 encoder (macOS 26 or later).

## [1.0.0] — 2026-12-23

- Madi's own code is now Apache-2.0. 0.4.0 and 0.4.1 stay under AGPL-3.0-only.
- Replaced the Swift application with a new Tauri application. It keeps the
  same name, bundle identifier, downloaded models and meeting folder, and reads
  existing settings once on first launch.
- Swift versions show a notice that links to the download page. Install the DMG
  once by hand; the update signing key changed.
- Later versions can be installed from the app with **Check for Updates…**.
- Added an on-demand summary that restates every 5 or 10 minutes of a recording
  in a few plain lines. It replaces the Swift summary templates.
- Not included in this version: dictation, command palette, AI titles, automatic
  and live summaries, Q&A, recap cards and slides, open loops, calendar prefill,
  saved voiceprints and the offline installer.
- `madi_release.sh` builds the Tauri application for 1.0.0 and later.

### Swift application (source only, not in the 1.0.0 download)

- Separated session lifecycle/resource ownership and automatic archive writing
  from the UI controller, with deterministic failure/cancellation tests.
- Stop capture and background session work consistently on transcription failure;
  reject callbacks and decoded files from retired sessions or replaced engines.
- Isolate temporary audio per session/import and clean up cancelled file decoding.
- Deliver buffered engine output before process-exit completion, preserving tail events.
- Reopen transcript rows and their translations beyond 99:59 without dropping them.
- Sign Sparkle's `Autoupdate` helper with Developer ID so releases pass Apple
  notarization.

## [0.4.1] — 2026-09-20

- Clarified that the Madi application source is AGPL-3.0-only.
- Shipped the AGPL license and complete third-party notices inside the app.
- Documented the separately licensed redistributable translation-engine binaries.
- Added DNA3.0-2B and Sparkle attribution.
- Corrected the exported summary-deck product name.
- Kept the transcription and translation engine binaries identical to 0.4.0.

## [0.4.0] — 2026-09-16

- Improved non-English speaker-turn continuity and weak-label handling.
- Added PreviewTrim so interim text begins after committed text.
- Eliminated Korean file-mode chunk dropouts in the measured corpus.
- Fixed edited-row cascades and stream-stop finalization.
- Added language-correction and Korean number-formatting guards.
- Bounded translation runaway/retry behavior and video-import memory.

## Earlier releases

The complete highlights for `0.1.0` through `0.3.21`, including publication dates,
exact source commits, and retained artifact checksum prefixes, are maintained in
[docs/VERSION_HISTORY.md](docs/VERSION_HISTORY.md) and
[docs/RELEASE.md](docs/RELEASE.md#retention-binaries-may-retire-provenance-does-not).

[1.0.2]: https://github.com/companyjupiter/madi/releases/tag/v1.0.2
[1.0.1]: https://github.com/companyjupiter/madi/releases/tag/v1.0.1
[1.0.0]: https://github.com/companyjupiter/madi/releases/tag/v1.0.0
[0.4.1]: https://github.com/companyjupiter/madi/releases/tag/v0.4.1
[0.4.0]: https://github.com/companyjupiter/madi/releases/tag/v0.4.0
