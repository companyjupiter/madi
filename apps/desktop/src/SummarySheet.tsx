import { useEffect, useRef, useState } from 'react';
import { copySummary, type FileEdit, type FileSnapshot } from './files';
import './summary.css';

type Localize = (ko: string, en: string, ja?: string) => string;
type Props = { state: FileSnapshot; l: Localize; edit: (value: FileEdit) => void; close: () => void };

const clock = (value: number) => {
  const seconds = Math.max(0, Math.floor(value)), hours = Math.floor(seconds / 3600);
  const rest = [Math.floor(seconds / 60) % 60, seconds % 60].map(part => String(part).padStart(2, '0')).join(':');
  return hours ? `${hours}:${rest}` : rest;
};

export function SummarySheet({ state, l, edit, close }: Props) {
  const { summary } = state;
  const [copied, setCopied] = useState<FileSnapshot['summary']['sections'] | null>(null);
  const dialog = useRef<HTMLDialogElement>(null);
  const busy = summary.status === 'generating', ready = summary.status === 'ready';
  const done = summary.sections.length - summary.remaining;
  const generate = (minutes: number) => { setCopied(null); edit({ type: 'summarize', minutes }); };
  const opened = useRef(() => {});
  opened.current = () => { if (summary.status === 'idle') generate(summary.minutes); };
  useEffect(() => {
    if (dialog.current && !dialog.current.open) { dialog.current.showModal(); opened.current(); }
  }, []);
  return <dialog ref={dialog} className="summary-sheet" aria-labelledby="summary-title" onClose={close}>
    <header>
      <h2 id="summary-title">{l('요약', 'Summary', '要約')}</h2>
      <span className="summary-device">{l('온디바이스', 'On-device', 'オンデバイス')}</span>
      <button onClick={() => dialog.current?.close()}>{l('닫기', 'Close', '閉じる')}</button>
    </header>
    <div className="summary-controls">
      <div className="transcript-mode" role="group" aria-label={l('요약 구간', 'Summary interval', '要約の間隔')}>
        {[5, 10].map(minutes => <button key={minutes} aria-pressed={summary.minutes === minutes}
          onClick={() => { if (summary.minutes !== minutes) generate(minutes); }}>{l(`${minutes}분마다`, `Every ${minutes} min`, `${minutes}分ごと`)}</button>)}
      </div>
      {busy && <small role="status">{l(`${summary.sections.length}개 구간 중 ${done}개 완료`, `${done} of ${summary.sections.length} sections done`, `${summary.sections.length}区間中${done}区間完了`)}</small>}
    </div>
    <div className="summary-body" aria-busy={busy}>
      {summary.status === 'failed' ? <p role="alert">{l('요약 생성에 실패했습니다. 다시 시도하세요.', 'Could not generate the summary. Try again.', '要約を生成できませんでした。もう一度お試しください。')}</p>
        : summary.status === 'modelMissing' ? <p role="alert">{l('요약 모델이 없습니다 — 설정 › 번역에서 모델을 먼저 받으세요.', 'The summary model is missing — download it first in Settings › Translation.', '要約モデルがありません — 設定 › 翻訳でモデルをダウンロードしてください。')}</p>
        : summary.sections.map((section, index) => <section key={index}>
          <h3>{clock(section.start)} – {clock(section.end)}</h3>
          {section.text ? <ul>{section.text.split('\n').map(point => <li key={point}>{point.replace(/^- /, '')}</li>)}</ul>
            : <p className="summary-pending">{busy ? l('요약하는 중…', 'Summarizing…', '要約中…') : l('이 구간은 요약하지 못했습니다.', 'This section could not be summarized.', 'この区間は要約できませんでした。')}</p>}
        </section>)}
    </div>
    {state.archive.error && <p className="summary-error" role="alert">{state.archive.error}</p>}
    <footer>
      <button disabled={busy} onClick={() => generate(summary.minutes)}>{l('다시 생성', 'Regenerate', '再生成')}</button>
      <span className="review-spacer" />
      {state.archive.transcript && <button disabled={!ready || summary.saved} onClick={() => edit({ type: 'saveSummary' })}>
        {summary.saved ? l('저장됨', 'Saved', '保存済み') : l('전사 옆에 저장', 'Save beside transcript', '文字起こしと同じ場所に保存')}</button>}
      <button className="primary" disabled={!ready} onClick={() => {
        const { sections } = summary;
        void copySummary(state.generation).then(() => setCopied(sections), reason => console.error('summary copy', reason));
      }}>{ready && copied ? l('복사됨', 'Copied', 'コピー済み') : l('복사', 'Copy', 'コピー')}</button>
    </footer>
  </dialog>;
}
