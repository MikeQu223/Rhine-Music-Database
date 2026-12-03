// 把 core 的 worker（host + 内置塞壬）打成一个 CommonJS 文件；第三方平台由独立插件包提供。
const fs = require('node:fs');
const path = require('node:path');
const esbuild = require('esbuild');

const root = path.resolve(__dirname, '..');
process.chdir(root);
const source = path.resolve(process.argv[2] || 'output/resources/MusicBridge');
const output = path.resolve(process.argv[3] || 'output/bridge-build');
const bridgeOutput = path.join(output, 'MusicBridge');
const iosRuntime = process.env.RHINE_IOS_BUILD === '1';
const desktopFurigana = !iosRuntime && ['darwin', 'win32'].includes(process.platform);

/** 校验 esbuild 没有留下无法打包的动态 require，避免发布后才暴露缺模块。 */
function failOnDynamicRequires(result) {
    const dynamic = result.warnings.filter((warning) => /will not be bundled/.test(warning.text));
    if (!dynamic.length) {
        return;
    }
    const details = dynamic.map((warning) => `${warning.location?.file || '?'}: ${warning.text}`);
    throw new Error('Unbundled dynamic require found:\n' + details.join('\n'));
}

function copyFuriganaResources() {
    const modules = path.join(source, 'node_modules');
    fs.cpSync(path.join(modules, 'kuromoji/dict'), path.join(bridgeOutput, 'kuromoji-dict'), {
        recursive: true,
    });
    const licenses = path.join(bridgeOutput, 'kuromoji-licenses');
    fs.mkdirSync(licenses, { recursive: true });
    for (const [name, file] of [
        ['kuromoji', 'LICENSE-2.0.txt'],
        ['kuromoji', 'NOTICE.md'],
        ['wanakana', 'LICENSE'],
        ['async', 'LICENSE'],
        ['lodash', 'LICENSE'],
        ['doublearray', 'LICENSE.txt'],
        ['zlibjs', 'LICENSE'],
    ]) {
        fs.copyFileSync(path.join(modules, name, file), path.join(licenses, name + '-' + file));
    }
}

async function main() {
    if (!fs.existsSync(path.join(source, 'node_modules'))) {
        throw new Error('Bridge dependencies are missing; run npm run build first');
    }
    fs.rmSync(bridgeOutput, { recursive: true, force: true });
    fs.mkdirSync(bridgeOutput, { recursive: true });
    for (const name of ['plugins', 'local-plugins']) {
        const directory = path.join(source, name);
        if (fs.existsSync(directory)) {
            fs.cpSync(directory, path.join(bridgeOutput, name), { recursive: true });
        }
    }
    if (desktopFurigana) {
        copyFuriganaResources();
        fs.cpSync(path.join(source, 'cantonese-data'), path.join(bridgeOutput, 'cantonese-data'), {
            recursive: true,
        });
    }
    const result = await esbuild.build({
        entryPoints: [path.join(source, 'worker.cjs')],
        outfile: path.join(bridgeOutput, 'worker.cjs'),
        absWorkingDir: source,
        bundle: true,
        platform: 'node',
        format: 'cjs',
        target: iosRuntime ? 'node18' : 'node22',
        define: { 'process.env.RHINE_DESKTOP_FURIGANA': desktopFurigana ? '"1"' : '"0"' },
        logLevel: 'warning',
        logOverride: { 'require-resolve-not-external': 'silent' },
        plugins: [...(iosRuntime ? [require('./mobile-bridge-plugin.cjs')('ios-web-apis.cjs')] : [])],
    });
    failOnDynamicRequires(result);
    await esbuild.build({
        entryPoints: [path.join(source, 'plugin-control-cli.cjs')],
        outfile: path.join(bridgeOutput, 'plugin-control-cli.cjs'),
        bundle: true,
        platform: 'node',
        format: 'cjs',
        target: iosRuntime ? 'node18' : 'node22',
        plugins: iosRuntime ? [require('./mobile-bridge-plugin.cjs')('ios-web-apis.cjs')] : [],
    });
    const size = fs.statSync(path.join(bridgeOutput, 'worker.cjs')).size;
    console.log(`Bridge bundle: ${(size / 1024 / 1024).toFixed(2)} MB`);
}

main().catch((error) => {
    console.error(error.message);
    process.exit(1);
});
