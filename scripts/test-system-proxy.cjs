'use strict';

const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const readline = require('node:readline');
const test = require('node:test');
const { createSystemProxyResolver } = require('../MusicBridge/core/system-proxy.cjs');

test('coalesces current URL lookups, pairs out-of-order replies and observes route changes', async () => {
    const sent = [];
    const resolver = createSystemProxyResolver((message) => sent.push(message));
    const url = 'https://example.test/a?b=1';
    const first = resolver.resolve(url);
    const duplicate = resolver.resolve(url + '#local');
    const other = resolver.resolve('https://example.test/a?b=2');
    assert.deepEqual(
        sent.map((item) => item.url),
        [url, 'https://example.test/a?b=2'],
    );
    assert.notEqual(sent[0].proxyRequestId, sent[1].proxyRequestId);
    resolver.receive({ ...sent[1], proxy: '' });
    resolver.receive({ ...sent[0], proxy: 'http://localhost:8900' });
    assert.deepEqual(await Promise.all([first, duplicate, other]), [
        'http://localhost:8900',
        'http://localhost:8900',
        '',
    ]);
    const changed = resolver.resolve(url);
    resolver.receive({ ...sent[0], proxy: '' });
    resolver.receive({ ...sent[2], proxy: 'socks5h://localhost:1080' });
    assert.equal(await changed, 'socks5h://localhost:1080');
});

test('returns fixed errors without echoing private input, and clears expired lookups', async () => {
    const sent = [];
    const resolver = createSystemProxyResolver((msg) => sent.push(msg), 12);
    for (const value of ['file:///redacted', 'https://user:redacted@example.test/', 'redacted']) {
        await assert.rejects(resolver.resolve(value), { message: '系统代理查询需要无凭据的 HTTP(S) 地址' });
    }
    assert.deepEqual(sent, []);
    const url = 'https://example.test/';
    await assert.rejects(resolver.resolve(url), { message: 'Windows 系统代理查询超时' });
    const retry = resolver.resolve(url);
    assert.notEqual(sent[0].proxyRequestId, sent[1].proxyRequestId);
    resolver.receive({ ...sent[0], proxy: '' });
    resolver.receive({ ...sent[1], error: 'private credentials' });
    await assert.rejects(retry, { message: 'Windows 系统代理路由不可用' });
    for (const proxy of [undefined, 'socks4://example.test', 'https://user:redacted@example.test']) {
        const invalid = resolver.resolve(url);
        resolver.receive({ ...sent.at(-1), proxy });
        await assert.rejects(invalid, { message: '宿主返回的系统代理地址无效' });
    }
    const success = resolver.resolve(url);
    resolver.receive({ ...sent.at(-1), proxy: 'https://proxy.test:8443' });
    assert.equal(await success, 'https://proxy.test:8443');
});

for (const enabled of [false, true]) {
    test(
        `worker control frames and optional plugin capability (flag=${enabled})`,
        { timeout: 8000 },
        async (t) => {
            const root = fs.mkdtempSync(path.join(os.tmpdir(), 'rhine-proxy-test-'));
            const directory = path.join(root, 'fixture');
            fs.mkdirSync(directory);
            fs.writeFileSync(
                path.join(directory, 'manifest.json'),
                JSON.stringify({
                    schemaVersion: 2,
                    apiVersion: '2.0',
                    id: 'fixture',
                    version: '1.0.0',
                    entry: { file: 'entry.cjs' },
                    routes: { legacyRoutes: ['/fixture'] },
                }),
            );
            fs.writeFileSync(
                path.join(directory, 'entry.cjs'),
                `
            exports.create = (host) => ({
                dispatchNative: async () => ({}),
                dispatchRoute: async () => ({
                    route: host.resolveSystemProxy ? await host.resolveSystemProxy('https://example.test/') : 'absent',
                }),
            });
        `,
            );
            const worker = process.env.RHINE_TEST_WORKER || path.join(__dirname, '../MusicBridge/worker.cjs');
            const child = spawn(process.execPath, [worker], {
                windowsHide: true,
                env: {
                    ...process.env,
                    RHINE_WINDOWS_SYSTEM_PROXY: enabled ? '1' : '0',
                    RHINE_USER_PLUGINS: root,
                },
                stdio: ['pipe', 'pipe', 'inherit'],
            });
            const closed = new Promise((resolve) => child.once('close', resolve));
            t.after(async () => {
                child.kill();
                await closed;
                fs.rmSync(root, { force: true, recursive: true });
            });
            const lines = readline.createInterface({ input: child.stdout })[Symbol.asyncIterator]();
            const next = async () => JSON.parse((await lines.next()).value);
            const send = (frame) => child.stdin.write(JSON.stringify(frame) + '\n');
            send({ control: 'systemProxy.resolved', proxyRequestId: 999, proxy: '' });
            send({ id: 1, route: '/fixture' });
            const available = enabled && process.platform === 'win32';
            if (available) {
                const query = await next();
                assert.deepEqual(query, {
                    control: 'systemProxy.resolve',
                    proxyRequestId: 1,
                    url: 'https://example.test/',
                });
                send({ id: 2, route: '/unknown' });
                assert.equal((await next()).id, 2);
                send({ control: 'systemProxy.resolved', proxyRequestId: query.proxyRequestId, proxy: '' });
            }
            assert.deepEqual(await next(), {
                id: 1,
                body: { route: available ? '' : 'absent' },
                cookies: [],
            });
        },
    );
}
