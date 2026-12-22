import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

const root = path.resolve(import.meta.dirname, '..', '..');
const source = fs.readFileSync(
  path.join(root, 'web/mneme_audio_player.js'),
  'utf8',
);

function createEnv() {
  const revokedUrls = [];
  const createdUrls = [];
  const audioInstances = [];

  class FakeBlob {
    constructor(parts, options) {
      this.parts = parts;
      this.type = options?.type;
    }
  }

  class FakeAudio {
    constructor(url) {
      this.url = url;
      this.src = url;
      this.duration = 2.5;
      this.currentTime = 0;
      this.paused = true;
      this.ended = false;
      this.listeners = new Map();
      this.playCalls = 0;
      this.pauseCalls = 0;
      audioInstances.push(this);
    }

    addEventListener(type, fn) {
      if (!this.listeners.has(type)) {
        this.listeners.set(type, new Set());
      }
      this.listeners.get(type).add(fn);
    }

    removeEventListener(type, fn) {
      this.listeners.get(type)?.delete(fn);
    }

    dispatch(type) {
      for (const fn of this.listeners.get(type) ?? []) {
        fn();
      }
    }

    play() {
      this.playCalls++;
      this.paused = false;
      this.ended = false;
      this.dispatch('play');
      return Promise.resolve();
    }

    pause() {
      this.pauseCalls++;
      this.paused = true;
      this.dispatch('pause');
    }
  }

  const sandbox = {
    Map,
    Set,
    Promise,
    Number,
    Math,
    JSON,
    Boolean,
    Error,
    Blob: FakeBlob,
    Audio: FakeAudio,
    URL: {
      createObjectURL(blob) {
        const url = `blob:mneme-${createdUrls.length + 1}:${blob.type}`;
        createdUrls.push(url);
        return url;
      },
      revokeObjectURL(url) {
        revokedUrls.push(url);
      },
    },
  };
  sandbox.self = sandbox;
  sandbox.globalThis = sandbox;
  vm.runInNewContext(source, sandbox);

  return {
    api: sandbox.MnemeAudioPlayer,
    revokedUrls,
    createdUrls,
    audioInstances,
  };
}

test('MnemeAudioPlayer manages load, play, pause, seek, ended, clear, dispose', async () => {
  const { api, revokedUrls, createdUrls, audioInstances } = createEnv();

  assert.equal(api.isAvailable(), true);
  const id = api.create();
  const events = [];
  api.load(id, new Uint8Array([1, 2, 3, 4]), (payload) => {
    events.push(JSON.parse(payload));
  });

  assert.equal(createdUrls.length, 1);
  assert.equal(createdUrls[0], 'blob:mneme-1:audio/wav');
  const audio = audioInstances[0];
  assert.equal(audio.url, createdUrls[0]);

  await api.play(id);
  assert.equal(audio.playCalls, 1);
  assert.equal(events.at(-1).type, 'play');

  api.seek(id, 1250);
  assert.equal(audio.currentTime, 1.25);

  api.seek(id, 99000);
  assert.equal(audio.currentTime, 2.5);

  api.pause(id);
  assert.equal(audio.pauseCalls, 1);
  assert.equal(events.at(-1).type, 'pause');

  audio.ended = true;
  audio.currentTime = 2.5;
  audio.dispatch('ended');
  assert.equal(events.at(-1).type, 'ended');
  assert.equal(events.at(-1).ended, true);

  await api.play(id);
  assert.equal(audio.currentTime, 0);

  api.clear(id);
  assert.deepEqual(revokedUrls, ['blob:mneme-1:audio/wav']);
  assert.equal(audio.src, '');

  api.dispose(id);
  assert.doesNotThrow(() => api.play(id));
  assert.doesNotThrow(() => api.pause(id));
  assert.doesNotThrow(() => api.seek(id, 0));
  assert.throws(() => api.load(id, new Uint8Array([1]), () => {}));
});
