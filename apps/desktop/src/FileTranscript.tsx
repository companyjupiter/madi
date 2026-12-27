import { windowsFileRuntime } from './bridge';
import { localized } from './platformText';
import { useEffect, useLayoutEffect, useMemo, useRef, useState, type CSSProperties, type ReactNode } from 'react';
import { interimBySpeaker, interimContinuation } from './previewText';
import { useShownInterim } from './useShownInterim';
import type { FileArtwork, FileEdit, FileSnapshot, LiveControl, TranscriptLine } from './files';
import { MiddleText } from './MiddleText';
import { hasReviewLinks, TranscriptLineText } from './TranscriptLineText';
import { TranscriptEditor, TranscriptTranslation } from './TranscriptTranslation';
import { useTranscriptFollow } from './useTranscriptFollow';
import './transcript.css';
import { usePreferences } from './preferences';
import { useCaptionControl } from './captions';
import { useLinePlayback } from './playback';
import { GraphicsGauge } from './GraphicsGauge';
import { LoadingDots, TranscriptStatus } from './TranscriptStatus';
import { SummarySheet } from './SummarySheet';
import { SpeakerPanel, speakerColor, timecode, UNKNOWN_SPEAKER } from './SpeakerPanel';
import { useWordReview, WordReviewPopover } from './ReviewPanel';
import { LiveControls, LiveMic, NativeSymbol, liveLabel } from './LiveControls';

type Props = { workspace: ReactNode; snapshot: FileSnapshot; artwork: FileArtwork | null; language: 'ko' | 'en' | 'ja'; text: (key: string) => string; reset: () => void; leave: (close?: boolean) => void; control: (command: LiveControl) => void; permission: (action: 'openSettings' | 'restart') => void; edit: (edit: FileEdit) => void; copy: (id: string) => void; rename: (speaker: number) => void };
function Icon({ name, size = 16 }: { name: string; size?: number }) {
  return <span aria-hidden className="asset-icon" style={{ width: size, height: size, maskImage: `url(/assets/${name}.svg)` }} />;
}

