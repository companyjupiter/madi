# Madi open-source launch kit

This page contains ready-to-publish launch copy and the final checks. Keep product claims aligned with [PRIVACY.md](../PRIVACY.md) and the mixed
distribution boundary in [docs/PROVENANCE.md](PROVENANCE.md).

## Canonical links

- Landing page: https://madi-apple-silicon.jupitersong47.chatgpt.site/
- Repository: https://github.com/companyjupiter/madi
- Latest release: https://github.com/companyjupiter/madi/releases/latest
- Korean README: https://github.com/companyjupiter/madi/blob/main/README_KR.md
- Contributing: https://github.com/companyjupiter/madi/blob/main/CONTRIBUTING.md

## Positioning

**One line:** Madi is an open-source, on-device transcription app for macOS and Windows.

**Short paragraph:** On a Mac, Madi records microphone or system audio and turns it into
live, speaker-aware transcripts, with local translation and summaries. On Windows x64 a
test version does the same with WAV files. Inference stays on the computer; the network
is used only for explicit model downloads and update checks.

**Windows limit:** until the Windows download is code-signed and checked on more PCs, say "test
version" wherever Windows is mentioned, and do not promise live translation on integrated
graphics ([limits](../README.md#limits-on-integrated-graphics)). The [platform table](../README.md#platforms) is the reference.

## X — English

Madi is now open source.

On Apple Silicon Macs: live transcription, speaker separation, translation and summaries.
On Windows x64: a test version of the same app. Nothing is sent to a cloud
processing service.

Apache-2.0 source, public roadmap, reproducible source-only build.

https://madi-apple-silicon.jupitersong47.chatgpt.site/

## X — Korean

Madi를 오픈소스로 공개했습니다.

Apple Silicon Mac에서 회의를 실시간 전사하고, 화자를 나누고, 번역과 요약까지 로컬에서
처리합니다. Windows x64용은 시험판입니다. 회의
내용을 클라우드 처리 서비스로 보내지 않습니다.

Apache-2.0 소스, 공개 로드맵, 재현 가능한 source-only 빌드.

https://madi-apple-silicon.jupitersong47.chatgpt.site/

## LinkedIn — Korean

Madi를 오픈소스로 공개합니다.

회의 도구가 편리해질수록 가장 민감한 대화가 외부 처리 경로에 들어가는 역설이
생깁니다. Madi는 그 경계를 반대로 설계했습니다. 마이크·시스템 오디오 캡처부터
실시간 전사, 화자 분리, 번역, 요약까지 Apple Silicon Mac 위에서 처리합니다. Windows
x64용은 시험판으로 내려받을 수 있습니다.

이번 공개에는 앱 소스만 올린 것이 아니라 다음 운영 표면도 함께 포함했습니다.

- Apache-2.0 애플리케이션 소스와 명시적인 바이너리 라이선스 경계
- 별도 번역 엔진을 제외하는 재현 가능한 source-only 빌드
- 개인정보·보안·거버넌스·지원·기여 가이드
- 고정된 GitHub Actions 의존성, CodeQL, dependency review, SPDX SBOM과 빌드 증명
- macOS와 Windows에서 실행하는 자동 테스트와 앱 빌드 검증

직접 써보고, 코드를 읽고, 개선에 참여해 주세요.

Landing: https://madi-apple-silicon.jupitersong47.chatgpt.site/
GitHub: https://github.com/companyjupiter/madi

## Hacker News

**Title:** Show HN: Madi – open-source, on-device meeting transcription

**Body:**

I built Madi, a desktop app that handles live transcription, speaker separation,
translation and summaries on Apple Silicon Macs. A Windows x64 version is
available as a test version. Meeting content is processed locally; network
access is limited to explicit model downloads and update checks.

The application source is Apache-2.0. Product release bundles may additionally include
small, separately licensed redistributable translation-engine binaries, and the repo
documents that boundary. `MADI_BUNDLE_TRANSLATE_ENGINES=0` builds an Apache-2.0-only app
bundle from the public tree.

The stack is Tauri (Rust and TypeScript) with a Zig engine: Metal on the Mac, CPU or
DirectCompute on Windows. The repository includes automated tests, license/provenance
documentation, and release supply-chain controls.

Source: https://github.com/companyjupiter/madi
Landing: https://madi-apple-silicon.jupitersong47.chatgpt.site/

Feedback on the local-first architecture, Metal/Zig implementation, and contributor
onboarding is especially welcome.

## GitHub Discussions — welcome

**Title:** Welcome to Madi Discussions

**Body:**

Madi is now open source. This is the place to compare local-first meeting workflows,
ask build or usage questions, propose product and engine ideas, and show what you have
built with Madi.

- Use **Q&A** for setup, build, and usage questions.
- Use **Ideas** for product, UX, Zig, Metal, and on-device inference proposals.
- Use **Show and tell** for workflows, integrations, benchmarks, and demos.
- Use GitHub Issues for reproducible bugs and scoped implementation work.
- Report security issues privately through the process in `SECURITY.md`.

Korean and English are both welcome. If you are new here, tell us what kind of
meeting workflow you want Madi to make possible.

## Launch gate

- [x] Public repository metadata and topics are set.
- [x] Source license and bundled-binary boundary are explicit.
- [x] Privacy, security, governance, support, roadmap, and contribution docs exist.
- [x] Source-only and standard application bundles build and verify.
- [x] Core, release-tooling, and dashboard checks pass.
- [x] Landing page and its 1200×630 Open Graph image are published.
- [x] CodeQL, dependency review, Dependabot, SBOM, and provenance workflows exist.
- [x] Launch-hardening pull request passes all required checks and is merged to `main`.
- [x] GitHub repository social preview uses `design/social/madi-open-graph.png`.
- [x] [Welcome post](https://github.com/companyjupiter/madi/discussions/16) is published in GitHub Discussions.
- [x] The published DMG (1.0.0 and later) is signed and notarized.
- [x] A Windows installer is published as a test version (1.1.0 and later).
- [ ] The Windows download is code-signed and checked on real Intel, AMD and NVIDIA PCs.
