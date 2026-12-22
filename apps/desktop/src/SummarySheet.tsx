import { useEffect, useRef, useState } from 'react';
import { copySummary, type FileEdit, type FileSnapshot, type SummaryTemplate, type SummaryView } from './files';
import './summary.css';

type Localize = (ko: string, en: string, ja?: string) => string;
type Props = { state: FileSnapshot; l: Localize; edit: (value: FileEdit) => void; close: () => void };

// ContentView.summarySheet. Slides, recap cards and Q&A are not migrated.
export function SummarySheet({ state, l, edit, close }: Props) {
  const { summary } = state;
  const [view, setView] = useState<SummaryView>('overall');
  const [copied, setCopied] = useState<string | null>(null);
  const dialog = useRef<HTMLDialogElement>(null);
  const current = summary[view];
  const busy = summary.overall.kind === 'generating' || summary.speakers.kind === 'generating';
  const generate = (target: SummaryView, template: SummaryTemplate | null = null) => edit({ type: 'summarize', view: target, template });
  const show = (target: SummaryView) => {
    setView(target);
    if (summary[target].kind === 'idle') generate(target);
  };
  const opened = useRef(show); opened.current = show;
  useEffect(() => {
    if (dialog.current && !dialog.current.open) { dialog.current.showModal(); opened.current('overall'); }
  }, []);
  const templates: Array<[SummaryTemplate, string, string]> = [
    ['meeting', l('회의', 'Meeting', '会議'), l('요약 · 액션 · 결정', 'Summary · actions · decisions', '要約 · アクション · 決定')],
    ['lecture', l('강의', 'Lecture', '講義'), l('요약 · 핵심 요점 · 용어', 'Summary · key points · terms', '要約 · 要点 · 用語')],
    ['interview', l('인터뷰', 'Interview', 'インタビュー'), l('요약 · 문답 · 후속 조치', 'Summary · Q&A · follow-ups', '要約 · 問答 · フォローアップ')],
  ];
  const views: Array<[SummaryView, string]> = [['overall', l('전체', 'Overall', '全体')], ['speakers', l('화자별', 'By speaker', '話者別')]];
  return <dialog ref={dialog} className="summary-sheet" aria-labelledby="summary-title" onClose={close}>
    <header>
      <h2 id="summary-title">{l('회의 요약', 'Meeting summary', '会議の要約')}</h2>
      <span className="summary-device">{l('온디바이스', 'On-device', 'オンデバイス')}</span>
      <button onClick={() => dialog.current?.close()}>{l('닫기', 'Close', '閉じる')}</button>
    </header>
    <div className="summary-controls">
      <div className="transcript-mode" role="group" aria-label={l('요약 보기', 'Summary view', '要約の表示')}>
        {views.map(([value, label]) => <button key={value} aria-pressed={view === value} onClick={() => show(value)}>{label}</button>)}
      </div>
      <select aria-label={l('요약 형식', 'Summary template', '要約の形式')} value={summary.template ?? 'meeting'} disabled={busy}
        onChange={event => generate(view, event.target.value as SummaryTemplate)}>
        {templates.map(([value, label]) => <option key={value} value={value}>{label}</option>)}
      </select>
      <small>{templates.find(([value]) => value === (summary.template ?? 'meeting'))?.[2]}</small>
    </div>
    <div className="summary-body" aria-live="polite" aria-busy={current.kind === 'generating'}>
      {current.kind === 'ready' ? <p>{current.text}</p>
        : current.kind === 'failed' ? <p role="alert">{l('요약 생성에 실패했습니다. 다시 시도하세요.', 'Could not generate the summary. Try again.', '要約を生成できませんでした。もう一度お試しください。')}</p>
        : current.kind === 'modelMissing' ? <p role="alert">{l('요약 모델이 없습니다 — 설정 › 번역에서 모델을 먼저 받으세요.', 'The summary model is missing — download it first in Settings › Translation.', '要約モデルがありません — 設定 › 翻訳でモデルをダウンロードしてください。')}</p>
        : <div className="summary-busy"><span className="workspace-spinner" aria-hidden />
          <span>{l('로컬 LLM이 요약을 생성하는 중…', 'The local LLM is writing the summary…', 'ローカル LLM が要約を生成中…')}</span>
          <small>{l('전사 내용은 이 Mac을 떠나지 않습니다.', 'The transcript never leaves this Mac.', '文字起こしの内容がこの Mac の外に出ることはありません。')}</small></div>}
    </div>
    {state.archive.error && <p className="summary-error" role="alert">{state.archive.error}</p>}
    <footer>
      <button disabled={busy} onClick={() => generate(view)}>{l('다시 생성', 'Regenerate', '再生成')}</button>
      <span className="review-spacer" />
      {view === 'overall' && state.archive.transcript && <button disabled={current.kind !== 'ready' || summary.saved} onClick={() => edit({ type: 'saveSummary' })}>
        {summary.saved ? l('저장됨', 'Saved', '保存済み') : l('전사 옆에 저장', 'Save beside transcript', '文字起こしと同じ場所に保存')}</button>}
      <button className="primary" disabled={current.kind !== 'ready'} onClick={() => {
        if (current.kind !== 'ready') return;
        const { text } = current;
        void copySummary(state.generation, view).then(() => setCopied(text), reason => console.error('summary copy', reason));
      }}>{current.kind === 'ready' && copied === current.text ? l('복사됨', 'Copied', 'コピー済み') : l('복사', 'Copy', 'コピー')}</button>
    </footer>
  </dialog>;
}