// This is the connected file-view candidate. AI tools,
// native visual parity and actual listen-review remain separate migration gates.
export function FileTranscript({ workspace, snapshot: state, artwork, language, text, reset, leave, control, permission, edit, copy, rename }: Props) {
  const { state: preferences, presentation: { contentMode: content, fontSize }, send } = usePreferences();
  const captions = useCaptionControl();
  const playback = useLinePlayback(state.generation);
  const setContent = (value: boolean) => send({ type: 'contentMode', value });
  // A null language edits the source line.
  const [editing, setEditing] = useState<{ id: string; language: string | null } | null>(null);
  const [draft, setDraft] = useState('');
  const editor = useRef<HTMLTextAreaElement>(null);
  const isLive = state.phase.kind === 'recording' || state.phase.kind === 'paused';
  const shownInterim = useShownInterim(state.partial, state.generation);
  const interimSuffix = shownInterim && state.lines.length ? interimContinuation(state.lines.slice(-3).map(line => line.text).join(' '), shownInterim) : '';
  const hasTranscript = state.lines.length > 0 || shownInterim.length > 0;
  const interim = interimSuffix ? interimBySpeaker(shownInterim, interimSuffix, state.partialSpeakers) : [];
  // Words of the last line's speaker, or of nobody known yet, continue that line.
  const continued = interim.length && [null, state.lines.at(-1)?.speaker].includes(interim[0].speaker) ? interim[0].text : '';
  const newTurns = continued ? interim.slice(1) : interim;
  const liveTail = (last: boolean) => last && continued ? <span className="transcript-live-tail">{' ' + continued}</span> : null;
  const [focusedLine, setFocusedLine] = useState<string | null>(null);
  const wordReview = useWordReview(state.reviewWords, state.generation, edit, id => { setFocusedLine(id); follow.jumpToLine(id); });
  const follow = useTranscriptFollow(state.lines, state.generation, isLive, editing !== null || Boolean(wordReview.current));
  const reviewVisible = !content && state.reviewWords.length > 0;
  const reviewCommand = useRef(playback.reviewCommand);
  useLayoutEffect(() => { reviewCommand.current = playback.reviewCommand; });
  useEffect(() => {
    reviewCommand.current({ type: 'visibility', visible: reviewVisible });
  }, [state.generation, reviewVisible, state.reviewWords.length]);
  useEffect(() => () => { reviewCommand.current({ type: 'visibility', visible: false }); }, []);
  useLayoutEffect(() => {
    if (playback.review.scrollTarget) { setFocusedLine(playback.review.scrollTarget); follow.jumpToLine(playback.review.scrollTarget); }
  }, [state.generation, playback.review.scrollTick]);
  const reviewIndex = Math.min(playback.review.barIndex, Math.max(0, state.reviewWords.length - 1));
  const l = (ko: string, en: string, ja = en) => liveLabel(language, ko, en, ja);
  const [summaryOpen, setSummaryOpen] = useState(false);
  useLayoutEffect(() => { setSummaryOpen(false); }, [state.generation]);
  const correcting = state.reconciling || state.languageCorrectionsPending > 0;
  const showFile = Boolean(state.fileName || (!state.live && state.phase.kind === 'processing') || (state.phase.kind === 'done' && state.lines.length));
  const waiting = !['idle', 'done', 'error'].includes(state.phase.kind);
  const lockedLine = isLive ? state.lines.at(-1)?.id : undefined;
  const busy = state.phase.kind === 'processing';
  const progress = state.chunksTotal > 0 ? Math.trunc(state.chunksDone / state.chunksTotal * 100) : null;
  const fileStatus = busy ? progress === null ? text('Transcribing…') : language === 'ko' ? `전사 중 · ${progress}%` : language === 'ja' ? `文字起こし中 · ${progress}%` : `Transcribing · ${progress}%` : state.sizeLabel;
  const multiSpeaker = newTurns.length > 0 || new Set(state.lines.map(line => line.speaker)).size > 1;
  const span = state.lines.length ? Math.max(0, state.lines.reduce((end, line) => Math.max(end, line.end), -Infinity) - state.lines.reduce((start, line) => Math.min(start, line.start), Infinity)) : 0;
  const name = (speaker: number) => speaker === UNKNOWN_SPEAKER ? '미확인' : state.speakerNames[speaker] ?? (state.speakerNumbers.numbers[speaker] ? `Speaker ${state.speakerNumbers.numbers[speaker]}` : language === 'ko' ? '화자분리중…' : language === 'ja' ? '話者分離中…' : 'Separating speakers…');
  const blocks = useMemo(() => {
    const result: Array<{ id: string; speaker: number; text: string; lines: TranscriptLine[] }> = [];
    const segmenter = new Intl.Segmenter(undefined, { granularity: 'grapheme' });
    let i = 0;
    while (i < state.lines.length) {
      const speaker = state.lines[i].speaker;
      const lines: TranscriptLine[] = [];
      let count = 0;
      const island = (index: number) => state.speakerIslandAbsorption && index > 0 && index + 1 < state.lines.length && state.lines[index].speaker !== speaker && state.speakerNumbers.numbers[state.lines[index].speaker] === undefined && state.lines[index - 1].speaker === speaker && state.lines[index + 1].speaker === speaker;
      while (i < state.lines.length && (state.lines[i].speaker === speaker || island(i)) && (!lines.length || (lines.length < 8 && count < 700))) {
        const line = state.lines[i++]; lines.push(line); count += Array.from(segmenter.segment(line.text)).length;
      }
      result.push({ id: lines.at(-1)!.id, speaker, text: lines.map(line => line.text).join(' '), lines });
    }
    return result;
  }, [state.lines, state.speakerNumbers, state.speakerIslandAbsorption]);
  useLayoutEffect(() => { setEditing(null); setFocusedLine(null); }, [state.generation]);
  useLayoutEffect(() => {
    if (editor.current) { editor.current.style.height = 'auto'; editor.current.style.height = `${editor.current.scrollHeight}px`; }
  }, [draft, editing, fontSize]);
  function beginEdit(line: TranscriptLine, translation: string | null = null) {
    if (line.id === lockedLine) return;
    setDraft(translation === null ? line.text : line.translations[translation]);
    setEditing({ id: line.id, language: translation });
  }
  function saveEdit() {
    if (editing) edit(editing.language === null ? { type: 'line', id: editing.id, text: draft } : { type: 'translation', id: editing.id, language: editing.language, text: draft });
    setEditing(null);
  }
  const editorProps = { editor, draft, change: setDraft, save: saveEdit, cancel: () => setEditing(null), text };
  const translationLabel = l('이 번역 편집', 'Edit this translation', 'この翻訳を編集');
  // Windows cannot play a line's audio yet.
  const playable = state.hasSourceMedia && !windowsFileRuntime;
  // Markdown does not record who wrote a translation, so a reopened meeting
  // reports every one as edited. Only this session's edits can be marked.
  const marksEdits = state.live !== null || state.hasSourceMedia;
  const speakerHeader = (speaker: number, line?: TranscriptLine) => {
    const expired = line && (state.lines.at(-1)?.end ?? 0) - line.end >= 300;
    const label = expired && speaker !== UNKNOWN_SPEAKER && !state.speakerNames[speaker] && !state.speakerNumbers.numbers[speaker] ? `Speaker ${speaker + 1}` : name(speaker);
    return <button className="transcript-speaker" onClick={() => rename(speaker)} disabled={speaker === UNKNOWN_SPEAKER} title={text('Click to name')}><i style={{ background: speakerColor(speaker) }} />{label}</button>;
  };
  const liveTurns = (className: string) => newTurns.map((turn, index) => <article key={`live-${index}`} className={className}>
    {turn.speaker !== null && speakerHeader(turn.speaker)}
    <p className="transcript-body transcript-live-tail">{turn.text}</p>
  </article>);
  return <main className="file-workspace">
    {!content && <WordReviewPopover review={wordReview} total={state.reviewWords.length} artwork={artwork} l={l} />}
    {summaryOpen && <SummarySheet state={state} l={l} edit={edit} close={() => setSummaryOpen(false)} />}
    <aside className="file-side-panel">
      <header className="file-side-header">
        <button onClick={() => leave()} title={text('Back to start')}><Icon name="chevron-left" size={22} /></button>
        <div className="wordmark" aria-label="Madi" />
        <button title={text('Settings (⌘,)')} onClick={() => window.dispatchEvent(new CustomEvent('madi-parity-intent', { detail: 'settings' }))}><Icon name="setting" size={22} /></button>
      </header>
      {showFile ? <div className="file-source-card">
        <Icon name="content" size={20} />
        <MiddleText className="file-source-name">{state.fileName || state.archive.transcript?.split(/[\\/]/).at(-1) || text('Meeting record')}</MiddleText>
        <span className="file-source-size">{fileStatus || (state.live ? timecode(state.live.seconds) : '')}</span>
        <button className="file-source-close" onClick={() => leave(true)} title={text('Close')}><Icon name="close" size={13} /></button>
      </div> : <LiveControls state={state} artwork={artwork} language={language} control={control} reset={reset} />}
      <LiveMic state={state} artwork={artwork} language={language} control={control} />
      <GraphicsGauge language={language} />
      <div className="file-side-rule" />
      <div className="file-side-scroll">
        <div className="file-total"><span>{timecode(state.live?.seconds ?? span)}</span><b>{text('Total time')}</b></div>
        <SpeakerPanel state={state} language={language} text={text} name={name} rename={rename} seek={follow.jumpToLine} />
      </div>
    </aside>
    <section className="transcript-pane" style={{ '--transcript-font-size': `${fontSize}px` } as CSSProperties}>
      <div className="transcript-toolbar">
        <button className="font-smaller" title={text('Smaller text')} onClick={() => send({ type: 'smallerText' })}>A</button>
        <span className="font-size">{Math.trunc(fontSize)}</span>
        <button className="font-larger" title={text('Larger text')} onClick={() => send({ type: 'largerText' })}>A</button>
        {Boolean(preferences.setup.translateTargets?.length) && <button className={`caption-toggle${captions.enabled ? ' active' : ''}`} aria-pressed={captions.enabled} onClick={captions.toggle} title={captions.enabled ? l('자막 오버레이 끄기', 'Turn off caption overlay') : l('자막 오버레이 — 화면 위 실시간 번역 자막 창', 'Caption overlay — a floating live-translation window')}><NativeSymbol artwork={artwork} name={captions.enabled ? 'captionOn' : 'caption'} /></button>}
        {!waiting && state.lines.length > 0 && <button className="summary-open" disabled={correcting} onClick={() => setSummaryOpen(true)}
          title={correcting ? l('전사 교정이 끝나면 요약할 수 있습니다', 'Available once transcript correction finishes', '文字起こしの補正が終わると要約できます') : localized('', l('회의 요약 — 이 Mac 안에서 생성합니다', 'Meeting summary — generated on this Mac', '会議の要約 — この Mac 上で生成します'), language)}>{l('요약', 'Summary', '要約')}</button>}
        <div className="transcript-mode" role="group" aria-label={text('Content: clean transcript · Detail: timecodes, confidence, overlap')}>
          <button aria-pressed={content} onClick={() => setContent(true)}>{text('Content')}</button>
          <button aria-pressed={!content} onClick={() => setContent(false)}>{text('Detail')}</button>
        </div>
      </div>
      {captions.failed && <div className="transcript-error" role="alert">{l('자막 창을 열 수 없습니다.', 'The caption window could not open.', '字幕ウィンドウを開けませんでした。')}</div>}
      {state.reconcileNote !== null && <div className="transcript-reconcile-bar">
        <NativeSymbol artwork={artwork} name="reconcileWand" className="reconcile-wand" />
        <span>{state.reconcileNote}</span><span className="review-spacer" />
        {state.hasSpeakerCorrections && <button onClick={() => edit({ type: 'revertReconcile' })}>{l('화자 교정 되돌리기', 'Undo speaker correction')}</button>}
      </div>}
      {reviewVisible && <div className="transcript-review-bar">
        <NativeSymbol artwork={artwork} name="reviewWarning" className="review-warning" />
        <span className="review-count">{l(`검토 필요 ${state.reviewWords.length}개`, `${state.reviewWords.length} to review`, `要確認 ${state.reviewWords.length}件`)}</span>
        <span className="review-current">· {state.reviewWords[reviewIndex].text}</span><span className="review-spacer" />
        <span className="review-index">{reviewIndex + 1}/{state.reviewWords.length}</span>
        {playable && <><button aria-pressed={playback.review.isListening} className={playback.review.isListening ? 'listening' : ''} onClick={() => playback.reviewCommand({ type: 'toggle' })} title={playback.review.isListening ? l('귀로 검토 멈춤', 'Stop listen-review') : l('저신뢰 단어 귀로 검토', 'Listen-review low-confidence words')}><NativeSymbol artwork={artwork} name={playback.review.isListening ? 'reviewPause' : 'reviewPlay'} /></button>{playback.review.isListening && playback.review.count > 0 && <span className="review-playing">{l(`재생 ${playback.review.index + 1}/${playback.review.count}`, `Playing ${playback.review.index + 1}/${playback.review.count}`, `再生 ${playback.review.index + 1}/${playback.review.count}`)}</span>}</>}
        <button title={l('이전 검토 단어', 'Previous flagged word')} onClick={() => playback.reviewCommand({ type: 'jump', delta: -1 })}><NativeSymbol artwork={artwork} name="reviewUp" /></button>
        <button title={l('다음 검토 단어', 'Next flagged word')} onClick={() => playback.reviewCommand({ type: 'jump', delta: 1 })}><NativeSymbol artwork={artwork} name="reviewDown" /></button>
      </div>}
      <div className={`transcript-reader${hasTranscript ? ' has-lines' : ''}${follow.badge.scrolled ? ' scrolled' : ''}`}>
      <div className="transcript-scroll" ref={follow.viewport}>
        <div className={`transcript-scroll-content${hasTranscript ? '' : ' empty-layout'}`} ref={follow.contents}>
        {state.lines.length === 0 ? shownInterim ? <><p className="transcript-body transcript-first-preview">{shownInterim}</p><div className="transcript-tail-clearance" /></> : state.phase.kind === 'error' ? <div className="transcript-error-empty" role="alert"><NativeSymbol artwork={artwork} name="warning" /><p>{state.phase.message}</p><div className="transcript-error-actions">
          {(state.permissionIssue === 'microphoneDenied' || state.permissionIssue === 'systemAudioDenied') && <button className="primary" onClick={() => permission('openSettings')}>{l('시스템 설정 열기', 'Open System Settings', 'システム設定を開く')}</button>}
          {(state.permissionIssue === 'systemAudioDenied' || state.permissionIssue === 'systemAudioRestartRequired') && <button className="primary" onClick={() => permission('restart')}>{l('Madi 다시 시작', 'Restart Madi', 'Madi を再起動')}</button>}
          {state.phase.message.includes('모델이 준비되지') && <button className="primary" onClick={() => window.dispatchEvent(new CustomEvent('madi-parity-intent', { detail: 'settings' }))}>{l('설정 열기', 'Open Settings')}</button>}
          <button onClick={reset}>{l('처음으로', 'Start over')}</button></div></div> : waiting ? <div className={`transcript-status${state.phase.kind === 'countingDown' ? ' countdown-status' : ''}`}><span>{state.phase.kind === 'countingDown' ? l(`곧 녹음이 시작됩니다 ${state.phase.remaining}`, `Recording starts in ${state.phase.remaining}`, `録音開始まで ${state.phase.remaining}`) : text('Your transcript will appear here shortly.')}</span><LoadingDots /></div> : <div className="transcript-empty"><strong>{text('Nothing was transcribed')}</strong><span>{text('No speech was recognized. Go back with ‹ and try again.')}</span></div> : <>
          {content ? <div className="transcript-blocks">{blocks.map(block => <article key={`block-${block.id}`} className="transcript-block" data-line-ids={block.lines.map(line => line.id).join(',')}>
            {multiSpeaker && speakerHeader(block.speaker)}
            <p className="transcript-body" onDoubleClick={() => setContent(false)}>{block.text}{liveTail(block.id === blocks.at(-1)?.id)}</p>
            {[...new Set(block.lines.flatMap(line => Object.keys(line.translations)))].sort().map(lang => <p className="transcript-translation" key={lang}>{block.lines.map(line => line.translations[lang]).filter(Boolean).join(' ')}</p>)}
          </article>)}{liveTurns('transcript-block')}</div> : <div className="transcript-details">{state.lines.map((line, index) => {
            const previous = state.lines[index - 1];
            const continuation = previous?.speaker === line.speaker && line.start - previous.end < 2.5;
            return <article key={line.id} data-line-id={line.id} className={`transcript-row${continuation ? ' continuation' : ''}${focusedLine === line.id || wordReview.current?.lineId === line.id ? ' review-focused' : ''}`}>
              <header className="transcript-row-header">
                {!continuation && <>{speakerHeader(line.speaker, line)}<time>{timecode(line.start, true)}</time>{playable && <button className={`transcript-line-play${playback.playingLine === line.id ? ' active' : ''}`} aria-pressed={playback.playingLine === line.id} title={l('이 구간 오디오 재생', 'Play this segment’s audio')} onClick={() => playback.toggle(line)}><NativeSymbol artwork={artwork} name={playback.playingLine === line.id ? 'linePause' : 'linePlay'} /></button>}{line.editedText !== null && <span className="transcript-edited">{text('Edited')}</span>}</>}
                <div className="transcript-actions">
                  <button title={text('Copy this line')} onClick={() => copy(line.id)}><Icon name="squares" /></button>
                  <button title={text('Edit this line')} disabled={line.id === lockedLine} onClick={() => beginEdit(line)}><Icon name="pen" /></button>
                </div>
              </header>
              {editing?.id === line.id && editing.language === null ? <TranscriptEditor {...editorProps} /> : <p className={`transcript-body${hasReviewLinks(line, preferences.settings.vadConfThreshold ?? .55) ? ' has-review-words' : ''}`} onDoubleClick={() => beginEdit(line)}><TranscriptLineText line={line} threshold={preferences.settings.vadConfThreshold ?? .55} review={wordReview.open} />{line.overlapSpeakers.map(speaker => <span key={speaker} className="transcript-overlap" style={{ color: speakerColor(speaker) }}>{l(`  ⟨+${name(speaker)} 겹침⟩`, `  ⟨+${name(speaker)} overlap⟩`, `  ⟨+${name(speaker)} 重なり⟩`)}</span>)}{liveTail(index === state.lines.length - 1)}</p>}
              {windowsFileRuntime && line.editedText === null && <div className="word-times" aria-label={l('단어별 시간', 'Word timestamps', '単語の時刻')}>
                {line.words.map(word => <span key={word.id}><b>{word.text}</b><small>{word.t0.toFixed(2)}–{word.t1.toFixed(2)} s</small></span>)}
              </div>}
              {Object.entries(line.translations).map(([lang, value]) => editing?.id === line.id && editing.language === lang
                ? <TranscriptEditor key={lang} {...editorProps} label={translationLabel} className="transcript-translation" />
                : <TranscriptTranslation key={lang} value={value} edited={marksEdits && line.editedTranslations.includes(lang)} locked={line.id === lockedLine} label={translationLabel} text={text} begin={() => beginEdit(line, lang)} />)}
              {Object.entries(line.staleTranslations).filter(([lang]) => !line.translations[lang]).map(([lang, value]) => <p className="transcript-translation stale" key={lang}>{value}</p>)}
            </article>;
          })}{liveTurns('transcript-row')}</div>}
          <TranscriptStatus value={state.status} language={language} generation={state.generation} />
          {state.phase.kind === 'error' && <div className="transcript-error" role="alert">{state.phase.message}</div>}
          <div className="transcript-tail-clearance" />
        </>}
        </div>
      </div>
      <button className={`transcript-follow-pill${!follow.badge.atBottom && follow.badge.unseen > 0 ? ' shown' : ''}`}
        tabIndex={!follow.badge.atBottom && follow.badge.unseen > 0 ? 0 : -1}
        aria-hidden={follow.badge.atBottom || follow.badge.unseen === 0} onClick={follow.jumpToTail}>
        {artwork && <span aria-hidden className="asset-icon" style={{ width: artwork.follow.width, height: artwork.follow.height, maskImage: `url(${artwork.follow.dataUrl})` }} />}
        {language === 'ko' ? `새 전사 ${follow.badge.unseen}` : language === 'ja' ? `新規 ${follow.badge.unseen}` : `${follow.badge.unseen} new`}
      </button>
      </div>
    </section>
    {!isLive && workspace}
  </main>;
}
