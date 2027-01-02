<p align="center">
  <img src="logo_madi.png" alt="Madi" width="249">
</p>

<h1 align="center">Madi</h1>

<p align="center">
  <b>Turns speech into text on your own computer.</b><br>
  A desktop app for macOS and Windows. No account, no API key, no cloud processing.
</p>

<p align="center">
  <a href="https://github.com/companyjupiter/madi/releases/latest"><b>⬇&nbsp; Download for Mac</b></a>
  &nbsp;·&nbsp; <a href="#windows"><b>Windows test version</b></a>
  &nbsp;·&nbsp; <a href="docs/manual/en/01-getting-started.md"><b>Manual</b></a>
  &nbsp;·&nbsp; <a href="README_KR.md"><b>한국어</b></a>
</p>

<p align="center">
  <a href="https://github.com/companyjupiter/madi/releases/latest"><img alt="latest release" src="https://img.shields.io/github/v/release/companyjupiter/madi?label=release"></a>
  <a href="https://github.com/companyjupiter/madi/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/companyjupiter/madi/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  <a href="LICENSE"><img alt="license Apache-2.0" src="https://img.shields.io/badge/license-Apache--2.0-blue"></a>
</p>

Madi writes down a meeting while people talk, tells the speakers apart, and can translate
and summarize it, on a Mac or a Windows PC. Both versions are one [Tauri](https://tauri.app) app and use the same Whisper
large-v3-turbo model.

## Platforms

| | macOS | Windows |
|---|---|---|
| Computer | Apple Silicon (M1 or newer), macOS 14+ | x64 |
| How to get it | [download](https://github.com/companyjupiter/madi/releases/latest) or Homebrew, notarized by Apple | [test version](#windows), not code-signed |
| Transcribe files | audio and video | WAV (PCM or float) |
| Word timestamps, language detection | ✓ | ✓ |
| Live transcription (microphone, system audio) | ✓ | ✓ |
| Speaker labels | ✓ | ✓ |
| Automatic saving, past meetings, export | ✓ | ✓ |
| Translation and summaries | ✓ | ✓ |
| Play a line's audio | ✓ | — |
| In-app updates | ✓ | — |
| Runs on | Metal GPU | CPU (AVX2), with help from the graphics chip: speech recognition on integrated or discrete graphics, translation on discrete graphics only |

The Windows version is a test version. CI tests it, but **it has not been tried on a wide range of
Windows PCs**: so far mainly on an LG gram (Core i5, integrated graphics) and on AWS EC2. On
integrated graphics it [falls behind the speaker](#limits-on-integrated-graphics). What comes next is in the [roadmap](ROADMAP.md). A Linux version has not been started.

## Install

### macOS

```sh
brew install --cask companyjupiter/tap/madi
```

Or [download the DMG](https://github.com/companyjupiter/madi/releases/latest) (~43 MB), open
it and drag **Madi** into Applications.

On first launch Madi downloads the speech and speaker models once (~975 MB). After that you can record
or drop in a file. 8 GB of memory is enough.

- **Translation and summaries** use a second model: 1.3 GB on an 8 GB Mac, 2.8 GB on
  16 GB or more. It is downloaded only if you ask for it.
- **Updates** arrive in the app: **Madi → Check for Updates…**.
- **From 0.4.1 or earlier,** install the current version once by hand. Those versions
  cannot replace themselves.
- **To uninstall,** run `brew uninstall --cask madi` or move the app to the Trash. Your
  transcripts in `~/Documents/madi` stay.

### Windows

Download **Madi-Setup-…-x64.exe** (~44 MB) from the
[latest release](https://github.com/companyjupiter/madi/releases/latest). It is a test
version and is not code-signed, so Windows warns before it opens: choose **More info → Run
anyway**. You can compare the file with the SHA-256 in the release first. To make a portable
ZIP or the installer yourself, follow the
[Windows build guide](apps/desktop/README.md#windows-x64-file-transcription).

1. Run the installer. It installs Madi for the current user and adds the Microsoft WebView2
   Runtime if it is missing.
2. Download the speech and speaker models once (~975 MB), and the translation model if you
   want it.
3. Start recording, or open a WAV file.

[Madi on Windows](docs/manual/en/08-windows.md) in the manual covers the rest. The Windows
version does not update itself; look for new versions on the release page.

#### Limits on integrated graphics

An integrated graphics chip, such as Intel Iris Xe, has almost no memory of its own (128 MB on
the PC below). It borrows the PC's memory and shares its speed and power budget with the CPU,
so it takes work off the CPU but is no faster than it. Madi therefore gives it only the heaviest
step of speech recognition and telling speakers apart. The CPU writes the words and does all
of the translation.

Measured on a laptop with a Core i5-1340P, Iris Xe and 16 GB, with test builds of 1.1.0:

| Live meeting | How long after a sentence its final text appears |
|---|---|
| Transcription only, first minute | 3–6 seconds |
| Transcription only, second minute | 7–12 seconds |
| With translation | usually 4–10 seconds, up to 25; the translation follows 2–4 seconds later |

- **Transcription only** is usable live on such a PC. **Live translation cannot keep up**
  with people who talk without a break.
- To shorten the delay, leave the output language off, turn off **Live preview** in
  Settings, plug the PC in and set Windows' power mode to **Best performance**.
- The released build pauses the preview while it is behind, which should help, but that has
  not been measured on a PC yet.
- The speed of discrete graphics from NVIDIA, AMD and Intel has not been measured on a real
  PC either.

## What you can do on a Mac

- **Record live** from the microphone, from system audio (Zoom, Teams, a browser), or both.
- **Transcribe files:** drop in audio or video.
- **See who spoke.** Rename a speaker once and the whole transcript follows.
- **Fix mistakes.** Madi marks the words it was unsure about, and can apply your corrections
  to later meetings.
- **Translate** between Korean, English, Japanese and Chinese as people speak, with captions
  that float over other windows.
- **Summarize** a finished transcript in 5- or 10-minute sections.
- **Export** to Markdown, SRT, VTT, plain text or JSON.

The app is in Korean, English and Japanese. The
[manual](docs/manual/en/01-getting-started.md) is also in Chinese.

## Privacy

Audio, transcripts, translations and summaries are processed and kept on your computer.
Madi has no telemetry. It uses the network only to download models and, on a Mac, app
updates. Details are in [PRIVACY.md](PRIVACY.md).

## Build from source

You need Rust (the version in `rust-toolchain.toml` is picked up by rustup), Node 24 or
newer, and Zig 0.17.1.

**macOS** also needs an Apple Silicon Mac, the Xcode command-line tools and `jq`:

```sh
git clone https://github.com/companyjupiter/madi.git && cd madi
apps/macos/scripts/fetch_runtime_assets.sh
MADI_VERSION="$(cat VERSION)" MADI_BUILD=1 apps/desktop/scripts/make_release_app.sh out
open out/Madi.app
```

This build is signed for local use only. It includes the
[prebuilt translation engines](engine/prebuilt/README.md), whose source is not public.

**Windows** has its own [build guide](apps/desktop/README.md#windows-x64-file-transcription).

**Tests** that run on either system:

```sh
cargo test --locked
cd apps/desktop && npm ci && npm run test:ui
```

[CONTRIBUTING.md](CONTRIBUTING.md) explains how to propose a change.

## How it fits together

| Part | Where | What it does |
|---|---|---|
| Interface | `apps/desktop/src` | React screens for both platforms |
| App host | `apps/desktop/src-tauri` | Tauri windows, menus and commands |
| Shared logic | `crates/` | `madi-core` holds the transcript rules, `madi-platform` talks to the operating system, `madi-protocol` reads the engine's output |
| Mac speech engine | `engine/metal` | Zig and Metal, with speaker recognition |
| Windows speech engine | `engine/cpu` | the Mac engine's Zig source with a CPU backend (`engine/metal/cpu_backend.zig`), and Direct3D 11 shaders for the encoder; an older C++ engine opens audio files |
| Translation engines | `engine/prebuilt` | Mac and Windows, shipped as binaries |
| Mac release | `apps/macos` | the scripts that build, sign and publish the Mac app |

The speech engine runs as a separate process. On an M4 Pro the Mac engine peaks at 1.05 GB of
memory for a short file and uses 1.26 GB in a live meeting with speaker labels. It makes 2.17%
word errors on LibriSpeech clean. In live meetings the average speaker error over seven test
recordings is 14.8%. [The Mac speech engine](docs/ENGINE.md) has the command-line tools, all
measurements and how they were taken.

## Documentation

| To | Read |
|---|---|
| use the app | [Manual](docs/manual/en/01-getting-started.md) (English, 한국어, 日本語, 中文) |
| get help | [SUPPORT.md](SUPPORT.md) |
| report a security problem | [SECURITY.md](SECURITY.md) |
| contribute | [CONTRIBUTING.md](CONTRIBUTING.md) · [GOVERNANCE.md](GOVERNANCE.md) · [CLA.md](CLA.md) · [AUTHORS.md](AUTHORS.md) |
| see where Madi is going | [ROADMAP.md](ROADMAP.md) · [Cross-platform plan](docs/CROSS_PLATFORM.md) |
| understand the engine | [Mac speech engine](docs/ENGINE.md) · [measurement log](PERF_LOG.md) |
| make a release | [docs/RELEASE.md](docs/RELEASE.md) |

## Version history

Madi 1.1.0 (January 2027) brought a new speaker model for live meetings, the speaker panel and
the first Windows download. Madi 1.0.0 (December 2026) replaced the SwiftUI app with the Tauri app and moved Madi's own
code to Apache-2.0. [CHANGELOG.md](CHANGELOG.md) lists what changed in each release, and
[docs/VERSION_HISTORY.md](docs/VERSION_HISTORY.md) covers the versions before it.

## License

Madi's own code is under the [Apache License 2.0](LICENSE) from version 1.0.0. Versions
0.4.0 and 0.4.1 remain under AGPL-3.0-only, and earlier revisions are not licensed. The
license does not cover the name "Madi", the logo or the app icon.

The translation engines are separate programs under their own
[free binary license](engine/prebuilt/LICENSE.md), so the downloads as a whole are not
open source. [docs/PROVENANCE.md](docs/PROVENANCE.md) draws the exact line.

Madi builds on OpenAI Whisper (MIT), WeSpeaker (Apache-2.0, weights CC BY 4.0), NVIDIA
Nemotron 3 Diarization (weights OpenMDW-1.1, downloaded from NVIDIA), Silero VAD (MIT),
pyannote segmentation-3.0 (MIT), DNA3.0 by Dnotitia (Apache-2.0), Sparkle (MIT) and, on
Windows, OpenBLAS (BSD-3-Clause).
The full notices are in [NOTICE](NOTICE) and
[THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
