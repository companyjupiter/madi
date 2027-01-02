# Cross-platform product plan

Madi must support Windows, macOS, and Linux. macOS has the full product. Windows
x64 has live meetings, speaker labels, translation and WAV files. Linux has not started. Cross-platform support needs
explicit platform boundaries instead of ad-hoc conditionals.

The [Tauri migration plan](TAURI_MIGRATION_PLAN.md) defines the current migration
sequence: preserve the existing product UI and UX, deliver macOS and Windows
first, and retain Linux as a later target. It includes parity gates and the
Windows engine dependencies that must be resolved before product completion.

## Current support

| Layer | Current implementation | Portability status |
| --- | --- | --- |
| Engine contract | CLI arguments plus STREAM stdin/stdout events | Mostly portable contract |
| macOS engine | Zig + Metal/MSL + MPS + Accelerate | macOS Apple Silicon only |
| Windows engine | `engine/cpu`: the `engine/metal` Zig sources on a CPU backend (AVX2), Direct3D 11 for the encoder. The older C++ engine with OpenBLAS decodes files and serves processors without AVX2 | Windows x64; also builds for Linux and macOS without graphics |
| Windows translation engine | `engine/prebuilt/windows`, a binary: the CPU, or Direct3D 11 on a discrete chip where that is faster | Windows x64 |
| Windows CUDA engine | `engine/cuda`: Zig CUDA code loading `nvcuda.dll` | Not built or integrated |
| Linux engine | None selected | Needs CUDA and/or CPU backend |
| Desktop app | Tauri (`apps/desktop`, `crates/`) with Core Audio and ScreenCaptureKit on macOS, WASAPI on Windows | macOS: full product. Windows: no line playback, WAV files only |
| macOS packaging | `.app`, codesign, notarization, DMG | Published |
| Windows packaging | Portable ZIP and per-user NSIS installer | The installer is published as a test version, unsigned. The ZIP is built from source |
| Dashboard | Vite web dashboard | Portable as web UI |

## Target architecture

```text
app shell / CLI
  -> audio adapter
  -> engine launcher
  -> stable engine event protocol
  -> selected engine backend
       - macOS: Metal
       - Windows: CPU, with Direct3D 11 for the encoder when faster
       - Linux: CUDA and/or CPU fallback
```

The engine event protocol should remain backend-neutral. App code should not
know whether the engine process is Metal, CUDA, Vulkan, or CPU; it should only
know the executable path, model path, asset root, stream roots, and event schema.

## Platform requirements

### macOS

- Keep the existing Apple Silicon Metal path working.
- Keep Developer ID packaging until a replacement app shell exists.
- Preserve current live meeting capture behavior.

### Windows

Done: the engine is built into the app, a ZIP and an installer can be built, the
model is stored under `%APPDATA%\Madi`, and the Mac's screens work with WASAPI
capture, speaker labels, translation, summaries and native Windows dialogs. Still open:

- Check it on real Intel, AMD and NVIDIA PCs.
- Sign the download.
- Keep up with live translation on integrated graphics
  ([measured limits](../README.md#limits-on-integrated-graphics)).
- Open compressed audio and video, and play a line's audio.
- Run the decoder on graphics chips as well.

### Linux

- Add a Linux engine backend, preferably CUDA first and CPU fallback second.
- Use PulseAudio, PipeWire, or ALSA through a portable audio layer.
- Provide AppImage, deb/rpm, or tar artifacts.
- Define model/cache locations under XDG directories.

## Implementation milestones

1. Stabilize the backend-neutral engine contract.
2. Split engine builds by backend name, for example:
   - `sovereign-engine-metal`
   - `sovereign-engine-cuda`
   - `sovereign-engine-cpu`
3. Introduce a cross-platform app/audio shell or CLI launcher.
4. Add platform-specific model/cache directory handling.
5. Add CI build validation for macOS, Windows, and Linux.
6. Add release packaging for each supported OS.

## Open issues

- #99 tracks the cross-platform product goal.
- #100 tracks engine backend abstraction.
- #101 tracks the portable app/audio shell.
- #102 tracks Windows/Linux build and package validation.
