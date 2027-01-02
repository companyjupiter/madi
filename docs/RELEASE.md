# Madi — macOS release-candidate build & smoke checklist

The repeatable path to build a local `Madi.app`, and the smoke checklist a release
candidate must pass before distribution. All scripts live in `apps/macos/scripts/`
and resolve the repo root from their own location, so they run from anywhere.

Product identity (set by `apps/desktop/scripts/make_release_app.sh`): name **Madi**, bundle id
**`com.companyjupiter.madi`**, executable **Madi**.

---

## 1. Local build (unsigned / ad-hoc)

```sh
apps/macos/scripts/fetch_runtime_assets.sh   # once
MADI_VERSION="$(cat VERSION)" MADI_BUILD=1 apps/desktop/scripts/make_release_app.sh out   # → out/Madi.app
```

This builds the speech engine from source (Zig 0.17.1 + `xcrun metal`), builds the
Tauri app, adds Sparkle, and **ad-hoc** codesigns the result for local use. Put
`MADI_BUNDLE_TRANSLATE_ENGINES=0` in front for a source-only bundle: it omits the two
source-unavailable translation runners and their license file. Release builds
require the pair.

Canonical bundle layout it produces:

```
Madi.app/Contents/
  MacOS/Madi                     # the app
  MacOS/madi-audio-decode        # opens audio and video files (crates/madi-platform/native)
  MacOS/transcribe               # Zig/Metal speech engine
  MacOS/translate-engine-4b      # quality-profile LLM runner (prebuilt, engine/prebuilt/)
  MacOS/translate-engine-2b      # 8 GB realtime-profile LLM runner (prebuilt, engine/prebuilt/)
  Resources/LICENSE, NOTICE, THIRD_PARTY_LICENSES.md, TRANSLATE_ENGINE_LICENSE.md
  Resources/whisper.metallib     # sealed by the bundle signature
  Resources/assets-small/*.bin   # the 7 files the engine opens at runtime
  Frameworks/Sparkle.framework   # in-app updates
  Info.plist, Resources/AppIcon.icns
```

The large `model.safetensors` (speech) and the optional translate GGUF are **not**
bundled — they download on first run / on demand into Application Support.

### Asset policy (bundled vs downloaded)

| asset | size | policy |
|---|---|---|
| engine + metallib + 7 `.bin` assets | small | **bundled** (`scripts/prepare_desktop_runtime.mjs`, pinned in `design/parity/runtime-assets-reference.json`) |
| `translate-engine-{4b,2b}` (DNA3 runners) | ~1.5 MB each | **bundled in product releases** from `engine/prebuilt/` — separately licensed binaries built from the private `sovereignLLM` project, SHA-256 checked against `engine/prebuilt/MANIFEST.json`; omitted when `MADI_BUNDLE_TRANSLATE_ENGINES=0` |
| `model.q8.safetensors` (speech) | ~830 MB | **downloaded** first run, SHA-256 verified |
| `DNA3.0-2B…gguf` (8 GB LLM) | ~1.3 GB | **downloaded** on demand, SHA-256 verified |
| `DNA3.0-4B…gguf` (16 GB+ LLM) | ~2.8 GB | **downloaded** on demand, SHA-256 verified |

The seven `.bin` files are the ones `transcribe.zig` opens at runtime.
Weights/tokenizer JSON are `@embedFile`'d into the engine, not bundled.

## 2. Developer ID sign + notarize (distribution)

**Integrated into `madi_release.sh` (2026-09-01):** build/upload/publish
auto-detect signing. When BOTH a "Developer ID Application" identity (env
`SIGN_ID`, or the sole one in the keychain) AND notary credentials
(`NOTARY_PROFILE`, the `NOTARY_KEY`/`NOTARY_KEY_ID`/`NOTARY_ISSUER` API-key
triplet, or `APPLE_ID`+`TEAM_ID`+`APP_PW`) are present, the pipeline signs +
notarizes + staples the app (`sign_notarize.sh`) and then the DMG. Otherwise it
falls back to ad-hoc with a loud warning. Control with:

- `MADI_SIGNING=auto|adhoc|developer-id` (default auto; `developer-id` fails
  instead of falling back)
- `--require-notarized` — fail build/upload/publish unless notarization is
  available (recommended for real releases once credentials exist)

