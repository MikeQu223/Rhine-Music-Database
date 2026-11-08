import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import Module from 'node:module';
import test, { after } from 'node:test';

const require = createRequire(import.meta.url);
const originalLoad = Module._load;
const originalFetch = globalThis.fetch;
let authRepository;
const fetchCalls = [];

function createFakeServer() {
  return {
    once() {
      return this;
    },
    listen(_port, _host, callback) {
      callback();
      return this;
    },
    address() {
      return { port: 43123 };
    },
    close(callback) {
      callback?.();
    },
  };
}

const qqStub = {
  default: {
    callback() {
      return () => {};
    },
  },
  configureAuthSessionRepository(repository) {
    authRepository = repository;
  },
};

const deviceContextStub = {
  createDefaultDeviceContextRepository() {
    return { load: () => true, save: () => {} };
  },
  isAndroidDevice() {
    return false;
  },
};

Module._load = function (request, parent, isMain) {
  if (request === 'node:http') {
    return { createServer: createFakeServer };
  }
  if (request === '@yakult-green-tea/qq-music-api') {
    return qqStub;
  }
  if (request.endsWith('deviceContext.js')) {
    return deviceContextStub;
  }
  if (request === './lyrics-format.cjs') {
    return { normalizeLyrics: (_provider, body) => body };
  }
  return originalLoad.call(this, request, parent, isMain);
};

globalThis.fetch = async (url, options) => {
  fetchCalls.push({ url: String(url), headers: options.headers });
  return {
    ok: true,
    status: 200,
    headers: { getSetCookie: () => [] },
    json: async () => ({ code: 200, data: {} }),
  };
};

const qq = require('../../MusicBridge/qq.cjs');

after(() => {
  Module._load = originalLoad;
  globalThis.fetch = originalFetch;
});

function search(cookies) {
  return qq.dispatch({
    route: '/qq/search',
    params: { keywords: 'test' },
    cookies,
  });
}

test('QQ worker 在 start 与每次 dispatch 前同步明确数组', async () => {
  const first = await search({
    qqmusic_session: 'token-a',
    __qqSessions: [{ token: 'token-a' }],
  });
  assert.deepEqual(first.qqSessions, [{ token: 'token-a' }]);
  assert.equal(authRepository.kind, 'rhine-system-credential');

  const replaced = await search({
    qqmusic_session: 'token-b',
    __qqSessions: [{ token: 'token-b' }],
  });
  assert.deepEqual(replaced.qqSessions, [{ token: 'token-b' }]);

  // 字段缺席表示本条请求不涉及会话，worker 保留现有数组。
  const absent = await search({ qqmusic_session: 'token-b' });
  assert.deepEqual(absent.qqSessions, [{ token: 'token-b' }]);

  const cleared = await search({
    qqmusic_session: 'token-b',
    __qqSessions: [],
  });
  assert.deepEqual(cleared.qqSessions, []);

  const absentAfterClear = await search({ qqmusic_session: 'token-b' });
  assert.deepEqual(absentAfterClear.qqSessions, []);

  // 畸形数组值不能清空 worker 会话。
  const malformed = await search({
    qqmusic_session: 'token-b',
    __qqSessions: 'broken',
  });
  assert.deepEqual(malformed.qqSessions, []);

  assert.equal(fetchCalls.length, 6);
  assert.equal(fetchCalls[0].headers['x-qq-session'], 'token-a');
  assert.equal(fetchCalls[1].headers['x-qq-session'], 'token-b');
});
