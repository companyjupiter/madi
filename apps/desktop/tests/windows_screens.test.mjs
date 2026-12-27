import assert from 'node:assert/strict';
import { after, test } from 'node:test';
import { readFileSync } from 'node:fs';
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
const { forWindows, shortcutKey } = await server.ssrLoadModule('/src/platformText.ts');
const { Gauge } = await server.ssrLoadModule('/src/GraphicsGauge.tsx');
const { ModelGate } = await server.ssrLoadModule('/src/ModelGate.tsx');
const { windowsFileArtwork, windowsModelArtwork, windowsSettingsArtwork } = await server.ssrLoadModule('/src/windowsArtwork.ts');
const tables = ['strings', 'settings-strings', 'model-strings'].map(name =>
  JSON.parse(readFileSync(resolve(import.meta.dirname, `../src/${name}.generated.json`), 'utf8')));

test('no shared sentence mentions a Mac, its keys or its Finder on Windows', () => {
  for (const table of tables) for (const [key, row] of Object.entries(table)) for (const language of ['ko', 'en', 'ja']) {
    const value = forWindows(key, row[language] ?? key, language);
    assert.doesNotMatch(value, /Mac|⌘|Finder|Metal|화면 기록|Screen Recording|画面収録|PC을/, `${language}: ${key}`);
  }
});

test('Windows wording keeps the placeholders and names the PC', () => {
  assert.equal(forWindows('Settings (⌘,)', '설정 (⌘,)', 'ko'), '설정 (Ctrl+,)');
  assert.equal(forWindows('x', '전사 내용은 이 Mac을 떠나지 않습니다.', 'ko'), '전사 내용은 이 PC를 떠나지 않습니다.');
  const [, , model] = tables;
  for (const key of Object.keys(model)) for (const language of ['ko', 'en', 'ja'])
    assert.deepEqual(forWindows(key, model[key][language], language).match(/\{\w+\}/g)?.sort(), model[key][language].replace(/[^{}]*\{ram\}[^{}]*/, '').match(/\{\w+\}/g)?.sort(), key);
  // {ram} was measured on a Mac, so Windows leaves it out.
  assert.doesNotMatch(forWindows('{profile} · {translationSize} download · measured runtime memory ~{ram} GB', '~{ram}', 'en'), /ram/);
});

test('the shared model screen draws with the Windows icons', () => {
  const snapshot = { revision: 1, required: { state: 'idle' }, translation: { state: 'idle' }, speakers: null, choice: null, variant: 'quality4B', translationEngineAvailable: true,
    memoryGb: 16, translationName: 'DNA 3.0 4B', translationRuntimeMemoryGb: '3.2', requiredSize: '1', translationSize: '2', transcriptionDownloadSize: '1', recommendedDownloadSize: '3' };
  const html = renderToStaticMarkup(createElement(ModelGate, { snapshot, artwork: windowsModelArtwork, language: 'en', send() {} }));
  assert.equal(html.match(/class="model-symbol"/g).length, 4);
});

test('the graphics gauge shows how far the preparation is and that nobody has to wait', () => {
  const html = renderToStaticMarkup(createElement(Gauge, { percent: 45, language: 'ko' }));
  assert.match(html, /그래픽 준비 중/);
  assert.match(html, /<progress max="100" value="45" aria-label="그래픽 준비 중">/);
  assert.match(html, /준비가 끝나기 전에도 전사할 수 있어요/);
});

test('recording shortcuts stay on the Command key outside Windows', () => {
  assert.equal(shortcutKey({ altKey: false, ctrlKey: false, metaKey: true }), true);
  assert.equal(shortcutKey({ altKey: false, ctrlKey: true, metaKey: false }), false);
});

test('Windows icons are complete SVG masks that survive an unquoted CSS url()', () => {
  for (const [name, symbol] of Object.entries({ ...windowsFileArtwork, ...windowsModelArtwork, ...windowsSettingsArtwork })) {
    assert.doesNotMatch(symbol.dataUrl, /[\s"'()]/, name);
    const svg = decodeURIComponent(symbol.dataUrl.replace('data:image/svg+xml,', ''));
    assert.match(svg, /^<svg [^>]*xmlns="http:\/\/www\.w3\.org\/2000\/svg"[^>]*>(<(path|circle) [^>]*\/>)+<\/svg>$/, name);
    assert.ok(symbol.width > 0 && symbol.height > 0, name);
  }
});
