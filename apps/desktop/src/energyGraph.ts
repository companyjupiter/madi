import type { SpeakerActivity } from './files';

// Dot geometry and column shaping of the Swift EnergyArcView, for its 235-point
// wide side-panel column.
export const GRAPH = { width: 235, height: 64, pitch: 5.5, radius: 1.3 };
const LIVE_COLUMNS = 2;
type Energy = SpeakerActivity['energy'];
type Mix = Array<{ speaker: number; share: number }>;
export interface Dot { x: number; y: number; speaker: number | null; opacity: number }

function slices(length: number, count: number) {
  if (length <= count) return Array.from({ length }, (_, i) => [i, i + 1]);
  const stride = length / count;
  return Array.from({ length: count }, (_, i) => {
    const from = Math.trunc(i * stride);
    return [from, Math.min(length, Math.max(from + 1, Math.trunc((i + 1) * stride)))];
  });
}
// Ordinary speech keeps to the lower 60%, so the busiest moments stand out in
// height alone: colour already says who spoke.
function stretched(columns: number[]) {
  const sorted = [...columns].sort((a, b) => a - b);
  const at = (part: number) => sorted[Math.trunc((sorted.length - 1) * part)];
  const peak = sorted[sorted.length - 1], low = at(.1), high = Math.max(at(.85), low + .2);
  const unit = (value: number) => Math.max(0, Math.min(1, value));
  return columns.map(value => value <= high || peak - high < .03
    ? .12 + .48 * unit((value - low) / (high - low)) ** .7
    : .6 + .4 * unit((value - high) / (peak - high)) ** .9);
}
// Neighbouring columns bleed into each other, so a hand-off reads as a drift.
function blended(columns: Mix[]): Mix[] {
  return columns.map((_, i) => {
    const sums = new Map<number, number>();
    for (const [index, weight] of [[i - 1, .25], [i, .5], [i + 1, .25]]) {
      for (const entry of columns[index] ?? []) sums.set(entry.speaker, (sums.get(entry.speaker) ?? 0) + entry.share * weight);
    }
    const top = [...sums].sort((a, b) => b[1] - a[1] || a[0] - b[0]).slice(0, 2);
    const total = top.reduce((sum, entry) => sum + entry[1], 0);
    return top.map(([speaker, share]) => ({ speaker, share: share / total }));
  });
}
function column(x: number, height: number, dot: (row: number, ramp: number) => Pick<Dot, 'speaker' | 'opacity'>): Dot[] {
  const rows = Math.max(1, Math.trunc(height * GRAPH.height / GRAPH.pitch));
  return Array.from({ length: Math.min(rows, Math.trunc(GRAPH.height / GRAPH.pitch)) }, (_, row) => ({
    x, y: GRAPH.height - row * GRAPH.pitch - GRAPH.radius, ...dot(row, rows > 1 ? row / (rows - 1) : 1),
  }));
}
export function historyDots(energy: Energy, live: boolean): Dot[] {
  const width = GRAPH.width - (live ? (LIVE_COLUMNS + 1) * GRAPH.pitch : 0);
  const ranges = slices(energy.values.length, Math.trunc(width / GRAPH.pitch));
  if (ranges.length < 2) return [];
  const heights = stretched(ranges.map(([from, to]) => energy.values.slice(from, to).reduce((a, b) => a + b, 0) / (to - from)));
  const mix = blended(ranges.map(([from, to]) => energy.speakerMix.slice(from, to).flat()));
  const step = width / ranges.length;
  return heights.flatMap((height, i) => column(i * step + step / 2, height, (row, ramp) => {
    if (!mix[i].length) return { speaker: null, opacity: 1 };
    // Each dot is one speaker's pure colour and the ratio of dots follows the
    // shares. The golden-ratio stride is fixed per dot, so redraws do not flicker.
    const pick = (row * .6180339887 + i * .3819660113) % 1;
    const speaker = pick < mix[i][0].share || mix[i].length < 2 ? mix[i][0].speaker : mix[i][1].speaker;
    return { speaker, opacity: .3 + .7 * ramp };
  }));
}
/** Two columns at the right edge that follow the input level while recording. */
export function levelDots(level: number): Dot[] {
  const height = Math.max(0, Math.min(1, level * 2.6)) ** .45;
  return [height, height * .7].flatMap((value, i) => column(
    GRAPH.width - (LIVE_COLUMNS - i) * GRAPH.pitch + GRAPH.radius, value, (_, ramp) => ({ speaker: null, opacity: .45 + .55 * ramp })));
}
/** The line spoken at a point of the graph, or the one starting closest to it. */
export function lineAt<T extends { start: number; end: number }>(lines: T[], energy: Energy, fraction: number): T | undefined {
  const time = energy.spanStart + Math.max(0, Math.min(1, fraction)) * (energy.spanEnd - energy.spanStart);
  return lines.find(line => time >= line.start && time <= line.end)
    ?? lines.reduce<T | undefined>((best, line) => !best || Math.abs(line.start - time) < Math.abs(best.start - time) ? line : best, undefined);
}
