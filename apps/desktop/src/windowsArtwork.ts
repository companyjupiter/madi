// macOS supplies these as SF Symbols, which cannot ship on Windows. Same names
// and mask-image contract, drawn on a 16-point grid.
import type { FileArtwork } from './files';
import type { ModelArtwork } from './models';

type Symbol = { dataUrl: string; width: number; height: number };
function icon(body: string, size: number): Symbol {
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16" fill="none" stroke="#000" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round">${body}</svg>`;
  return { dataUrl: `data:image/svg+xml,${encodeURIComponent(svg).replace(/'/g, '%27').replace(/\(/g, '%28').replace(/\)/g, '%29')}`, width: size, height: size };
}
const play = '<path d="M5 3l8 5-8 5z" fill="#000"/>';
const pause = '<path d="M5.5 3.5v9M10.5 3.5v9" stroke-width="2.2"/>';
const warning = '<path d="M8 2l6.5 11.5h-13zM8 6.5v3M8 11.6v.1"/>';
const caption = '<path d="M2 3h12v8H8l-3 2.5V11H2zM4.5 6h7M4.5 8.4h4"/>';
const down = '<path d="M4 6.5l4 4 4-4"/>';
const translation = '<path d="M2 3.8h7M5.5 2.2v1.6M7.8 3.8c-.6 2.6-2.6 4.8-5.3 6M3.6 6c.9 1.8 2.4 3.1 4.3 3.9M8.4 13.8l2.9-7 2.9 7M9.4 11.5h3.8"/>';

export const windowsFileArtwork: FileArtwork = {
  follow: icon('<path d="M8 3v10M4 9l4 4 4-4"/>', 11),
  folder: icon('<path d="M1.8 4.2v8.6h12.4V5.6H8L6.4 4.2z"/>', 22),
  export: icon('<path d="M8 10V2M5 4.6L8 2l3 2.6M4.5 7H3v7h10V7h-1.5"/>', 13),
  play: icon(play, 12), cancel: icon('<path d="M4 4l8 8M12 4l-8 8"/>', 11), plus: icon('<path d="M8 3v10M3 8h10"/>', 11),
  warning: icon(warning, 24), micChevron: icon(down, 9),
  caption: icon(caption, 14), captionOn: icon(caption, 14),
  linePlay: icon(play, 10), linePause: icon(pause, 10),
  reconcileWand: icon('<path d="M3 13l7-7M11 2v3M9.5 3.5h3M13 7v2M12 8h2"/>', 13),
  reviewWarning: icon(warning, 12), reviewUp: icon('<path d="M4 9.5l4-4 4 4"/>', 11), reviewDown: icon(down, 11),
  reviewPlay: icon(play, 10), reviewPause: icon(pause, 10),
  reviewPrevious: icon('<path d="M9.5 4l-4 4 4 4"/>', 10), reviewNext: icon('<path d="M6.5 4l4 4-4 4"/>', 10),
};
export const windowsSettingsArtwork: Record<string, Symbol> = {
  recording: icon('<path d="M2 4.5h7M13 4.5h1M2 11.5h1M7 11.5h7"/><circle cx="11" cy="4.5" r="1.8"/><circle cx="5" cy="11.5" r="1.8"/>', 18),
  save: icon('<path d="M8 2v7M5 6.5L8 9.5l3-3M2.5 10v3.5h11V10"/>', 18),
  glossary: icon('<path d="M3 2.5h8.5a1.5 1.5 0 011.5 1.5v9.5H4.5A1.5 1.5 0 013 12zM3 12a1.5 1.5 0 011.5-1.5H13M6 5.5h4"/>', 18),
  translation: icon(translation, 18),
  model: icon('<path d="M8 1.8l5.5 3v6.4L8 14.2l-5.5-3V4.8zM2.5 4.8L8 8l5.5-3.2M8 8v6.2"/>', 18),
  arrow: icon('<path d="M3 8h10M9.5 4.5L13 8l-3.5 3.5"/>', 11),
  trash: icon('<path d="M3 4.5h10M6 4.5V2.8h4v1.7M4.3 4.5l.6 9h6.2l.6-9M6.7 7v4M9.3 7v4"/>', 13),
};
export const windowsModelArtwork: ModelArtwork = {
  header: icon('<path d="M2 7v2M4.5 5v6M7 3v10M9.5 5.5v5M12 4v8M14.2 7v2"/>', 38),
  required: icon('<path d="M2 7v2M4.5 5v6M7 3v10M9.5 5.5v5M12 4v8M14.2 7v2"/>', 18),
  translation: icon(translation, 18), error: icon(warning, 11),
  privacy: icon('<path d="M8 1.8l5 2v3.8c0 3.2-2.1 5.4-5 6.6-2.9-1.2-5-3.4-5-6.6V3.8zM6 8l1.6 1.6L10.4 6.4"/>', 12),
};
