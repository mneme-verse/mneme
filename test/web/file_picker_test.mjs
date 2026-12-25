import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

const root = path.resolve(import.meta.dirname, '..', '..');
const source = fs.readFileSync(
  path.join(root, 'web/mneme_file_picker.js'),
  'utf8',
);

function createEnv({ file = null } = {}) {
  const appended = [];
  const removed = [];

  class FakeInput {
    constructor() {
      this.type = '';
      this.accept = '';
      this.style = {};
      this.listeners = new Map();
      this.files = file ? [file] : [];
      this.parentNode = null;
    }

    addEventListener(type, fn) {
      this.listeners.set(type, fn);
    }

    click() {
      if (file) {
        const handler = this.listeners.get('change');
        if (handler) handler();
      } else {
        const handler = this.listeners.get('cancel');
        if (handler) handler();
      }
    }
  }

  const fakeDocument = {
    body: {
      appendChild(node) {
        node.parentNode = fakeDocument.body;
        appended.push(node);
      },
      removeChild(node) {
        node.parentNode = null;
        removed.push(node);
      },
    },
    createElement(tag) {
      assert.equal(tag, 'input');
      return new FakeInput();
    },
  };

  const sandbox = {
    document: fakeDocument,
    Uint8Array,
    Promise,
    Error,
  };
  sandbox.window = sandbox;
  vm.runInNewContext(source, sandbox);

  return { api: sandbox.MnemeFilePicker, appended, removed };
}

test('pickTextFile resolves with name and Uint8Array bytes', async () => {
  const payload = new Uint8Array([72, 105]);
  const { api, appended, removed } = createEnv({
    file: {
      name: 'poem.txt',
      size: payload.length,
      async arrayBuffer() {
        return payload.buffer;
      },
    },
  });

  assert.equal(api.isAvailable(), true);
  const result = await api.pickTextFile();
  assert.equal(result.name, 'poem.txt');
  assert.deepEqual(Array.from(result.bytes), [72, 105]);
  assert.equal(appended.length, 1);
  assert.equal(removed.length, 1);
});

test('pickTextFile resolves null on cancel and cleans up input', async () => {
  const { api, appended, removed } = createEnv({ file: null });
  const result = await api.pickTextFile();
  assert.equal(result, null);
  assert.equal(appended.length, 1);
  assert.equal(removed.length, 1);
});

test('pickTextFile rejects files larger than 5 MB', async () => {
  const { api, removed } = createEnv({
    file: {
      name: 'huge.txt',
      size: 6 * 1024 * 1024,
      async arrayBuffer() {
        return new ArrayBuffer(0);
      },
    },
  });
  await assert.rejects(() => api.pickTextFile(), /too large/i);
  assert.equal(removed.length, 1);
});