`plan --json` reports the resolved mode under `signing:{mode,reason}` and the
manifest records `signing` per artifact set; a cached artifact whose recorded
signing differs from the current environment is rebuilt, never reused.

One-time credential setup (owner-only — requires the Apple Developer account):

1. Apple Developer Program 가입 → Xcode/developer.apple.com에서 **Developer ID
   Application** 인증서 발급, 로그인 키체인에 설치.
2. App-specific password 발급(appleid.apple.com) 후:
   `xcrun notarytool store-credentials madi --apple-id <이메일> --team-id <TEAMID>`
   → 이후 릴리스는 `NOTARY_PROFILE=madi`만으로 동작.

Manual per-app invocation (what the pipeline calls internally):

```sh
SIGN_ID="Developer ID Application: NAME (TEAMID)" \
APPLE_ID="you@example.com" TEAM_ID="XXXXXXXXXX" APP_PW="app-specific-pw" \
  apps/macos/scripts/sign_notarize.sh path/to/Madi.app
# or, with a stored notarytool profile:
SIGN_ID="Developer ID Application: NAME (TEAMID)" NOTARY_PROFILE="madi" \
  apps/macos/scripts/sign_notarize.sh path/to/Madi.app
```

Required env: `SIGN_ID` always; then either `NOTARY_PROFILE`, or all of
`APPLE_ID` + `TEAM_ID` + `APP_PW`. Signs inner executables first, then the bundle,
verifies `--deep --strict`, notarizes, and staples.

## 3. DMG

```sh
apps/macos/scripts/make_dmg.sh path/to/Madi.app 1.0   # → Madi-1.0.dmg
```

Uses `create-dmg` if installed, else `hdiutil`. Staples the DMG too.

---

## Local S3 release (canonical path)

This CLI builds the Tauri application in `apps/desktop`. It refuses 0.x: that was the
retired SwiftUI app, and its source is at its release tags. The checked-in
Tauri configuration remains the isolated parity harness:
`apps/desktop/scripts/make_release_app.sh` derives the product name, bundle
identifier and version, and is the only supported way to build the product.
There is no offline or prerelease variant.

1.0.0 introduces a new Sparkle key because the one that signed 0.4.1 and earlier
is lost. Those apps cannot install an update in place. The feed marks every
release as informational for builds below 782, so Sparkle shows them a notice
that opens the GitHub release page, and the user installs the DMG once. Run
`promote-github` right after `publish`, or that page still offers the old version.
The older DMG check reads `latest.json` and needs no key.

From 1.0.0 on, Sparkle installs updates in place from the same feed, also through
**Check for Updates…** in the application menu. It only accepts an update that
keeps `SUPublicEDKey` and is signed with the matching private key.
`make_release_app.sh` copies the key, `verify_release_bundle.sh` requires it, and
`publish` stops if the signature does not match. `sparkle:version` is the build
number, so it must increase with every release.

The private key is in the login keychain of the release Mac (service
`https://sparkle-project.org`, account `ed25519`). Keep a copy outside that Mac:
export it with `generate_keys -x <file>`, store it in a password manager and
delete the file. Restore it with `generate_keys -f <file>`. The tool is in
`build/vendor/sparkle-<version>/bin`. Never replace the key again.

Zig 0.17.1 must be installed. `scripts/zig-path.sh` finds it; set `ZIG` if it is in
an unusual place.

**Prepare a fresh checkout once before the first `build` or `publish`.** The CLI runs the
tests before it builds anything, and the desktop tests need the engine and helper files in
`out/desktop-native`. Without them the run stops with `resource path
…/madi-audio-decode-aarch64-apple-darwin doesn't exist`. `prepare-native` builds the engine
too:

```sh
apps/macos/scripts/fetch_runtime_assets.sh
npm --prefix apps/desktop ci
npm --prefix apps/desktop run prepare-native
```

**Keep the release Mac unlocked until notarization ends.** While the screen is locked,
`notarytool` cannot read its profile from the login keychain. The build then stops after
signing, with `No Keychain password item found for profile: madi`, although the profile is
there. Unlock the screen and run the same command again. This check should print the history:

```sh
xcrun notarytool history --keychain-profile madi
```

Use `apps/macos/scripts/madi_release.sh` as the release entrypoint. It accepts
the exact subcommands below:

