import { windowsFileRuntime } from './bridge';

type Language = 'ko' | 'en' | 'ja';
// Sentences whose meaning differs on Windows; the rest only name the computer.
const sentences: Record<string, Record<Language, string>> = {
  'Show in Finder': { ko: '파일 탐색기에서 보기', en: 'Show in File Explorer', ja: 'エクスプローラーで表示' },
  'Open System Settings': { ko: 'Windows 설정 열기', en: 'Open Windows Settings', ja: 'Windows の設定を開く' },
  'Pick an audio or video file, or start recording now.': { ko: 'WAV 파일을 선택하거나, 바로 녹음을 시작해 보세요', en: 'Pick a WAV file, or start recording now.', ja: 'WAV ファイルを選ぶか、すぐに録音を始めましょう。' },
  'Choose file or drag & drop': { ko: 'WAV 파일 선택 또는 드래그 앤 드롭', en: 'Choose a WAV file or drag & drop', ja: 'WAV ファイルを選択またはドラッグ＆ドロップ' },
  'Input to record — a microphone, or system audio (Teams·Zoom·YouTube … whatever plays on the Mac). System audio asks for ‘Screen Recording’ permission on first use (audio only).': {
    ko: '녹음에 사용할 입력 — 마이크, 또는 시스템 오디오(Teams·Zoom·YouTube 등 PC에서 재생되는 소리).',
    en: 'Input to record — a microphone, or system audio (Teams·Zoom·YouTube … whatever plays on the PC).',
    ja: '録音する入力 — マイク、またはシステム音声（Teams・Zoom・YouTube … PC で再生される音声）。',
  },
  'System audio = whatever plays on the Mac (Teams·Slack·Zoom·YouTube …). Mic + system = online meetings (your voice + the other side). First use asks for Screen Recording permission.': {
    ko: '시스템 오디오 = Teams·Slack·Zoom·YouTube 등 PC에서 재생되는 소리. 마이크+시스템 = 온라인 회의(내 목소리 + 상대).',
    en: 'System audio = whatever plays on the PC (Teams·Slack·Zoom·YouTube …). Mic + system = online meetings (your voice + the other side).',
    ja: 'システム音声 = PC で再生される音声（Teams・Slack・Zoom・YouTube …）。マイク＋システム = オンライン会議（自分の声＋相手）。',
  },
  'System audio asks for ‘Screen Recording’ permission on first record (audio only; the screen is never saved).': {
    ko: '이어폰을 쓰면 상대 목소리가 마이크에 다시 들어가지 않아 더 정확해요.',
    en: 'With earphones, the other side does not reach your microphone again, so the transcript is more accurate.',
    ja: 'イヤホンを使うと相手の声がマイクに入り込まず、より正確になります。',
  },
  // Windows uses the small translation model whatever the memory.
  'Realtime-first for 8 GB Macs': { ko: '실시간 우선', en: 'Realtime-first', ja: 'リアルタイム優先' },
  'Realtime profile for 8 GB Macs': { ko: '실시간 최적화 프로필', en: 'Realtime profile', ja: 'リアルタイム最適化プロファイル' },
  // The memory figures were measured on a Mac.
  '{profile} · {translationSize} download · measured runtime memory ~{ram} GB': { ko: '{profile} · 다운로드 {translationSize}', en: '{profile} · {translationSize} download', ja: '{profile} · ダウンロード {translationSize}' },
  '{profile}. Downloaded on demand for local translation (KO·ZH·JA·EN) — measured memory about {ram} GB.': { ko: '{profile}. 로컬 번역(한·중·일·영)에 쓰며 필요할 때 내려받습니다.', en: '{profile}. Downloaded on demand for local translation (KO·ZH·JA·EN).', ja: '{profile}。ローカル翻訳（韓・中・日・英）用に、必要なときにダウンロードします。' },
  "Madi's native Zig/Metal engine · {requiredSize} download": { ko: 'Madi 독자 Zig 엔진 · 다운로드 {requiredSize}', en: "Madi's native Zig engine · {requiredSize} download", ja: 'Madi 独自の Zig エンジン · ダウンロード {requiredSize}' },
};

export function forWindows(key: string, value: string, language: Language): string {
  return sentences[key]?.[language] ?? value.replaceAll('Mac을', 'PC를').replace(/\bMac(s?)(?![a-z])/g, 'PC$1').replaceAll('⌘,', 'Ctrl+,');
}
/** Shared screens are written for the Mac; this is the wording for this computer. */
export const localized = (key: string, value: string, language: Language) => windowsFileRuntime ? forWindows(key, value, language) : value;
/** Ctrl on Windows, Command on the Mac, and nothing else held down. */
export const shortcutKey = (event: KeyboardEvent) => !event.altKey && (windowsFileRuntime ? event.ctrlKey && !event.metaKey : event.metaKey && !event.ctrlKey);
