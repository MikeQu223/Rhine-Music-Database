#!/usr/bin/env node
// 为 Flutter Android M0 准备原生输入（只准备、不构建、不安装）：
//   1. nodejs-mobile v18.20.4 的 libnode.so -> android/app/src/main/jniLibs/arm64-v8a/
//   2. RHINE_ANDROID_BUILD=1 的桥接 bundle + ios-runtime.cjs + upstream/data/modules
//      -> android/app/src/main/assets/node/
//   3. assets/node/bundle.json：逐文件 bytes + sha256，Kotlin 首启解压时校验
//
// 这两个目录都在 android/.gitignore 里；干净 checkout 需要先跑本脚本，release 构建的
// verifyM0NativeInputs 会硬失败提醒。脚本不调用 Gradle，也不访问设备。
const fs = require('node:fs');
const path = require('node:path');
const { createHash } = require('node:crypto');
const { spawnSync } = require('node:child_process');

const root = path.resolve(__dirname, '..');
process.chdir(root);

const abi = 'arm64-v8a';
const nodeMobile = require('../vendor/nodejs-mobile/android-source.json');
const dependencies = path.resolve('output/dependencies/node-mobile');
const bridgeSource = path.resolve('output/resources/MusicBridge');
const bridgeOutput = path.resolve('output/flutter-android-bridge-build');
const assetsRoot = path.resolve('android/app/src/main/assets/node');
const libnodeTarget = path.resolve('android/app/src/main/jniLibs', abi, 'libnode.so');

/** 串行执行外部命令；任何一步非零退出都立即中断。 */
function run(command, args, options = {}) {
    const result = spawnSync(command, args, { stdio: 'inherit', ...options });
    if (result.error) {
        if (result.error.code === 'ENOENT') {
            throw new Error(`找不到命令 ${command}；请先安装它（Linux: apt install unzip curl）`);
        }
        throw result.error;
    }
    if (result.status !== 0) {
        throw new Error(`${command} exited with ${result.status}`);
    }
}

function sha256File(file) {
    return createHash('sha256').update(fs.readFileSync(file)).digest('hex');
}

/** 下载并按 android-source.json 校验 nodejs-mobile 压缩包，然后取出 libnode.so。 */
function prepareLibnode() {
    fs.mkdirSync(dependencies, { recursive: true });
    const archive = path.join(dependencies, 'nodejs-mobile-android.zip');
    if (fs.existsSync(archive) && sha256File(archive) !== nodeMobile.sha256) {
        console.log(`  nodejs-mobile: 现有压缩包校验不符（${fs.statSync(archive).size} 字节），重新下载`);
        fs.rmSync(archive, { force: true });
    }
    if (!fs.existsSync(archive)) {
        console.log(`  nodejs-mobile: 下载 ${nodeMobile.version}`);
        run('curl', ['-L', '--fail', '--retry', '3', '--retry-all-errors', nodeMobile.download, '-o', archive]);
    }
    const actual = sha256File(archive);
    if (actual !== nodeMobile.sha256) {
        const size = fs.statSync(archive).size;
        fs.rmSync(archive, { force: true });
        throw new Error(
            `nodejs-mobile checksum mismatch (expected ${nodeMobile.sha256}, got ${actual}, ${size} bytes). ` +
                '已删除坏包；重跑会重新下载。',
        );
    }
    const extracted = path.join(dependencies, nodeMobile.library);
    if (!fs.existsSync(extracted)) {
        run('unzip', ['-q', '-o', archive, '-d', dependencies]);
    }
    if (!fs.existsSync(extracted)) {
        throw new Error(`压缩包内缺少 ${nodeMobile.library}`);
    }
    fs.mkdirSync(path.dirname(libnodeTarget), { recursive: true });
    fs.copyFileSync(extracted, libnodeTarget);
    fs.chmodSync(libnodeTarget, 0o644);
    console.log(
        `  libnode.so -> ${path.relative(root, libnodeTarget)} ` +
            `(${(fs.statSync(libnodeTarget).size / 1024 / 1024).toFixed(1)} MB)`,
    );
}

/** 跑现有 bundle-bridge，产出与 Qt Android 相同的 worker/upstream/data/modules。 */
function prepareBridge() {
    if (!fs.existsSync(path.join(bridgeSource, 'node_modules'))) {
        throw new Error(
            `缺少 ${path.relative(root, bridgeSource)}/node_modules：先运行 npm install && npm run build`,
        );
    }
    fs.rmSync(bridgeOutput, { recursive: true, force: true });
    console.log('  bundle-bridge: RHINE_ANDROID_BUILD=1');
    run(process.execPath, ['scripts/bundle-bridge.cjs', bridgeSource, bridgeOutput], {
        env: { ...process.env, RHINE_ANDROID_BUILD: '1' },
    });
    for (const required of [
        'MusicBridge/worker.cjs',
        'MusicBridge/xhr-sync-worker.js',
        'MusicBridge/upstream',
        'data',
        'modules',
    ]) {
        if (!fs.existsSync(path.join(bridgeOutput, required))) {
            throw new Error(`bundle-bridge 产物缺少 ${required}`);
        }
    }
}

