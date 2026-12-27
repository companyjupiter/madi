<p align="center">
  <img src="logo_madi.png" alt="Madi" width="249">
</p>

<h1 align="center">Madi</h1>

<p align="center">
  <b>말을 내 컴퓨터 안에서 글로 옮깁니다.</b><br>
  macOS와 Windows용 데스크톱 앱입니다. 계정도, API 키도, 클라우드 처리도 없습니다.
</p>

<p align="center">
  <a href="https://github.com/companyjupiter/madi/releases/latest"><b>⬇&nbsp; Mac용 내려받기</b></a>
  &nbsp;·&nbsp; <a href="#windows"><b>Windows용 빌드</b></a>
  &nbsp;·&nbsp; <a href="docs/manual/ko/01-getting-started.md"><b>사용 설명서</b></a>
  &nbsp;·&nbsp; <a href="README.md"><b>English</b></a>
</p>

<p align="center">
  <a href="https://github.com/companyjupiter/madi/releases/latest"><img alt="최신 릴리스" src="https://img.shields.io/github/v/release/companyjupiter/madi?label=release"></a>
  <a href="https://github.com/companyjupiter/madi/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/companyjupiter/madi/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  <a href="LICENSE"><img alt="라이선스 Apache-2.0" src="https://img.shields.io/badge/license-Apache--2.0-blue"></a>
</p>

