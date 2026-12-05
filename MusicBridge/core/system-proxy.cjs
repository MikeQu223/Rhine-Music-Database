'use strict';

// Each URL is resolved again for the next request so PAC and Windows settings can change.
function createSystemProxyResolver(send, timeoutMs = 10000) {
    const byId = new Map();
    const byUrl = new Map();
    let nextId = 0;

    function take(id) {
        const entry = byId.get(id);
        if (entry) {
            clearTimeout(entry.timer);
            byId.delete(id);
            byUrl.delete(entry.url);
        }
        return entry;
    }

    async function resolve(url) {
        let target;
        try {
            target = new URL(url);
        } catch {
            // The native URL error may contain the input, including credentials.
        }
        if (
            typeof url !== 'string' ||
            !/^https?:\/\//i.test(url) ||
            !target?.hostname ||
            target.username ||
            target.password
        ) {
            throw new Error('系统代理查询需要无凭据的 HTTP(S) 地址');
        }
        target.hash = '';
        const key = target.href;
        if (byUrl.has(key)) {
            return byUrl.get(key);
        }
        do {
            nextId = nextId === 0x7fffffff ? 1 : nextId + 1;
        } while (byId.has(nextId));
        const id = nextId;
        const promise = new Promise((resolve, reject) => {
            const timer = setTimeout(() => {
                take(id).reject(new Error('Windows 系统代理查询超时'));
            }, timeoutMs);
            byId.set(id, { url: key, resolve, reject, timer });
        });
        byUrl.set(key, promise);
        try {
            send({ control: 'systemProxy.resolve', proxyRequestId: id, url: key });
        } catch {
            take(id).reject(new Error('无法向宿主查询 Windows 系统代理'));
        }
        return promise;
    }

    function receive({ proxyRequestId, proxy, error }) {
        const entry = take(proxyRequestId);
        if (!entry) {
            return;
        }
        if (error !== undefined) {
            entry.reject(new Error('Windows 系统代理路由不可用'));
            return;
        }
        if (proxy === '') {
            entry.resolve('');
            return;
        }
        try {
            const endpoint = new URL(proxy);
            if (
                ['http:', 'https:', 'socks5h:'].includes(endpoint.protocol) &&
                endpoint.hostname &&
                !endpoint.username &&
                !endpoint.password &&
                !endpoint.search &&
                !endpoint.hash &&
                (!endpoint.pathname || endpoint.pathname === '/')
            ) {
                entry.resolve(proxy);
                return;
            }
        } catch {
            // Return a fixed error without the invalid proxy address.
        }
        entry.reject(new Error('宿主返回的系统代理地址无效'));
    }

    return { resolve, receive };
}

module.exports = { createSystemProxyResolver };
