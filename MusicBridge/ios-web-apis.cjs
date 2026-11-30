require('./ios-system-trust.cjs');
const fetch = require('node-fetch');

// 保留 QQ 回环响应的多个 Set-Cookie
fetch.Headers.prototype.getSetCookie = function () {
    return [...(this.raw()['set-cookie'] || [])];
};
fetch.Response.json = function (body, init = {}) {
    const headers = new fetch.Headers(init.headers);
    if (!headers.has('content-type')) {
        headers.set('content-type', 'application/json');
    }
    return new fetch.Response(JSON.stringify(body), { ...init, headers });
};

for (const [name, value] of Object.entries({
    fetch,
    Headers: fetch.Headers,
    Request: fetch.Request,
    Response: fetch.Response,
    FormData: require('form-data'),
    // 为 QQ 音乐暴露 Web Crypto
    crypto: require('node:crypto').webcrypto,
})) {
    Object.defineProperty(globalThis, name, { value, writable: true, configurable: true });
}

// nodejs-mobile 未编译完整 ICU：TextDecoder 的 fatal 选项会直接抛 ERR_NO_ICU，
// 而插件常拿它校验 UTF-8（网易云插件的上游 crypto 工具在加载阶段就构造）。
// 用 node:buffer 自带的 UTF-8 校验补回 fatal 语义；流式解码不检查跨块字节。
(function () {
    if (typeof TextDecoder !== "function") {
        return;
    }
    try {
        new TextDecoder("utf-8", { fatal: true });
        return;
    } catch {
        // 运行时没有 ICU，继续安装兼容实现。
    }
    const { isUtf8 } = require("node:buffer");
    const NativeTextDecoder = TextDecoder;
    const UTF8_LABEL = /^(?:utf-?8|unicode-1-1-utf-8)$/i;
    class FatalTextDecoder extends NativeTextDecoder {
        constructor(label, options) {
            const { fatal, ...rest } = options || {};
            super(label === undefined ? "utf-8" : label, rest);
            this.rhineFatalUtf8 = fatal === true && UTF8_LABEL.test(String(label || "utf-8"));
        }
        decode(input, options) {
            if (this.rhineFatalUtf8 && input && !options?.stream) {
                let bytes;
                if (input instanceof ArrayBuffer) {
                    bytes = new Uint8Array(input);
                } else if (ArrayBuffer.isView(input)) {
                    bytes = new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
                }
                if (bytes && !isUtf8(bytes)) {
                    throw new TypeError("The encoded data was not valid for encoding utf-8");
                }
            }
            return super.decode(input, options);
        }
    }
    Object.defineProperty(globalThis, "TextDecoder", {
        value: FatalTextDecoder,
        writable: true,
        configurable: true,
    });
})();

// 探测可写的临时目录并挂到 globalThis.__rhineTmpdir，由打包插件把 bundle 内所有
// os.tmpdir() 调用点改写成它。锚点取 require.main.filename（esbuild 会把 __dirname 重写
// 成构建机路径，不能用）。
(function () {
    const fs = require('node:fs');
    const os = require('node:os');
    const path = require('node:path');
    let anchor = '';
    try {
        anchor = (require.main && require.main.filename) || process.argv[1] || '';
    } catch {
        // 无法读取主模块路径时退回环境与系统临时目录探测。
    }
    try {
        const { workerData } = require('node:worker_threads');
        if (workerData && typeof workerData === 'object') {
            for (const [name, value] of Object.entries(workerData)) {
                if (typeof value === 'string' && value) {
                    process.env[name] = value;
                }
            }
        }
    } catch {
        // worker_threads 不可用的环境保持现状，交给 env 选项或继承环境。
    }
    const candidates = [];
    try {
        if (typeof process.env.TMPDIR === 'string' && process.env.TMPDIR) {
            candidates.push(process.env.TMPDIR);
        }
    } catch {
        // 忽略环境变量读取异常并继续尝试系统临时目录。
    }
    try {
        candidates.push(os.tmpdir());
    } catch {
        // 忽略系统临时目录异常并进入兜底目录探测。
    }
    let resolved = '';
    for (const candidate of candidates) {
        try {
            const probe = path.join(candidate, '.rhine-tmp-probe');
            fs.writeFileSync(probe, 'ok');
            fs.unlinkSync(probe);
            resolved = candidate;
            break;
        } catch {
            // 当前候选目录不可写，尝试下一个候选。
        }
    }
    if (!resolved && anchor) {
        const fallback = path.join(path.dirname(path.dirname(anchor)), 'tmp');
        try {
            fs.mkdirSync(fallback, { recursive: true });
            const inner = path.join(fallback, '.rhine-tmp-probe');
            fs.writeFileSync(inner, 'ok');
            fs.unlinkSync(inner);
            resolved = fallback;
            for (const name of ['TMPDIR', 'TMP', 'TEMP']) {
                process.env[name] = fallback;
            }
            console.error('[rhine] tmpdir fallback ->', fallback);
        } catch {
            // 兜底目录不可写时保持空字符串，交由调用方回退 os.tmpdir()。
        }
    }
    Object.defineProperty(globalThis, '__rhineTmpdir', {
        value: resolved,
        writable: false,
        configurable: false,
    });
})();
