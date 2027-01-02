# Madi desktop migration

This directory holds the Madi desktop app for both platforms. Since 1.0.0 the
published Mac app is built from it by `scripts/make_release_app.sh`, through
`apps/macos/scripts/madi_release.sh`. The Windows x64 test version comes from it too; see
[below](#windows-x64-file-transcription).
The rest of this page describes the debug development host on macOS, `Madi UI Dev.app`.
The host has its own `tv.devart.madi.parity` identifier and persists its settings
separately. On macOS it reads the original model locations and initial settings,
exposes explicit model downloads, and connects file/live transcription,
translation, transcript editing, archives, exports, playback and captions.
The archive folder can initially inherit the shipping app's folder; choose a
separate test folder before validation against existing user data.

## Run

Install the Rust toolchain pinned at the repository root and Node 24 or newer.
The native host also needs the platform's Tauri build prerequisites.
The current macOS inference package is Apple Silicon/macOS 14+ only. It also
requires Zig 0.17.1 and Xcode's Metal compiler. Before the first macOS
build, fetch the same verified runtime assets as the original app:

```sh
apps/macos/scripts/fetch_runtime_assets.sh
```

The build checks the seven asset pins and rebuilds the original ASR engine;
it never downloads user models. Windows still builds the isolated host without
macOS inference executables or a native audio decoder.

```sh
cd apps/desktop
npm ci
npm run tauri dev -- --no-watch
```

For the focused transcript-rendering regressions, run `npm run test:ui`.

For an executable with embedded frontend assets (no Vite server):

```sh
npm run build
npm run prepare-native
cd ../..
cargo build --locked -p madi-desktop --features custom-protocol
```

macOS parity release builds deliberately fail until product runtime and migration gates are
implemented. In the native macOS host, Start buttons call the real Rust workflow
and installed inference engines. The browser fixture remains read-only. Final
summary/title, coach, calendar/voice identity and automatic updates remain incomplete. Do not distribute this debug
candidate as a working Madi release.

macOS dev/build hooks stage the Cargo-built decoder, original ASR engine,
checksum-verified DNA2B/4B engines, seven runtime assets and their notices.
The debug `.app` is ad-hoc signed and requires macOS 14+. Installed lookup has
no checkout/PATH fallback. Headless relocation/package checks are documented in
`docs/runtime/NATIVE_RUNTIME_PACKAGE.md` and `NATIVE_DECODER_PACKAGE.md`.

Language, translation-target, meeting-mode, diarization and capture-source and microphone-device
selection commands go through the real Rust `madi-core` state in the native host.
The main local WebView has setup commands plus read-only native device discovery.
On macOS, Core Audio supplies the original device order, names and system default;
picking a microphone leaves system-only mode but preserves mixed mode. Discovery
refreshes on focus and when opening the picker, and never opens an audio stream or
requests permission. On Windows, WASAPI supplies the active capture endpoints.
There are no
shell/filesystem/remote-origin capability grants or production mock fallbacks.

The macOS file chooser uses the original NSOpenPanel/UTType behavior. Native
drop events and the chooser stage a path in Rust; the UI receives only name and
size. Clearing selection does not delete the original file. The staged card and
CTA availability are implemented, with native interaction/visual validation
pending. Windows selection is not implemented. See
`docs/runtime/NATIVE_FILE_STAGING.md` for scope.

The macOS first-run guide now uses the original model size gate and hardware
selection, with native `ByteCountFormatter` labels and runtime SF Symbols. It
appears only when required by the original entry policy. Choosing a setup is an
explicit download action: Rust downloads only pinned manifest assets, verifies
size/SHA-256, then publishes them in `~/Library/Application Support/Madi`.
Cancel/retry, transcription-first continuation and quit cleanup are connected.
No network starts during initialization. Existing valid-size models are reused;
startup size checks are not full integrity verification. See
`docs/runtime/NATIVE_MODEL_SETUP.md` for behavior, tests and remaining parity gaps.
Windows retains the ready-model setup harness; no macOS model downloads run there.

## Visual reference and limits

The start screen is derived from `ContentView.setToStartCard` at `c1390c7`.
It reuses the original wordmark and SVG files; it is not based on the analytics
dashboard or old design mockups. Colors are in `src/theme.css`, in light and dark;
they were resolved with AppKit on one macOS version, so Windows or another macOS
version may not render them identically. Wording is in `src/strings.json`,
`src/model-strings.json` and `src/settings-strings.json`.

A read-only browser fixture is available only in the Vite dev server at
`/?fixture=setup&theme=light` (or `dark`, with `lang=ko|en|ja`). It does not emulate
Rust command behavior. Native WebView checks remain required.

Open differences: fonts and SF Symbols, native window chrome, exact line
metrics, native validation of microphone selection/overflow, translation availability
and keyboard focus, staged file interaction/geometry, model-gate visual/interaction
parity and all working screens. The browser fixture assumes models are ready;
the macOS host reads native model readiness. These are migration tasks, not
approved parity exceptions.

See `docs/TAURI_MIGRATION_PLAN.md`, `docs/TAURI_MIGRATION_STATUS.md` and
`design/parity/README.md` at the repository root for gates and evidence.

### Windows x64 file transcription

The Windows file runtime uses the same Whisper large-v3-turbo Q8 model and word
alignment as the Mac. It opens PCM and IEEE-float WAV files, mixes channels to
mono, and converts the sample rate to 16 kHz. On first launch, download the Q8
model in the app. Choose a WAV, start transcription, and select **Detail** to
inspect each word's start and end. The screens are shared with the Mac;
`src/platformText.ts` holds the wording that differs. The portable distribution
needs the Evergreen WebView2 Runtime on the user's PC.

The package holds three programs:

- `madi-engine.exe` transcribes live meetings and files and separates speakers. It
  is `engine/metal/transcribe.zig` on the CPU backend and needs AVX2, FMA and F16C.
- `translate-engine.exe` (a binary in `engine/prebuilt/windows`) translates, corrects and summarizes.
- `madi-cpu.exe` decodes audio files, and transcribes them on older processors.

Live capture uses WASAPI in shared mode: the microphone and a loopback of the
default output devices (`crates/madi-platform/src/audio_capture/windows.rs`).

Build on Windows x64 with the repository Rust toolchain, MSVC build tools, Node,
Python 3 and Zig 0.17.1 on PATH (or set `ZIG`). From `apps/desktop`:

```powershell
npm ci
npm run tauri -- build --no-bundle
python ../../scripts/prepare_windows_cpu.py --package-host ../../target/release/madi-desktop.exe
```

The ZIP is written to `out/Madi-Windows-x64.zip`. Extract the entire directory
before launching Madi.exe. The build verifies hashes for the small model assets
and the OpenBLAS Windows DLL. First-run model installation verifies the larger
Q8 download separately.


### Automatic graphics on Windows

What an integrated chip can and cannot keep up with, in numbers from a real PC, is in the
[README](../../README.md#limits-on-integrated-graphics).

`madi-engine.exe` can run the Whisper encoder on any Direct3D 11 chip
(`engine/cpu/graphics.zig`, `encoder.hlsl`, `device_d3d11.c`). Windows reports
whether a chip shares the CPU's memory. An integrated chip qualifies when it can
borrow 2 GB of system memory, whatever its own memory; a discrete one needs 1.5 GB
of its own. Each qualifying chip encodes one real layer in several work-group
shapes, in single and half precision. Half precision covers 16 products at a time and
adds up in single. The result must agree with the CPU to 0.1%, and the fastest chip is used
only if it beats the CPU. A first start takes the first shape that is good enough, because
a driver can need many seconds to translate each one. It times the others on a second
device once nothing has been transcribed for ten seconds, and the next start uses the
fastest. That choice is remembered in
`%LOCALAPPDATA%\Madi\graphics.choice` until a chip or its driver changes. After a
device failure the window is encoded again on the CPU and the meeting continues.
The model that tells speakers apart in a live meeting runs on the chosen chip too. Its
first step runs on both processors, and the CPU keeps it if they differ by more than 5%.
`MADI_GRAPHICS` can be `off`, `integrated` or `external`.

A chip wins when it encodes a layer in less than twice the CPU's time and a whole window
in under two seconds, since that leaves the CPU to the translation. Only a chip is
remembered; when the CPU wins, the next start measures again.

`translate-engine.exe` chooses for itself. It leaves an integrated chip alone: speech
recognition keeps that busy for most of a meeting, and on an Iris Xe neither kept up when
both used it. `MADI_GRAPHICS=integrated` allows it anyway. It runs the first four layers of
the model on the CPU and on each discrete chip that has room for the whole model, and
compares the time for a caption: a prompt of 48 tokens and 20 more. A chip must agree with exact products to 1% and beat the CPU, which
translates with a quarter of its threads otherwise. The model is then loaded for the winner
only. After a device failure the CPU loads it and continues the same sentence. Its files are
`translation-graphics.*` in the same folder. The first start takes longer, because every
shader is compiled and measured before the translator is ready. Its work on a chip has a
lower priority than the speech engine's. The app starts it together with the recording.

The speech engine starts on the CPU at once and measures beside that. Its shaders ship
compiled: Windows' HLSL compiler takes 45 seconds for the eleven of them on a CI runner and
took minutes on a laptop. `engine/cpu/encoder.dxbc` holds the bytecode, which fits every
Direct3D 11 chip, and is built into `madi-engine.exe`. Each part carries a hash of
`encoder.hlsl`, its entry point and its shape (`engine/cpu/shaders.zig`). A part that is
missing, was made from another source or is refused by the driver is compiled on the PC and
kept as `shader-*.bin` in the same folder.

After a change to `encoder.hlsl`, the shapes or `madi_gfx_compile`, the Windows CI job fails
and offers the new bytecode as the artifact `encoder-dxbc`. Put that file in place of
`engine/cpu/encoder.dxbc`; CI compiles it again and accepts only the same bytes. On Windows,
`madi-engine.exe --compile-shaders engine/cpu/encoder.dxbc` writes it too.
`zig test engine/cpu/shaders.zig` checks the hashes on any computer.

While the engine measures the chips and loads the model onto one, the app shows **Preparing
graphics** with a gauge, on the start screen and beside a running meeting. Transcription
works meanwhile, on the CPU. The engine writes its percent to the file named by
`MADI_GRAPHICS_PROGRESS` (`crates/madi-platform/src/graphics_progress.rs`).

The app starts one engine when it opens (`crates/madi-platform/src/standby.rs`), and a
meeting with the same settings takes it over. `diagnostics.txt` in
`%LOCALAPPDATA%\Madi` records stages, seconds, exit codes and the time each piece of
audio took, and `graphics.txt` and `translation-graphics.txt` list
the chips, the measured times and the choice. Settings → Model → **Copy diagnostics**
copies them. None contains audio, file names, or transcripts. `madi-engine.exe --test-graphics` runs the same comparison on
invented numbers, without a model, for a layer of the encoder and for all layers of the
speaker model, and then goes through a first and a second start; CI runs it on Windows'
software renderer. For the
translation, `scripts/make_tiny_translation_model.py` writes a small invented model for
`translate-engine.exe <model> --test-graphics`.

To build the per-user installer, install NSIS 3 and add the installer argument
to the package step from `apps/desktop`:

```powershell
python ../../scripts/prepare_windows_cpu.py --package-host ../../target/release/madi-desktop.exe --installer ../../out/Madi-Setup-x64.exe
```

Setup installs Madi and the Start menu shortcuts for the current user and checks
for WebView2. If needed, the bundled Microsoft bootstrapper downloads Evergreen.
Microsoft replaces that file now and then. When `prepare_windows_cpu.py` reports a
SHA-256 mismatch for it, check the new file's Microsoft signature, then update the hash.
Uninstall through Windows Settings. Downloaded models are retained.
