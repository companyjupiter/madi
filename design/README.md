# Madi — 디자이너 워크플로 (Figma → 앱)

이 디렉터리가 디자이너와 코드 사이의 다리다. 디자이너는 Figma에서 값(색·폰트·간격·크기)과
화면 시안을 만들고, 엔지니어가 앱에 옮긴다.

- **값 변경**: `tokens.json`을 고치고, 같은 값을 `apps/desktop/src/theme.css`(색)와
  화면별 CSS에 반영한다. 자동 변환은 없다.
- **화면 변경**: Figma 시안을 보고 `apps/desktop/src`의 React 화면에 구현한다.

## 파일

| 파일 | 역할 |
|---|---|
| `tokens.json` | 디자인 값의 기준 — 색(화자 팔레트 8 + 시맨틱), 폰트 6, 간격, 크기, 라운드. 텍스트/배경 색은 `"semantic":"labelColor"` 등으로 **다크모드 자동적응**(NSColor), 브랜드/데이터 색은 고정 RGB. 외관은 시스템/라이트/다크 선택(설정) |
| `parity/` | 앱 동작을 비교하는 기준값. `parity/README.md` 참고 |
| `figma/main-recording.svg` | 메인 윈도(녹음 중) — 화자 라인 3종 + 겹침 마커 + 컨트롤바 |
| `figma/file-editor.svg` | **파일 전사 + 편집자 UI** — 내용/상세 토글, 내용모드 문단, 리뷰 바(상세), **편집 도구 패널**(토글+슬라이더), 타이튼 stat, 내보내기 |
| `figma/model-gate.svg` | 첫 실행 모델 다운로드 화면 |
| `figma/settings.svg` | 설정(Transcription 탭) |
| `figma/components.svg` | **컴포넌트 시트** — 팔레트 스와치(토큰명 라벨), TranscriptLine 해부도, 버튼 상태, 레벨미터 상태 + **편집자 컴포넌트 해부도**(viewMode 토글·Toggle on/off·Slider·Disclosure·리뷰 바·jump 하이라이트·타이튼 stat·확장 export, 각 상태별+토큰라벨) |

### 2026-06 추가된 편집자/리더 컴포넌트 (`file-editor.svg`)

이번 라운드 신규 UI. **모두 기존 시맨틱 토큰 재사용 — 새 토큰 0개.** 디자이너가
토큰만 바꾸면 이 컴포넌트들도 함께 리스타일된다. 동작·파라미터 정본은
`docs/EDITOR_FEATURES.md`(1.0.0 이전 앱 기준).

| 컴포넌트 | 쓰는 토큰 | 비고 |
|---|---|---|
| 내용/상세 토글 | `color.accent`, `font.status` | 기본=내용(평문). 일반인용 |
| 리뷰 바 (검토 N개 ▲▼) | `color.lowConf`, `font.status` | **상세 모드에서만** |
| 편집 도구 패널 (토글+슬라이더) | `color.accent`, `color.text*`, `font.status` | 사이드패널 DisclosureGroup |
| 타이튼 stat (✂︎ N컷·M초) | `color.accent`, `font.status` | 컷 있을 때만 |
| 내보내기 신규 항목 (.vtt/.csv/챕터) | 기존 메뉴 스타일 | export 메뉴 |

> **원칙(고정 계약):** 편집자 디테일은 상세 뷰 / 사이드패널 / export에만. **기본
> 내용(평문) 뷰는 건드리지 않는다.** 리디자인 시 이 격리를 유지할 것.

## 디자이너 온보딩 (이대로 전달)

1. **임포트**: Figma 새 파일 → 4개 SVG를 드래그&드롭. 모든 도형·텍스트가
   편집가능 레이어로 들어온다 (SVG `id` = 레이어 이름).
2. **토큰 등록**: `components.svg`의 스와치들을 Figma **Variables**로 등록
   (또는 Tokens Studio 플러그인 사용). 이름은 시트의 라벨 그대로:
   `color.speaker.0` … `color.accent`, `space.window=16`, `size.meterH=10` 등.
   **이 이름들이 코드와의 계약이다 — 이름을 바꾸면 매핑이 깨진다.**
3. **리디자인**: 화면 SVG들을 컴포넌트화해서 자유롭게. 단,
   - 색/폰트/간격은 **반드시 Variables를 참조** (raw 값 박지 말 것)
   - 새 시맨틱 색이 필요하면 추가하고 이름을 알려줄 것 (tokens.json에 추가)
4. **내보내기**: Tokens Studio → "Export to JSON" (또는 Variables를 수동
   정리). 엔지니어에게 전달.
5. 엔지니어: 전달받은 값을 `tokens.json`에 반영 → `apps/desktop/src/theme.css`와 화면별 CSS에 반영.

> Tokens Studio JSON과 우리 `tokens.json`의 스키마가 1:1은 아니다. 값만 옮겨 적으면
> 된다(토큰 수십 개 수준).

## 레이아웃 변경 (토큰 너머)

새 화면·재배치·신규 컴포넌트는 토큰으로 자동 반영되지 않는다:
1. 디자이너가 Figma 시안 완성 (기존 컴포넌트명 재사용 권장)
2. Figma **Dev Mode**로 스펙(간격·크기) 확인 가능하게 공유
3. 엔지니어(또는 Claude)가 `apps/desktop/src`의 React 화면으로 구현 — 시안 프레임 스크린샷/링크를
   이슈에 첨부하면 그대로 구현한다

## 검증

`npm --prefix apps/desktop run build`로 빌드하고 앱에서 밝은 화면과 어두운 화면을 모두 본다.
시각 회귀가 걱정되면 변경 전후 스크린샷을 비교한다. 지금은 수동이다.
