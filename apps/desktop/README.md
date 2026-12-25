# Madi desktop migration

This directory holds the Madi desktop app for both platforms. Since 1.0.0 the
published Mac app is built from it by `scripts/make_release_app.sh`, through
`apps/macos/scripts/madi_release.sh`. On Windows x64 it builds an app that
transcribes WAV files; see [below](#windows-x64-file-transcription).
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
summary/title, coach, calendar/voice identity, Windows live audio capture and
automatic updates remain incomplete. Do not distribute this debug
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
requests permission. The Windows discovery adapter is explicitly unsupported.
There are no
shell/filesystem/remote-origin capability grants or production mock fallbacks.

The macOS file chooser uses the original NSOpenPanel/UTType behavior. Native
drop events and the chooser stage a path in Rust; the UI receives only name and
size. Clearing selection does not delete the original file. The staged card and
CTA availability are implemented, with native interaction/visual validation
pending. Windows selection is not implemented. See
`docs/runtime/NATIVE_FILE_STAGING.md` for scope and the live Swift comparison.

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
dashboard or old design mockups. AppKit-resolved colors are recorded in
`design/parity/theme-reference.json`. On macOS, refresh them with:

```sh
python3 scripts/capture_theme_reference.py
python3 scripts/sync_desktop_resources.py
```

The old `design/gen_theme.py` must not be run: it overwrites adaptive colors.
Generated CSS is a reference for the captured OS, not a claim that Windows or
another macOS version renders identically.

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
inspect each word's start and end. The portable distribution needs the Evergreen
WebView2 Runtime on the user's PC.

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


### Automatic Intel and AMD graphics on Windows

For each transcription the sidecar enumerates local DXGI adapters, checks Direct3D
feature level 11 and compares a tiled compute shader with OpenBLAS on the same
576 × 1280 × 1280 projection. The check includes upload, dispatch and readback.
It selects the fastest qualifying Intel or AMD GPU if its median is at least
10% faster than the CPU and the results agree. Large linear projections can run
on the GPU. Smaller operations, alignment, and WAV preparation use the CPU.
A device or buffer failure recomputes the current projection on the CPU and
continues the file. The Q8 model download is shared by both paths.

After a WAV finishes, open **Madi Graphics Report** from the Start menu. The
report at `%LOCALAPPDATA%\Madi\graphics.txt` records the CPU vendor, selected
backend, adapter calibration and completed GPU model operations. The report
contains no audio, file name, or transcript.

To build the per-user installer, install NSIS 3 and add the installer argument
to the package step from `apps/desktop`:

```powershell
python ../../scripts/prepare_windows_cpu.py --package-host ../../target/release/madi-desktop.exe --installer ../../out/Madi-Setup-x64.exe
```

Setup installs Madi and the Start menu shortcuts for the current user and checks
for WebView2. If needed, the bundled Microsoft bootstrapper downloads Evergreen.
Uninstall through Windows Settings. Downloaded models are retained.
