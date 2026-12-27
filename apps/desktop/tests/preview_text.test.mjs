import assert from 'node:assert/strict';
import { after, test } from 'node:test';
import { resolve } from 'node:path';
import { createServer } from 'vite';

const server = await createServer({
  configFile: false,
  root: resolve(import.meta.dirname, '..'),
  server: { middlewareMode: true, ws: false },
  appType: 'custom',
});
after(() => server.close());
const { interimBySpeaker } = await server.ssrLoadModule('/src/previewText.ts');

test('without speaker labels the provisional text stays in one piece', () => {
  assert.deepEqual(interimBySpeaker('one two', 'one two', []), [{ speaker: null, text: 'one two' }]);
});

test('provisional text splits where the speaker changes', () => {
  const runs = [{ speaker: null, words: 1 }, { speaker: 0, words: 2 }, { speaker: 3, words: 2 }];
  assert.deepEqual(interimBySpeaker('a b c d e', 'a b c d e', runs), [
    { speaker: null, text: 'a' }, { speaker: 0, text: 'b c' }, { speaker: 3, text: 'd e' },
  ]);
});

test('runs still line up after committed words are cut and while text is being typed out', () => {
  const runs = [{ speaker: 0, words: 3 }, { speaker: 1, words: 3 }];
  assert.deepEqual(interimBySpeaker('a b c d', 'c d', runs), [{ speaker: 0, text: 'c' }, { speaker: 1, text: 'd' }]);
});
