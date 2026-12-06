import type { Language, SetupState } from './bridge';
import type { ModelSnapshot, ModelCommand } from './models';
import './windows-file.css';

type Locale = 'ko' | 'en' | 'ja';
const strings = {
  ko: { model: '음성 모델 설치', download: '모델 다운로드', retry: '다시 시도', cancel: '취소', verify: '모델 확인 중…', file: 'WAV 파일 전사', open: 'WAV 파일 열기', start: '전사 시작', language: '음성 언어', auto: '자동 감지' },
  en: { model: 'Set up the speech model', download: 'Download model', retry: 'Retry', cancel: 'Cancel', verify: 'Verifying model…', file: 'Transcribe a WAV file', open: 'Open WAV file', start: 'Start transcription', language: 'Audio language', auto: 'Detect automatically' },
  ja: { model: '音声モデルの設定', download: 'モデルをダウンロード', retry: '再試行', cancel: 'キャンセル', verify: 'モデルを確認中…', file: 'WAVファイルの文字起こし', open: 'WAVファイルを開く', start: '文字起こしを開始', language: '音声の言語', auto: '自動検出' },
};

export function WindowsModelSetup({ state, locale, send }: { state: ModelSnapshot; locale: Locale; send: (command: ModelCommand) => void }) {
  const t = strings[locale];
  const download = state.required;
  const active = ['downloading', 'checking', 'verifying'].includes(download.state);
  return <main className="windows-file"><section>
    <h1>{t.model}</h1><p>Whisper large-v3 Turbo Q8 · {state.requiredSize}</p>
    {download.state === 'downloading' && <progress aria-label={t.download} max={1} value={download.value} />}
    {['checking', 'verifying'].includes(download.state) && <p role="status">{t.verify}</p>}
    {download.state === 'failed' && <p role="alert">{download.value}</p>}
    <button onClick={() => send(active ? { type: 'cancel' } : { type: 'start', value: 'transcriptionOnly' })}>{active ? t.cancel : download.state === 'failed' ? t.retry : t.download}</button>
  </section></main>;
}

export function WindowsFileSetup({ state, locale, picking, pending, pick, start, select, languageLabel }: {
  state: SetupState; locale: Locale; picking: boolean; pending: boolean; pick: () => void; start: () => void;
  select: (value: Language | null) => void; languageLabel: (value: Language) => string;
}) {
  const t = strings[locale];
  return <main className="windows-file"><section>
    <h1>{t.file}</h1>
    <label>{t.language}<select value={state.inputLanguage ?? ''} onChange={e => select((e.target.value || null) as Language | null)}>
      <option value="">{t.auto}</option>{(['Korean', 'English', 'Japanese', 'Chinese'] as const).map(language =>
        <option key={language} value={language}>{languageLabel(language)}</option>)}
    </select></label>
    <button data-action="open-wav" disabled={picking || pending} onClick={pick}>{t.open}</button>
    {state.stagedFile && <><p className="selected-wav">{state.stagedFile.name} · {state.stagedFile.sizeLabel}</p>
      <button className="primary" data-action="transcribe-wav" disabled={picking || pending} onClick={start}>{t.start}</button></>}
  </section></main>;
}
