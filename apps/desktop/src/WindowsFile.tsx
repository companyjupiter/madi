import { useEffect, useRef, useState } from 'react';
import './windows-file.css';

type Locale = 'ko' | 'en' | 'ja';
const closeLabel = { ko: '닫기', en: 'Close', ja: '閉じる' };

function Icon({ name, size }: { name: string; size: number }) {
  return <span aria-hidden className="asset-icon" style={{ width: size, height: size, maskImage: `url(/assets/${name}.svg)` }} />;
}

export function WindowsNotice({ message, locale, close }: { message: string; locale: Locale; close: () => void }) {
  return <div className="windows-notice" role="alert"><span>{message}</span><button aria-label={closeLabel[locale]} onClick={close}><Icon name="close" size={13} /></button></div>;
}

// The Mac app asks for the name in a native alert.
export function WindowsRename({ current, text, save, close }: { current: string; text: (key: string) => string; save: (name: string) => void; close: () => void }) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [name, setName] = useState(current);
  useEffect(() => { dialog.current?.showModal(); }, []);
  return <dialog ref={dialog} className="windows-rename" aria-labelledby="windows-rename-title" onClose={close}>
    <form onSubmit={event => { event.preventDefault(); save(name); close(); }}>
      <h2 id="windows-rename-title">{text('Speaker name')}</h2>
      <p>{text('Applies to all of this speaker’s lines and exports.')}</p>
      <input autoFocus aria-labelledby="windows-rename-title" placeholder={text('Name (e.g. Alex)')} value={name} onChange={event => setName(event.target.value)} />
      <div><button type="button" onClick={close}>{text('Cancel')}</button><button className="primary">{text('Save')}</button></div>
    </form>
  </dialog>;
}
