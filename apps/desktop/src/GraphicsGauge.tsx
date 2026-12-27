import { useEffect, useState } from 'react';
import { graphicsProgress, watchGraphicsProgress, windowsFileRuntime } from './bridge';
import './windows-file.css';

type Locale = 'ko' | 'en' | 'ja';
const words = {
  title: { ko: '그래픽 준비 중', en: 'Preparing graphics', ja: 'グラフィックを準備中' },
  note: { ko: '준비가 끝나기 전에도 전사할 수 있어요', en: 'You can already transcribe', ja: '準備中でも文字起こしできます' },
};

export function Gauge({ percent, language }: { percent: number; language: Locale }) {
  return <div className="graphics-gauge">
    <div><span>{words.title[language]}</span><span>{percent}%</span></div>
    <progress max={100} value={percent} aria-label={words.title[language]} />
    <small>{words.note[language]}</small>
  </div>;
}

/** Shown while the Windows speech engine measures the graphics chip and loads the model onto it. */
export function GraphicsGauge({ language }: { language: Locale }) {
  const [percent, setPercent] = useState<number | null>(null);
  useEffect(() => {
    if (!windowsFileRuntime) return;
    let active = true;
    let unlisten: (() => void) | undefined;
    const receive = (value: number | null) => { if (active) setPercent(value); };
    // The gauge is only a hint, so a failure just leaves it out.
    void watchGraphicsProgress(receive).then(async cleanup => {
      if (!active) { cleanup(); return; }
      unlisten = cleanup; receive(await graphicsProgress());
    }).catch(() => receive(null));
    return () => { active = false; unlisten?.(); };
  }, []);
  return percent === null ? null : <Gauge percent={percent} language={language} />;
}
