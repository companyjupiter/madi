import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { after, test } from 'node:test';
import { resolve } from 'node:path';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { createServer } from 'vite';
import react from '@vitejs/plugin-react';

const root = resolve(import.meta.dirname, '..');
const server = await createServer({
  configFile: false,
  root,
  plugins: [react()],
  server: { middlewareMode: true, ws: false },
  appType: 'custom',
});
after(() => server.close());
// bridge.ts reads the page URL to detect its browser fixture.
globalThis.location ??= { search: '' };
const { PastMeetings } = await server.ssrLoadModule('/src/PastMeetings.tsx');
const { WorkspacePanel } = await server.ssrLoadModule('/src/WorkspacePanel.tsx');
const panel = createElement(WorkspacePanel, {
  state: { generation: 1, loading: false, autoSave: true, folder: '/tmp/meetings', folderName: 'meetings',
    entries: [{ id: 'a', name: 'Weekly sync.md', path: '/tmp/meetings/Weekly sync.md' }] },
  artwork: null, language: 'en', text: key => key, hasLines: false,
  open: () => {}, setAutoSave: () => {}, chooseFolder: () => {}, showStats: () => {}, exportFile: () => {},
});
const render = (props, child = panel) => renderToStaticMarkup(createElement(PastMeetings, { language: 'en', open: false, toggle: () => {}, ...props }, child));

test('past meetings are listed from the first screen once opened', () => {
  const closed = render();
  assert.match(closed, /aria-expanded="false"/);
  assert.doesNotMatch(closed, /Weekly sync\.md/);
  const open = render({ open: true });
  assert.match(open, /aria-expanded="true"/);
  assert.match(open, /Weekly sync\.md/);
});

test('the first-screen button is labelled in all three interface languages', () => {
  for (const [language, label] of [['ko', '지난 회의'], ['en', 'Past meetings'], ['ja', '過去の会議']]) {
    assert.ok(render({ language }).includes(`<span>${label}</span>`), language);
  }
});

test('nothing is shown without a workspace, as on Windows', () => {
  assert.equal(render({ open: true }, null), '');
});

test('Settings no longer offers the debug capture switch', () => {
  assert.doesNotMatch(readFileSync(resolve(root, 'src/SettingsWindow.tsx'), 'utf8'), /debugCapture|Debug capture/);
});
