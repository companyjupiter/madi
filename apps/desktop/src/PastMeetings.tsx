import type { ReactNode } from 'react';
import { liveLabel } from './LiveControls';

type Props = { language: 'ko' | 'en' | 'ja'; open: boolean; toggle: () => void; children: ReactNode };
/** The workspace panel as a first-screen picker; that screen has no room to dock it. */
export function PastMeetings({ language, open, toggle, children }: Props) {
  // Without a workspace (Windows) there is nothing to open.
  if (!children) return null;
  return <div className="past-meetings" data-picker>
    <button className="pill trigger" data-trigger="meetings" aria-expanded={open} aria-controls="picker-meetings" onClick={toggle}>
      <span>{liveLabel(language, '지난 회의', 'Past meetings', '過去の会議')}</span><span className={`chevron ${open ? 'up' : ''}`} aria-hidden />
    </button>
    {open && <div id="picker-meetings" className="past-meetings-panel">{children}</div>}
  </div>;
}
