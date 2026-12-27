import type { RefObject } from 'react';
import { windowsFileRuntime } from './bridge';

type EditorProps = {
  editor: RefObject<HTMLTextAreaElement | null>; draft: string; change: (draft: string) => void;
  save: () => void; cancel: () => void; text: (key: string) => string; label?: string; className?: string;
};
/** The Detail view's one in-place editor, shared by source lines and translations. */
export function TranscriptEditor({ editor, draft, change, save, cancel, text, label, className }: EditorProps) {
  return <><textarea autoFocus ref={editor} className={className} aria-label={label} value={draft} onChange={event => change(event.target.value)} onKeyDown={event => {
    if (event.key === 'Escape') { event.preventDefault(); cancel(); }
    if (event.key === 'Enter' && (windowsFileRuntime ? event.ctrlKey : event.metaKey)) { event.preventDefault(); save(); }
  }} /><div className="transcript-edit-actions"><button onClick={save}>{text('Save')}</button><button onClick={cancel}>{text('Cancel')}</button></div></>;
}

type Props = { value: string; edited: boolean; locked: boolean; label: string; text: (key: string) => string; begin: () => void };
/** A committed translation. Stale text is replaced by the model, so it never gets here. */
export function TranscriptTranslation({ value, edited, locked, label, text, begin }: Props) {
  return <div className="transcript-translation-row">
    <p className="transcript-translation" onDoubleClick={() => { if (!locked) begin(); }}>{value}</p>
    {edited && <span className="transcript-edited">{text('Edited')}</span>}
    <button className="transcript-translation-edit" title={label} aria-label={label} disabled={locked} onClick={begin}><span aria-hidden className="asset-icon" /></button>
  </div>;
}
