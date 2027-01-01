# Contributing to Madi

Thanks for wanting to help. Madi is a local-first app for macOS and Windows: the whole
inference path runs on the user's computer with no account, no API key and no cloud processing. Contributions that
keep it that way are welcome. 한국어로 이슈와 PR을 작성하셔도 됩니다.

## Before you start
- **Bugs and ideas:** open an issue with the templates. For anything larger than a
  small fix, open an issue first so the approach can be agreed before you write it.
- **Security problems:** do not open a public issue. See [SECURITY.md](SECURITY.md).
- **License:** Madi is Apache-2.0. Every pull request also needs the
  [Contributor License Agreement](CLA.md) (one checkbox in the PR template),
  because the project plans paid features on top of the open code.

## Build and test
For Windows, follow [Windows x64 file transcription](apps/desktop/README.md#windows-x64-file-transcription).
The rest of this section is for macOS.

Requirements: an Apple Silicon Mac, macOS 14 or later, Xcode command-line tools
(`xcode-select --install`) and [Zig](https://ziglang.org) 0.17.1 (`brew install zig`).
The build accepts only the version in `.zigversion`. If yours differs, set `ZIG`
to the path of a matching compiler.

You also need Rust, Node 24 or newer and `jq`:

```sh
apps/macos/scripts/fetch_runtime_assets.sh   # once
MADI_VERSION="$(cat VERSION)" MADI_BUILD=1 apps/desktop/scripts/make_release_app.sh out   # → out/Madi.app
cargo test --locked
cd apps/desktop && npm ci && npm run test:ui
```

If you change the release scripts, also run `apps/macos/scripts/tests/madi_release_test.sh`.

The normal product bundle includes separately licensed prebuilt translate engines
from [`engine/prebuilt/`](engine/prebuilt/README.md). Set `MADI_BUNDLE_TRANSLATE_ENGINES=0`
in the build command above to leave them out. The speech model (~830 MB) is downloaded by the app on first launch,
not by the build. See [`docs/PROVENANCE.md`](docs/PROVENANCE.md).

## Where code goes
- Screens: TypeScript and React, in `apps/desktop/src`.
- Everything else in the app: Rust, in `crates/` and `apps/desktop/src-tauri`.
- Speech engine: Zig, in `engine/`.
- **Swift only in `crates/madi-platform/native`**, and only to call an Apple framework
  that Rust cannot reach, such as ScreenCaptureKit. Keep the logic in Rust. A new file
  there also goes into the lists in `crates/madi-platform/build.rs`.

Madi had a SwiftUI app until 1.0.0. It is retired and its source was removed, so do not
bring it back or add Swift for a new feature. CI rejects Swift files anywhere else. Some
documents still describe how that app worked; its source is in git history at `be03c97`.

## What a good pull request looks like
- **One change, explained.** Say what was wrong or missing, what you changed, and
  how you checked it.
- **Measure what you claim.** Performance, accuracy, latency and memory changes are
  kept only with a measurement. Put the numbers in the PR; changes that land are
  recorded in `PERF_LOG.md` (app + engine rounds) or the matching bench note.
  A lever that did not help is worth recording too.
- **Tests.** Logic that can run without UI belongs in `crates/madi-core` with a test
  next to it. `scripts/check_*_parity.py` compare the app's rules with results pinned in
  `design/parity`; change a pinned result only when the behavior is meant to change.
- **No new cloud dependency** in the core path, and no telemetry.
- **User-visible text** goes through the KO/EN/JA localisation helpers. Manual
  sections live in `docs/manual/<lang>/`; rebuild with `node docs/manual/build_index.mjs`.
- **Third-party code or weights:** name the source and license in the PR and add the
  notice to `NOTICE` and `THIRD_PARTY_LICENSES.md`.

## Releases
Maintainers cut releases with `apps/macos/scripts/madi_release.sh`
([docs/RELEASE.md](docs/RELEASE.md)). Older binaries may leave the active download
channel, but release notes and source tags are permanent provenance.
