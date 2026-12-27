import assert from 'node:assert/strict';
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
const { TranscriptEditor, TranscriptTranslation } = await server.ssrLoadModule('/src/TranscriptTranslation.tsx');
const text = key => key;
const elements = node => [node, ...[node?.props?.children].flat(Infinity).filter(child => child?.props).flatMap(elements)];
const find = (tree, type) => elements(tree).find(element => element.type === type);
const row = props => ({ value: 'Good morning.', edited: false, locked: false, label: 'Edit this translation', text, begin: () => {}, ...props });

test('a translation opens for editing from its button and by double-click', () => {
  let opened = 0;
  const tree = TranscriptTranslation(row({ begin: () => { opened += 1; } }));
  find(tree, 'button').props.onClick();
  find(tree, 'p').props.onDoubleClick();
  assert.equal(opened, 2);
});

test('the line still being recorded cannot have its translation edited', () => {
  let opened = 0;
  const tree = TranscriptTranslation(row({ locked: true, begin: () => { opened += 1; } }));
  assert.equal(find(tree, 'button').props.disabled, true);
  find(tree, 'p').props.onDoubleClick();
  assert.equal(opened, 0);
});

test('only a corrected translation is marked as edited', () => {
  const render = props => renderToStaticMarkup(createElement(TranscriptTranslation, row(props)));
  assert.doesNotMatch(render(), /transcript-edited/);
  assert.match(render({ edited: true }), /<span class="transcript-edited">Edited<\/span>/);
});

test('the shared editor saves with Command-Return and leaves with Escape', () => {
  const calls = [];
  const tree = TranscriptEditor({ editor: { current: null }, draft: 'Good', text, label: 'Edit this translation',
    change: value => calls.push(value), save: () => calls.push('save'), cancel: () => calls.push('cancel') });
  const area = find(tree, 'textarea');
  assert.equal(area.props['aria-label'], 'Edit this translation');
  const press = (key, metaKey = false) => area.props.onKeyDown({ key, metaKey, preventDefault() {} });
  area.props.onChange({ target: { value: 'Good day.' } });
  press('Enter');
  press('Enter', true);
  press('Escape');
  assert.deepEqual(calls, ['Good day.', 'save', 'cancel']);
});
