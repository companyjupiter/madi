# Getting started

Welcome to Madi. Madi transcribes and translates your meetings **entirely on this Mac**. Live transcription, audio and video file transcription, speaker separation, on-device translation — every step happens inside your own machine.

## What Madi does

- **Live transcription** — listens to your mic or meeting audio and puts text on screen almost as fast as you speak.
- **File and video transcription** — drop in a recording and Madi writes out the whole conversation.
- **Speaker separation** — tells apart who spoke when, and lets you name them.
- **On-device translation** — renders Korean, English, Japanese and Chinese in real time, and can float them as captions over any window.
- **AI summary** — once a transcript is done, condenses it into short points for every 5 or 10 minutes.
- **Review and correction** — finds words it wasn't sure about, lets you fix them, and remembers your fixes for next time.

### 100% on-device — your data never leaves this Mac

Madi's core promise is **sovereignty**. No audio, no transcript, no translation is ever sent to the cloud. Once the models are downloaded it works with the internet unplugged. Your meetings exist only on your device.

## System requirements

| Item | Minimum | Notes |
|---|---|---|
| Mac | **Apple Silicon (M1 or later)** | Intel Macs are not supported (arm64 only) |
| macOS | **14.0 (Sonoma) or later** | |
| Memory | **8 GB or more** | The baseline machine is an M1 MacBook Air with 8 GB |
| Disk | **~1 GB** (transcription only) | Add 1.31 GB on an 8 GB Mac, or 2.78 GB on 16 GB+, if you use translation |
| Internet | Only for the first model download | It runs offline afterwards |

Most of this manual covers the Mac app. On Windows x64, Madi transcribes WAV files; see **Madi on Windows**.

8 GB Macs are fully supported — Madi applies a low-memory profile automatically. See the **8 GB Mac guide** chapter.

## About the models

Madi uses three kinds of AI model.

- **Whisper large-v3 Turbo Q8 (~867 MB, required)** — runs transcription, speaker separation, and live preview in Madi's native Zig/Metal engine. The standard DMG downloads it once on first launch.
- **Nemotron 3 Diarization (~107 MB)** — tells speakers apart during live meetings. It downloads together with Whisper; after an update it downloads in the background. Until it is ready, Madi separates speakers with the model built into the app.
- **DNA3.0 language model (optional)** — powers **translation**, **AI correction**, and **summaries**. Madi recommends 2B (~1.31 GB) on an 8 GB Mac and quality-first 4B (~2.78 GB) on 16 GB or more.
  - Where: **Settings (⌘,) → Translation**, the "Download translation model" button.
  - Only the selected model is downloaded, using the same amount of disk space.

If you don't use translation, AI correction or summaries you never need this model. Transcription and speaker separation work without it.

## About memory (honestly)

- **8 GB Mac (e.g. M1 MacBook Air)** — Madi automatically uses DNA3.0-2B and a four-turn translation horizon. The measured translation-engine footprint is about 2.4 GB.
- **16 GB and above** — Madi uses quality-first DNA3.0-4B (measured at about 5.1 GB).
- **Live preview** shares the committed Whisper process; it no longer launches a second 830 MB model.

## Permissions Madi may ask for

Madi doesn't ask for everything up front — it requests each permission **the first time you use that feature**.

- **Microphone** — to record. Asked when you first start a recording.
- **Screen Recording** — only to capture system audio (sound playing on your Mac, e.g. Zoom, Teams, YouTube). macOS bundles audio capture into the Screen Recording permission; **Madi never records your screen.**

If you deny a permission and want it later, open **System Settings → Privacy & Security**, find the item (Microphone / Screen Recording) and enable Madi.

## Install

- **Download:** open the DMG from [GitHub Releases](https://github.com/companyjupiter/madi/releases/latest) and drag **Madi** into Applications.
- **Homebrew:** run `brew install --cask companyjupiter/tap/madi` in Terminal. To remove the app later, run `brew uninstall --cask madi`; your transcripts and models stay.

Madi is signed with a Developer ID and notarized by Apple. If you have version 0.4.1 or earlier, install the current version once this way. After that, Madi updates itself.

## First-run quick start

1. Open Madi. **Set up Madi for this Mac** appears before any download begins.
2. Choose **Download recommended setup** if you plan to use translation, correction, or summaries. Madi detects memory and downloads DNA3.0-2B on 8 GB or DNA3.0-4B on 16 GB and above alongside Whisper.
3. Choose **Set up transcription only** if you want transcription and speaker separation first. It downloads Whisper Q8 and the speaker model; DNA remains available later under **Settings (⌘,) → Translation**.
4. If Whisper finishes before DNA, you can choose **Start transcribing while DNA continues** and enter Madi immediately.
5. Once ready, set the input language, meeting mode, and speaker count under **Meeting info**, then press **Start recording now** or drop in an audio/video file.
6. Press **Stop** to wrap up. If auto-save is on, the transcript is written to a file.

## The window

Once recording starts, the window splits into three columns.

- **Left — session panel**: pause and stop buttons, the input mic and total time. The Settings gear is here too.
- **Center — transcript**: what was said. You read and edit here.
- **Right — workspace explorer**: past meetings, statistics, the auto-save switch, save folder and export. It is hidden while recording.

## Keyboard shortcuts

| Shortcut | What it does |
|---|---|
| **⌘,** | Open Settings |
| **⌘R** | Start / stop recording |
| **⌘P** | Pause / resume |
| **Esc** | Cancel the countdown before recording |

## Updates and version

- **Madi → Check for Updates…** — checks for and installs a new version.
- **Madi → About Madi** — shows the version.

You're ready. The other chapters cover recording, speakers, translation, summaries, review and settings.
