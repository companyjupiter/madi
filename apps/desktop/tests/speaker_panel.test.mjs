import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { after, test } from 'node:test';
import { resolve } from 'node:path';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { createServer } from 'vite';
import react from '@vitejs/plugin-react';

const server = await createServer({
  configFile: false,
  root: resolve(import.meta.dirname, '..'),
  plugins: [react()],
  server: { middlewareMode: true, ws: false },
  appType: 'custom',
});
after(() => server.close());
// bridge.ts reads the page URL to detect its browser fixture.
globalThis.location ??= { search: '' };
const { SpeakerPanel } = await server.ssrLoadModule('/src/SpeakerPanel.tsx');
const { GRAPH, historyDots, levelDots, lineAt } = await server.ssrLoadModule('/src/energyGraph.ts');
const strings = JSON.parse(readFileSync(resolve(import.meta.dirname, '../src/strings.generated.json'), 'utf8'));

const energy = {
  values: Array.from({ length: 64 }, (_, i) => i < 32 ? 1 : i < 48 ? 0 : .4),
  speakerMix: Array.from({ length: 64 }, (_, i) => i < 32 ? [{ speaker: 2, share: 1 }] : i < 48 ? [] : [{ speaker: 0, share: .75 }, { speaker: 2, share: .25 }]),
  spanStart: 10, spanEnd: 74,
};
const activity = {
  speakersFound: 2,
  shares: [{ speaker: 2, seconds: 65, fraction: .65 }, { speaker: 0, seconds: 34.9, fraction: .349 }, { speaker: 255, seconds: .1, fraction: .001 }],
  energy,
};
const names = { 0: 'Speaker 1', 2: 'Kim <PM>', 255: '미확인' };
const state = { speakerActivity: activity, lines: [], live: null, phase: { kind: 'done' } };
const render = (value, language = 'en', separated = true) => renderToStaticMarkup(createElement(SpeakerPanel, {
  state: { ...state, ...value }, language, separated, text: key => strings[key][language],
  name: speaker => names[speaker], rename: () => {}, seek: () => {},
}));

test('speakers are listed longest first with time and percent', () => {
  const html = render({});
  assert.match(html, /<h2>2 speakers<\/h2>/);
  const rows = [...html.matchAll(/<li>.*?<span>(.*?)<\/span>.*?<time>(.*?)<\/time><b>(.*?)<\/b><\/li>/g)].map(row => row.slice(1));
  assert.deepEqual(rows, [['Kim &lt;PM&gt;', '1:05', '65%'], ['Speaker 1', '0:34', '35%'], ['미확인', '0:00', '0%']]);
  assert.equal((html.match(/flex-grow:/g) ?? []).length, 3);
});

test('the unknown bucket cannot be renamed', () => {
  const buttons = [...render({}).matchAll(/<button([^>]*)>/g)].map(match => match[1].includes('disabled'));
  assert.deepEqual(buttons, [false, false, true]);
});

test('without speaker separation only the graph is shown', () => {
  const html = render({}, 'en', false);
  assert.doesNotMatch(html, /speaker-panel|Speaker 1/);
  assert.match(html, /<svg/);
});

test('the heading follows the interface language and the speaker count', () => {
  const one = { speakerActivity: { ...activity, speakersFound: 1 } };
  const none = { speakerActivity: { ...activity, speakersFound: 0 } };
  assert.deepEqual(['ko', 'en', 'ja'].map(language => render(one, language).match(/<h2>(.*?)<\/h2>/)[1]), ['화자 1명', '1 speaker', '話者 1名']);
  assert.deepEqual(['ko', 'en', 'ja'].map(language => render(none, language).match(/<h2>(.*?)<\/h2>/)[1]), ['화자', 'Speakers', '話者']);
});

test('before any speech only a recording shows the graph', () => {
  const empty = { speakerActivity: { speakersFound: 0, shares: [], energy: { values: [], speakerMix: [], spanStart: 0, spanEnd: 0 } } };
  assert.doesNotMatch(render(empty), /<svg|speaker-share/);
  assert.match(render(empty), /The flow appears once speech accumulates/);
  const live = { ...empty, phase: { kind: 'recording' }, live: { meter: 0 } };
  assert.equal((render(live).match(/<circle/g) ?? []).length, 2);
  assert.doesNotMatch(render({ ...live, phase: { kind: 'flushing' } }), /<svg/);
});

test('graph columns stay inside the panel and leave room for the live level', () => {
  const still = historyDots(energy, false), live = historyDots(energy, true);
  assert.equal(new Set(still.map(dot => dot.x)).size, 42);
  assert.equal(new Set(live.map(dot => dot.x)).size, 39);
  const edge = Math.min(...levelDots(1).map(dot => dot.x));
  assert.ok(Math.max(...live.map(dot => dot.x)) + GRAPH.radius < edge - GRAPH.radius);
  for (const dot of [...still, ...levelDots(5)]) {
    assert.ok(dot.x >= GRAPH.radius && dot.x <= GRAPH.width - GRAPH.radius);
    assert.ok(dot.y >= GRAPH.radius && dot.y <= GRAPH.height - GRAPH.radius);
  }
});

test('graph colours show who spoke and silence stays a neutral floor dot', () => {
  const dots = historyDots(energy, false);
  const columns = Map.groupBy(dots, dot => dot.x);
  const [first, silent, last] = [0, 26, 41].map(i => [...columns.values()][i]);
  assert.ok(first.every(dot => dot.speaker === 2));
  assert.deepEqual(silent.map(dot => dot.speaker), [null]);
  assert.ok(first.length > last.length && last.length > silent.length);
  const mixed = [...columns.values()].slice(34).flat();
  assert.ok(mixed.filter(dot => dot.speaker === 0).length > mixed.filter(dot => dot.speaker === 2).length);
  assert.ok(mixed.some(dot => dot.speaker === 2));
});

test('a click finds the line spoken then, or the closest one', () => {
  const lines = [{ id: 'a', start: 10, end: 20 }, { id: 'b', start: 40, end: 74 }];
  assert.equal(lineAt(lines, energy, 0).id, 'a');
  assert.equal(lineAt(lines, energy, 1).id, 'b');
  assert.equal(lineAt(lines, energy, (22 - 10) / 64).id, 'a');
  assert.equal(lineAt(lines, energy, (36 - 10) / 64).id, 'b');
  assert.equal(lineAt([], energy, .5), undefined);
});