```sh
apps/macos/scripts/madi_release.sh plan 1.1.0 --json
apps/macos/scripts/madi_release.sh build 1.1.0 --json
apps/macos/scripts/madi_release.sh upload 1.1.0 --json
apps/macos/scripts/madi_release.sh publish 1.1.0 --json
apps/macos/scripts/madi_release.sh promote-github 1.1.0 --json
apps/macos/scripts/madi_release.sh prune 1.1.0 --dry-run --json
```

`plan` is read-only. `build` creates or reuses local artifacts. `upload`
publishes only the immutable versioned objects. `publish` is the one-command
local release path: it builds or reuses the local DMG, uploads the immutable S3
artifacts, and then advances `releases/index.json` and
`channels/<channel>/latest.json`. `promote-github` is the legacy path that
reuses an existing GitHub Release DMG asset before publishing to S3.

`prune <version>` retires every other published version. It refuses to run unless
the live `channels.stable` already is `<version>` (publish first), then rewrites
`releases/index.json` down to the versions a channel pointer still names
(stable/beta/rc) **before** deleting the other `releases/<v>/` prefixes —
including orphan directories that never made it into the index — and finally
invalidates the deleted objects' exact CDN paths, listed before deletion
(versioned objects are served `immutable`, so without it retired DMGs would stay
downloadable from the edge; wildcard invalidations are capped at 15 in progress
per distribution — the first real prune of 16 versions hit that — while exact
paths allow 3000). The distribution is found by the base URL's alias, or pinned with
`MADI_CLOUDFRONT_DISTRIBUTION_ID`; an invalidation failure is reported in the JSON
(`cdn.note`), never fatal. `--dry-run` emits the same JSON (`deleted`, `kept`,
`skipped` non-SemVer directories, index counts) without uploading, deleting, or
invalidating. The bucket is versioned, so deleted objects become non-current
versions that the owner can still restore; their public URLs answer 403.
`prune` skips the build gates. Every run keeps its own evidence directory,
`build/local-release/<version>/prune/<UTC stamp>-<apply|dry-run>-<pid>/`
(`prune.json`, `release-index.before.json` / `release-index.after.json`,
`deleted-keys.json`; the JSON's `runDir` names it), so a later dry run never
overwrites the record of an applied one.
The S3 work lives in `apps/macos/scripts/prune_s3_releases.sh`
(`tests/prune_s3_releases_test.sh`).

`apps/macos/scripts/release_local_free.sh` now acts as a compatibility wrapper:
default = `build`, `--upload` = `upload`, `--publish-local` = `publish`, and
`--publish` = `promote-github`.

The CLI accepts `--skip-tests`, `--beta-expiry YYYY-MM-DD`, and
`--json`. `--json` makes the command emit a single JSON object; all other logs
go to stderr. Build output lives under `build/local-release/<version>/`, and
the manifest is written to `build/local-release/<version>/manifest.json`.

The build flow validates shell files, runs the release script tests and the
Rust and interface tests, builds and checks the app bundle, creates lowercase
`madi-<version>-arm64.dmg` artifacts, and writes `SHA256SUMS.txt`. The script
records the current git SHA and dirty state in the manifest and reuses existing
artifacts only when the version, git SHA and checksums still
match. A dirty working tree forces a rebuild.

Local uploads use the credentials already available to the AWS CLI
(`aws configure`, AWS SSO, or environment credentials). The GitHub OIDC
`AWS_ROLE_ARN` path is used only by CI, not by local releases. Production
defaults are built in and can be overridden through environment variables:

```sh
MADI_RELEASE_BUCKET=devart-teamjupiter-downloads-artdapne2
MADI_RELEASE_PREFIX=madi
MADI_DOWNLOAD_BASE_URL=https://madi.devart.tv
```

The script always refreshes and verifies the seven runtime assets from the
pinned `runtime-assets/v1` archive before a new build. Set both
`MADI_RELEASE_ASSETS_URL` and `MADI_RELEASE_ASSETS_SHA256` only when
intentionally moving to a different immutable archive.

The engine build pins the app and transcription engine to the declared macOS
14.0 minimum, independent of the macOS/Xcode version on the build machine.
Bundle verification checks those executables and the optional translation
engine, rejecting a release if any of them targets a newer OS. This prevents
host-runner defaults from leaking into customer binaries.

Completed artifacts are retained. If an S3 or metadata update fails, rerun the
same command. `build` and `upload` reuse matching artifacts when the manifest is
still valid. `publish` keeps the lower-case S3 naming convention and refuses to
overwrite an existing version with different bytes. When reusing a
release root, the CLI removes any other DMG before upload. GitHub promotion
remains available only as the legacy `promote-github` path.

The in-app updater reads `channels/<MADIChannel>/latest.json` through CloudFront,
requires the schema-1 channel/version contract, pins DMG URLs to
`https://madi.devart.tv/releases/<version>/`, and verifies both byte size and
SHA-256 before opening a downloaded image. GitHub remains the human-facing
release/support page, not the binary update feed.

Madi also ships Sparkle 2 for one-click self-update. `make_release_app.sh` fetches the
pinned Sparkle binary distribution, embeds
`SUFeedURL=https://madi.devart.tv/channels/<channel>/appcast.xml`, and copies the
framework into `Contents/Frameworks`. `SUPublicEDKey` comes from
`apps/macos/scripts/sparkle-public-key`; override it with `SPARKLE_PUBLIC_ED_KEY` only for tests; never
rotate the Sparkle EdDSA key. During publish, `publish_s3_release.sh` writes
and uploads `channels/<channel>/appcast.xml`; pass `SPARKLE_PRIVATE_KEY_FILE` or
`SPARKLE_PRIVATE_KEY` so `sign_update` can add `sparkle:edSignature`. Set
`SPARKLE_ALLOW_UNSIGNED_APPCAST=1` only for local/mock tests; real `publish`
runs fail if Sparkle signing is unavailable. The legacy `latest.json`/manual-DMG
window remains as a fallback and integrity diagnostic path.

Normal versioned releases do not need CloudFront invalidation because the
versioned object paths are immutable and the metadata documents are served with
no-cache headers. This CLI refuses same-version replacement with different
bytes; any exceptional manual replacement would also require explicit cache
invalidation.

Treat `releases/index.json` and `channels/<channel>/latest.json` as single-writer
mutable metadata. The publisher uses read-modify-write semantics without a
lock, so run one publisher at a time.

### Windows test version

The CLI above releases the Mac app only. The Windows installer is built on the release Mac
from the same commit and added to the same GitHub Release. It is not on S3 or in the update
feed, and it is not code-signed. It needs NSIS (`makensis`), the Rust target
`x86_64-pc-windows-gnu` and a MinGW-w64 linker:

```sh
V="$(cat VERSION)"; HOST=target/x86_64-pc-windows-gnu/release/madi-desktop.exe
(cd apps/desktop && npm run tauri -- build --no-bundle --target x86_64-pc-windows-gnu --config "{\"version\":\"$V\"}")
python3 scripts/prepare_windows_cpu.py
python3 scripts/prepare_windows_cpu.py --package-host "$HOST" \
  --zip "out/Madi-$V-Windows-x64.zip" --installer "out/Madi-Setup-$V-x64.exe"
```

Name the asset `Madi-Setup-<version>-x64.exe`, call it a test version in the release notes, and
put its SHA-256 there. Publish the GitHub Release with the DMG in it as usual.

### Git tags

`publish` never touches GitHub, so it does not create the git tag. Tag
separately, as an annotated `v<version>` tag on the exact `gitSha` recorded in
`build/local-release/<version>/manifest.json`, and record the artifact sha256 in
the annotation so a released binary can be traced back to its source.

The tag sequence is therefore allowed to have gaps. `v0.1.3` does not exist and
should not be created: 0.1.3 and 0.1.4 were both built from `450e527`, so
`v0.1.4` already tags that tree and a second tag on the same commit would only
make `git describe` ambiguous.

### Retention: binaries may retire; provenance does not

After a stable publish, `madi_release.sh prune <version>` may remove superseded
binary objects from S3 and the active release index. It must not delete GitHub
Release notes or git tags. Tags are permanent source provenance; release notes,
publication dates, and checksums remain even when their DMGs are no longer an
active download. Historical tags that were removed before this policy are listed
below. Tags with an exact original commit were restored on 2026-09-23; entries
without an exact commit remain intentionally untagged:

| version | published | tag | commit | DMG sha256 (prefix) |
|---|---|---|---|---|
| 0.4.0 | 2026-09-16 | `v0.4.0` | `318f71ab5327` | `8205f2a4730b…` |
| 0.3.21 | 2026-09-08 | `v0.3.21` | `d43c1327d035` | `83b63b5d5cd2…` |
| 0.3.7 | 2026-09-03 | — | — | `47a94c2484df…` |
| 0.3.1 | 2026-09-02 | — | — | `2ca81846097b…` |
| 0.3.0 | 2026-08-31 | — | — | `b94cea410f8a…` |
| 0.2.0 | 2026-08-30 | `v0.2.0` | `8a921ea865a6` | `c9d566a2f557…` |
| 0.1.9 | 2026-08-11 | `v0.1.9` | `c0f4634d4714` | `6094da37690e…` |
| 0.1.8 | 2026-08-10 | `v0.1.8` | `1abc087f318f` | `15ceb2121119…` |
| 0.1.7 | 2026-08-04 | `v0.1.7` | `92b0dba892b1` | `1522671cece7…` |
| 0.1.6 | 2026-07-31 | `v0.1.6` | `f8f3dec5c53f` | `0c07417e325c…` |
| 0.1.5 | 2026-07-26 | `v0.1.5` | `6bd587e65628` | `ecffd72fcdc9…` |
| 0.1.4 | 2026-07-22 | `v0.1.4` | `450e5272637f` | `695e1b1c9b06…` |
| 0.1.3 | 2026-07-22 | — | — | `fb6f60651522…` |
| 0.1.2 | 2026-07-20 | `v0.1.2` | `f05397bafb1c` | `b45eb0fd34fa…` |
| 0.1.1 | 2026-07-20 | `v0.1.1` | `17f107c9e875` | `467d162d5abe…` |
| 0.1.0 | 2026-07-19 | `v0.1.0` | `ead0084e4b9e` | `1ebfb40a6934…` |

0.9.0 was an orphan S3 directory from the abandoned beta line (never indexed);
its release and tag had already been deleted on 2026-07-19.

---

## Release-candidate smoke checklist

Build a fresh bundle, then verify each item on a clean machine / clean App Support.

**Pre-flight (automated)**
- [ ] `cargo test --locked --workspace` and `npm --prefix apps/desktop run test:ui` are green.
- [ ] `bash -n apps/macos/scripts/*.sh` — all packaging scripts parse.
- [ ] `madi_release.sh build <version>` completes and prints `✅`; it runs `verify_release_bundle.sh` on the app.

**First launch (clean App Support: no `~/Library/Application Support/Madi/`)**
- [ ] App launches; **model setup gate** appears before any recording control is usable.
- [ ] Speech model downloads with visible progress; **cancel** leaves a recoverable
      "다운로드 시작" state (not a dead spinner); **retry** / re-download work.
- [ ] On a corrupt/size-mismatch model, the gate shows a SHA-256 failure and recovers on retry.
- [ ] After the model is ready, recording controls unlock.

**Core session**
- [ ] Microphone permission prompt appears on first capture; granting it works.
- [ ] Record (or drag-drop / replay a WAV) → live speaker-attributed transcript with timestamps.
- [ ] Export produces a `.md` with speaker labels + timecodes (and `.srt` where offered).
- [ ] Quit and relaunch → model is NOT re-downloaded (validity gate passes), prior data intact.

**Optional local intelligence (separate gate)**
- [ ] With the speech model ready but the optional LLM absent: transcription works;
      translate / summary / Q&A / AI-title are gated with a local-first "download the
      model in Settings" message (no account / API key / cloud).
- [ ] Install the optional model (Settings › 번역) → dependent actions become available.

**Signed build (if distributing)**
- [ ] `sign_notarize.sh` succeeds; `spctl -a -vvv --type exec Madi.app` accepts it.
- [ ] `make_dmg.sh` produces a stapled DMG that opens without a Gatekeeper warning.
- [ ] `Help → 업데이트 설치…` opens the Sparkle update flow; `appcast.xml` exists
      beside `latest.json` for the build channel and has a Sparkle EdDSA signature
      on production releases.

See [DEMO.md](DEMO.md) for a reproducible transcript/export proof to attach to a release.

---

## Runtime assets and storage

App releases are built and published from a release Mac with the CLI above. No GitHub
workflow builds a release. One workflow, `.github/workflows/publish-runtime-assets.yml`,
publishes the small-assets archive that every build downloads. It is run by hand.

Translation is bundled only as a complete engine pair. The pair is committed in
`engine/prebuilt/` (binaries only — the source lives in the private `sovereignLLM`
project; `apps/macos/scripts/update_translate_engines.sh` refreshes the folder and
its `SHA256SUMS` / `MANIFEST.json`), so local and CI builds need no configuration.

After a published stable release, `apps/macos/scripts/update_homebrew_cask.sh` writes the
new version and checksum into a checkout of `companyjupiter/homebrew-tap`
(`Casks/madi.rb`). Beta releases and release candidates do not change the tap.

To move to a different archive, create it from a validated engine workspace:

```sh
tar -czf madi-runtime-assets-v1.tar.gz -C engine/metal/assets \
  WHISPER_BPE.bin mel_filters.bin resnet34_diar.bin kaldi_melbank.bin \
  silero_vad.bin pyannote_osd.bin suppress_tokens.bin
shasum -a 256 madi-runtime-assets-v1.tar.gz
```

### S3 binary storage

DMGs are stored only in S3. GitHub Releases are optional legacy metadata and
S3 download links, not duplicate binary attachments. The runtime-assets workflow reads
these repository variables:

| repository variable | example |
|---|---|
| `AWS_REGION` | `ap-northeast-2` |
| `AWS_ROLE_ARN` | `arn:aws:iam::123456789012:role/madi-github-release` |
| `MADI_RELEASE_BUCKET` | `devart-teamjupiter-downloads-artdapne2` |
| `MADI_RELEASE_PREFIX` | `madi` (optional; this is the default) |
| `MADI_DOWNLOAD_BASE_URL` | `https://madi.devart.tv` |

The resulting layout is:

```text
s3://devart-teamjupiter-downloads-artdapne2/madi/
  runtime-assets/v1/madi-runtime-assets-v1.tar.gz
  releases/index.json
  releases/0.9.1/
    madi-0.9.1-arm64.dmg
    SHA256SUMS.txt
    release.json
  channels/beta/latest.json
  channels/stable/latest.json
```

Version paths are immutable: the publisher stores each object's SHA-256 in S3 metadata and
refuses to overwrite an existing key with different bytes. `publish` uploads all
versioned objects first and updates the small channel `latest.json` and
`releases/index.json` documents afterward. `upload` stores the versioned artifacts
without exposing them in either mutable document.

`releases/index.json` is the download site's source of truth. The publisher adds
the standard `macos-arm64` DMG with its object key, SHA-256, byte size, and first
publication timestamp. Republishing the same version replaces its entry instead
of duplicating it. A stable publication advances `channels.stable`; beta and RC
publications are added to the version list while leaving the stable pointer
unchanged. The first indexed publication must therefore use the stable channel.

Keep the bucket private and expose downloads through CloudFront with Origin
Access Control. Set the CloudFront origin path to `/<MADI_RELEASE_PREFIX>` (for
this deployment, `/madi`). `MADI_DOWNLOAD_BASE_URL` is the custom domain without
that storage prefix. This keeps S3 keys under `madi/` while customer-facing URLs
start directly at `/releases/` or `/runtime-assets/`.
The macOS updater checks `/channels/<channel>/latest.json`; the release index is
for catalog/download-site consumers and is not the updater endpoint.
The runtime asset variables can then point to, for example:

```text
MADI_RELEASE_ASSETS_URL=https://madi.devart.tv/runtime-assets/v1/madi-runtime-assets-v1.tar.gz
MADI_RELEASE_ASSETS_SHA256=<archive sha256>
```

GitHub Actions authenticates to AWS through OIDC, so no AWS access key is stored
in GitHub. The workflow uses the `release` environment; scope the IAM role trust
policy to this exact subject:

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": {
      "Federated": "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
    },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": {
        "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
        "token.actions.githubusercontent.com:sub": "repo:companyjupiter/madi:environment:release"
      }
    }
  }]
}
```

Attach only the S3 permissions needed by the release prefix:

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Action": ["s3:GetObject", "s3:PutObject"],
    "Resource": "arn:aws:s3:::devart-teamjupiter-downloads-artdapne2/madi/*"
  }]
}
```