Mac과 Windows PC에서 회의를 실시간으로 받아쓰고, 화자를 구분하고, 번역하고 요약합니다. 두 버전은 하나의 [Tauri](https://tauri.app) 앱이며
같은 Whisper large-v3-turbo 모델을 씁니다.

## 지원 플랫폼

| | macOS | Windows |
|---|---|---|
| 컴퓨터 | Apple Silicon(M1 이상), macOS 14 이상 | x64 |
| 받는 방법 | [내려받기](https://github.com/companyjupiter/madi/releases/latest) 또는 Homebrew, Apple 공증 완료 | [소스에서 빌드](#windows), 설치 파일은 아직 없음 |
| 파일 전사 | 오디오, 영상 | WAV(PCM, float) |
| 단어 타임스탬프, 언어 자동 감지 | ✓ | ✓ |
| 실시간 전사(마이크, 시스템 오디오) | ✓ | ✓ |
| 화자 구분 | ✓ | ✓ |
| 자동 저장, 지난 회의, 내보내기 | ✓ | ✓ |
| 번역, 요약 | ✓ | ✓ |
| 줄 단위 오디오 재생 | ✓ | — |
| 앱 안에서 업데이트 | ✓ | — |
| 실행 장치 | Metal GPU | CPU(AVX2). 더 빠르면 음성 인식은 내장·외장 그래픽, 번역은 외장 그래픽 |

Windows 버전은 CI에서 테스트하지만, 여러 실제 PC에서는 아직 확인하지 않았습니다. 다음 계획은
[로드맵](ROADMAP.md)에 있습니다. Linux 버전은 시작하지 않았습니다.

## 설치

### macOS

```sh
brew install --cask companyjupiter/tap/madi
```

또는 [DMG를 내려받아](https://github.com/companyjupiter/madi/releases/latest)(약 43 MB) 열고
**Madi**를 응용 프로그램 폴더로 끌어다 놓습니다.

처음 실행하면 음성·화자 모델(약 975 MB)을 한 번 내려받습니다. 그다음부터 녹음하거나 파일을 놓으면
됩니다. 메모리는 8 GB면 충분합니다.

- **번역과 요약**은 별도 모델을 씁니다. 8 GB Mac은 1.3 GB, 16 GB 이상은 2.8 GB이며, 직접
  고를 때만 내려받습니다.
- **업데이트**는 앱의 **Madi → Check for Updates…**에서 받습니다.
- **0.4.1 이하를 쓰고 있다면** 새 버전을 한 번 직접 설치하십시오. 이전 앱은 스스로 교체하지
  못합니다.
- **삭제**하려면 `brew uninstall --cask madi`를 실행하거나 앱을 휴지통으로 옮깁니다.
  `~/Documents/madi`의 회의록은 남습니다.

### Windows

아직 공개된 설치 파일이 없습니다. x64 PC에서
[Windows 빌드 안내](apps/desktop/README.md#windows-x64-file-transcription)(영문)를 따라 포터블
ZIP이나 설치 프로그램을 만듭니다. 코드 서명이 없어 Windows 경고가 나올 수 있습니다.

1. ZIP 전체를 풀고 **Madi.exe**를 열거나, 설치 프로그램을 실행합니다. ZIP에는 Microsoft
   WebView2 Runtime이 필요하고, 설치 프로그램은 없을 때 함께 설치합니다.
2. 음성·화자 모델(약 975 MB)을 한 번 내려받습니다. 번역이 필요하면 번역 모델도 받습니다.
3. 녹음을 시작하거나 WAV 파일을 엽니다.

나머지는 설명서의 [Windows에서 쓰기](docs/manual/ko/08-windows.md)에 있습니다.

## Mac에서 할 수 있는 일

- **실시간 녹음:** 마이크, 시스템 오디오(Zoom, Teams, 브라우저), 또는 둘 다를 전사합니다.
- **파일 전사:** 오디오나 영상을 끌어다 놓습니다.
- **화자 구분:** 화자 이름을 한 번 바꾸면 전사문 전체에 적용됩니다.
- **교정:** 확실하지 않은 단어를 표시하고, 고친 내용을 다음 회의에 적용할 수 있습니다.
- **번역:** 한국어, 영어, 일본어, 중국어를 말하는 동안 옮기고, 다른 창 위에 자막으로 띄웁니다.
- **요약:** 끝난 전사문을 5분 또는 10분 단위로 정리합니다.
- **내보내기:** Markdown, SRT, VTT, 일반 텍스트, JSON.

앱은 한국어, 영어, 일본어로 쓸 수 있습니다. [설명서](docs/manual/ko/01-getting-started.md)는
중국어로도 있습니다.

## 프라이버시

오디오, 전사문, 번역, 요약은 내 컴퓨터에서 처리하고 보관합니다. 사용 정보를 수집하지 않습니다.
네트워크는 모델을 내려받을 때와 Mac에서 앱을 업데이트할 때만 씁니다. 자세한 내용은
[PRIVACY.md](PRIVACY.md)(영문)에 있습니다.

## 소스에서 빌드

Rust(`rust-toolchain.toml`의 버전을 rustup이 자동으로 고릅니다), Node 24 이상, Zig 0.17.1이
필요합니다.

**macOS**에는 Apple Silicon Mac, Xcode 명령줄 도구, `jq`도 필요합니다.

```sh
git clone https://github.com/companyjupiter/madi.git && cd madi
apps/macos/scripts/fetch_runtime_assets.sh
MADI_VERSION="$(cat VERSION)" MADI_BUILD=1 apps/desktop/scripts/make_release_app.sh out
open out/Madi.app
```

이 빌드의 서명은 내 Mac에서만 쓰는 용도입니다. 소스를 공개하지 않는
[사전 빌드 번역 엔진](engine/prebuilt/README.md)이 들어 있습니다.

**Windows**는 별도의 [빌드 안내](apps/desktop/README.md#windows-x64-file-transcription)(영문)를
따릅니다.

**테스트**는 두 시스템에서 모두 실행할 수 있습니다.

```sh
cargo test --locked
cd apps/desktop && npm ci && npm run test:ui
```

변경을 제안하는 방법은 [CONTRIBUTING.md](CONTRIBUTING.md)(영문)에 있습니다.

## 구성

| 부분 | 위치 | 하는 일 |
|---|---|---|
| 화면 | `apps/desktop/src` | 두 플랫폼이 함께 쓰는 React 화면 |
| 앱 호스트 | `apps/desktop/src-tauri` | Tauri 창, 메뉴, 명령 |
| 공통 로직 | `crates/` | `madi-core`는 전사문 규칙, `madi-platform`은 운영체제 연동, `madi-protocol`은 엔진 출력 해석 |
| Mac 음성 엔진 | `engine/metal` | Zig와 Metal, 화자 구분 포함 |
| Windows 음성 엔진 | `engine/cpu` | Mac 엔진과 같은 Zig 소스에 CPU 백엔드(`engine/metal/cpu_backend.zig`)와 인코더용 Direct3D 11 셰이더. 오디오 파일을 여는 부분은 이전 C++ 엔진 |
| 번역 엔진 | `engine/prebuilt` | Mac과 Windows용, 바이너리로 제공 |
| 1.0.0 이전 | `apps/macos` | 더는 배포하지 않는 SwiftUI 앱과, 지금도 Mac 앱을 배포하는 스크립트 |

음성 엔진은 별도 프로세스로 실행됩니다. M4 Pro에서 Mac 엔진의 최대 메모리는 1.05 GB이고,
LibriSpeech clean 단어 오류율은 2.17%, FLEURS 한국어 글자 오류율은 4.05%입니다. 명령줄 도구와
전체 측정 결과, 측정 방법은 [Mac 음성 엔진](docs/ENGINE_KR.md)에 있습니다.

## 문서

| 하고 싶은 일 | 문서 |
|---|---|
| 앱 사용 | [사용 설명서](docs/manual/ko/01-getting-started.md)(한국어, English, 日本語, 中文) |
| 도움 받기 | [SUPPORT.md](SUPPORT.md) |
| 보안 문제 제보 | [SECURITY.md](SECURITY.md) |
| 기여 | [CONTRIBUTING.md](CONTRIBUTING.md) · [GOVERNANCE.md](GOVERNANCE.md) · [CLA.md](CLA.md) · [AUTHORS.md](AUTHORS.md) |
| 앞으로의 계획 | [ROADMAP.md](ROADMAP.md) · [크로스 플랫폼 계획](docs/CROSS_PLATFORM.md) |
| 엔진 이해 | [Mac 음성 엔진](docs/ENGINE_KR.md) · [측정 기록](PERF_LOG.md) |
| 릴리스 | [docs/RELEASE.md](docs/RELEASE.md) |

## 버전 이력

Madi 1.0.0(2026년 12월)에서 SwiftUI 앱을 Tauri 앱으로 바꾸고, 자체 코드의 라이선스를
Apache-2.0으로 바꿨습니다. 릴리스별 변경 내용은 [CHANGELOG.md](CHANGELOG.md)(영문)에, 그 이전
버전은 [버전 이력](docs/VERSION_HISTORY_KR.md)에 있습니다.

## 라이선스

Madi 자체 코드는 1.0.0부터 [Apache License 2.0](LICENSE)입니다. 0.4.0과 0.4.1은
AGPL-3.0-only로 유지되고, 그 이전 리비전에는 라이선스가 없습니다. 이 라이선스는 “Madi”라는 이름,
로고, 앱 아이콘에는 적용되지 않습니다.

앱에 든 번역 엔진은 별도의 [무료 바이너리 라이선스](engine/prebuilt/LICENSE.md)를 따르는 별개
프로그램입니다. 그래서 배포 파일 전체가 오픈소스는 아닙니다. 정확한 경계는
[docs/PROVENANCE.md](docs/PROVENANCE.md)에 있습니다.

Madi는 OpenAI Whisper(MIT), WeSpeaker(Apache-2.0, 가중치 CC BY 4.0), Silero VAD(MIT), pyannote
segmentation-3.0(MIT), Dnotitia의 DNA3.0(Apache-2.0), Sparkle(MIT)을 사용합니다. Windows에서는
OpenBLAS(BSD-3-Clause)도 씁니다. 전체 고지는 [NOTICE](NOTICE)와
[THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)에 있습니다.