function copyIfExists(source, destination) {
    if (!fs.existsSync(source)) {
        return false;
    }
    fs.mkdirSync(path.dirname(destination), { recursive: true });
    fs.copyFileSync(source, destination);
    return true;
}

/** 组装 assets/node，保持 Qt resources 的目录形状：MusicBridge/ 与 data/、modules/ 同级。 */
function stageAssets() {
    fs.rmSync(assetsRoot, { recursive: true, force: true });
    fs.mkdirSync(path.join(assetsRoot, 'MusicBridge'), { recursive: true });

    for (const name of ['worker.cjs', 'xhr-sync-worker.js']) {
        fs.copyFileSync(
            path.join(bridgeOutput, 'MusicBridge', name),
            path.join(assetsRoot, 'MusicBridge', name),
        );
    }
    fs.cpSync(
        path.join(bridgeOutput, 'MusicBridge', 'upstream'),
        path.join(assetsRoot, 'MusicBridge', 'upstream'),
        { recursive: true },
    );
    fs.copyFileSync(
        path.resolve('MusicBridge/ios-runtime.cjs'),
        path.join(assetsRoot, 'MusicBridge', 'ios-runtime.cjs'),
    );
    fs.cpSync(path.join(bridgeOutput, 'data'), path.join(assetsRoot, 'data'), { recursive: true });
    fs.cpSync(path.join(bridgeOutput, 'modules'), path.join(assetsRoot, 'modules'), { recursive: true });

    // 许可证与来源元数据：libnode.so 仍然分发，Node 许可证不能省。
    copyIfExists(path.resolve('licenses/nodejs-mobile/LICENSE'), path.join(assetsRoot, 'MusicBridge', 'NODE-LICENSE'));
    copyIfExists(path.resolve('MusicBridge/LyricsKit-LICENSE'), path.join(assetsRoot, 'MusicBridge', 'LyricsKit-LICENSE'));
    copyIfExists(path.resolve('MusicBridge/lyrics-source.json'), path.join(assetsRoot, 'MusicBridge', 'lyrics-source.json'));
}

function walkFiles(directory, base = directory) {
    const files = [];
    for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
        const absolute = path.join(directory, entry.name);
        if (entry.isDirectory()) {
            files.push(...walkFiles(absolute, base));
        } else if (entry.isFile()) {
            files.push(path.relative(base, absolute).split(path.sep).join('/'));
        }
    }
    return files.sort();
}

/** 写 assets/node/bundle.json；manifest 只列内容文件，不列它自己。 */
function writeManifest() {
    const files = walkFiles(assetsRoot)
        .filter((relative) => relative !== 'bundle.json')
        .map((relative) => {
            const absolute = path.join(assetsRoot, relative);
            return {
                path: relative,
                bytes: fs.statSync(absolute).size,
                sha256: sha256File(absolute),
            };
        });
    if (!files.length) {
        throw new Error('assets/node 为空，无法生成 bundle.json');
    }
    // 版本戳由全部内容文件的 (path, sha256) 决定，任何一个文件变化都会触发重新解压。
    const contentDigest = createHash('sha256')
        .update(files.map((file) => `${file.path}:${file.sha256}`).join('\n'))
        .digest('hex');
    const bundleVersion = process.env.RHINE_NODE_BUNDLE_VERSION || `bridge-${contentDigest.slice(0, 12)}`;
    const manifest = { format: 1, bundleVersion, files };
    fs.writeFileSync(path.join(assetsRoot, 'bundle.json'), JSON.stringify(manifest, null, 2) + '\n');
    const total = files.reduce((sum, file) => sum + file.bytes, 0);
    console.log(
        `  assets/node: ${files.length} 个文件，${(total / 1024 / 1024).toFixed(1)} MB，` +
            `bundleVersion=${bundleVersion}`,
    );
}

function main() {
    console.log('准备 Flutter Android M0 原生输入（只准备，不构建）');
    prepareLibnode();
    prepareBridge();
    stageAssets();
    writeManifest();
    console.log('完成。下一步（需要设备/构建环境时另行执行）：');
    console.log('  cd android && ./gradlew :app:assembleDebug');
}

main();
