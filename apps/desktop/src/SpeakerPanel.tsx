import { useMemo } from 'react';
import type { FileSnapshot } from './files';
import { GRAPH, historyDots, levelDots, lineAt, type Dot } from './energyGraph';
import { liveLabel } from './LiveControls';

type Props = {
  state: Pick<FileSnapshot, 'speakerActivity' | 'lines' | 'live' | 'phase'>;
  language: 'ko' | 'en' | 'ja'; text: (key: string) => string;
  // Windows has no speaker separation yet, so its single label means nothing.
  separated: boolean; name: (speaker: number) => string; rename: (speaker: number) => void; seek: (line: string) => void;
};
export const UNKNOWN_SPEAKER = 255;
const slot = (speaker: number) => ((speaker % 8) + 8) % 8;
export function speakerColor(speaker: number) { return `var(--speaker-${slot(speaker)})`; }
export function timecode(seconds: number, hours = false) {
  const value = Math.max(0, Math.trunc(seconds));
  return hours || value >= 3600 ? `${String(Math.trunc(value / 3600)).padStart(hours ? 2 : 1, '0')}:${String(Math.trunc(value / 60) % 60).padStart(2, '0')}:${String(value % 60).padStart(2, '0')}` : `${Math.trunc(value / 60)}:${String(value % 60).padStart(2, '0')}`;
}
function Dots({ dots }: { dots: Dot[] }) {
  return dots.map((dot, i) => <circle key={i} cx={dot.x} cy={dot.y} r={GRAPH.radius} opacity={dot.opacity} style={{ fill: dot.speaker === null ? 'var(--text-tertiary)' : speakerColor(dot.speaker) }} />);
}

export function SpeakerPanel({ state, language, text, separated, name, rename, seek }: Props) {
  const l = (ko: string, en: string, ja: string) => liveLabel(language, ko, en, ja);
  const { shares, energy, speakersFound: found } = state.speakerActivity;
  const live = state.live && (state.phase.kind === 'recording' || state.phase.kind === 'paused') ? state.live : null;
  // Snapshots arrive about 30 times a second while recording, each with a new
  // but usually equal graph.
  const key = JSON.stringify(energy);
  const history = useMemo(() => <Dots dots={historyDots(energy, live !== null)} />, [key, live !== null]);
  const percent = (fraction: number) => `${Math.round(fraction * 100)}%`;
  return <>
    {separated && shares.length > 0 && <section className="speaker-panel">
      <h2>{found === 0 ? l('화자', 'Speakers', '話者') : l(`화자 ${found}명`, `${found} speaker${found === 1 ? '' : 's'}`, `話者 ${found}名`)}</h2>
      <div className="speaker-share-bar" role="img" aria-label={text('Speaking share — by speaker')}>
        {shares.map(share => <i key={share.speaker} title={`${name(share.speaker)} · ${percent(share.fraction)}`} style={{ flexGrow: share.fraction, background: `var(--speaker-gradient-${slot(share.speaker)})` }} />)}
      </div>
      <ul className="speaker-share-list">{shares.map(share => <li key={share.speaker}>
        <button disabled={share.speaker === UNKNOWN_SPEAKER} onClick={() => rename(share.speaker)} title={share.speaker === UNKNOWN_SPEAKER ? undefined : `${name(share.speaker)} — ${text('Click to name')}`}>
          <i style={{ background: speakerColor(share.speaker) }} /><span>{name(share.speaker)}</span>
        </button>
        <time>{timecode(share.seconds)}</time><b>{percent(share.fraction)}</b>
      </li>)}</ul>
    </section>}
    <section className="energy-flow">
      <h2>{l('에너지 흐름', 'Energy flow', 'エネルギーの流れ')}</h2>
      {energy.values.length > 1 || live ? <>
        <div className="energy-graph" title={l('회의 에너지 흐름 — 발언 속도·겹침·침묵. 클릭하면 그 구간으로 이동합니다.', 'Meeting energy — pace, overlap, silence. Click to jump to that moment.', '会議のエネルギー — 発言の速さ・重なり・沈黙。クリックでその瞬間へ移動。')}
          onClick={event => {
            const box = event.currentTarget.getBoundingClientRect();
            const line = lineAt(state.lines, energy, (event.clientX - box.left) / box.width);
            if (line) seek(line.id);
          }}>
          <svg role="img" aria-label={l('에너지 흐름', 'Energy flow', 'エネルギーの流れ')} viewBox={`0 0 ${GRAPH.width} ${GRAPH.height}`}>{history}{live && <Dots dots={levelDots(live.meter)} />}</svg>
        </div>
        <div className="energy-times"><span>0:00</span><span>{timecode(energy.spanEnd - energy.spanStart)}</span></div>
      </> : <p>{l('발언이 쌓이면 흐름이 표시됩니다', 'The flow appears once speech accumulates', '発言がたまると流れが表示されます')}</p>}
    </section>
  </>;
}
