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

const nodeMobile = require('../vendor/nodejs-mobile/android-source.json');
const abi = nodeMobile.abi;
if (nodeMobile.library !== path.posix.join('bin', abi, 'libnode.so')) {
    throw new Error(
        `android-source.json 的 library 与 abi 不一致：${nodeMobile.library} / ${abi}`,
    );
}
const dependencies = path.resolve('output/dependencies/node-mobile');
const bridgeSource = path.resolve('output/resources/MusicBridge');
const bridgeOutput = path.resolve('output/flutter-android-bridge-build');
const assetsRoot = path.resolve('android/app/src/main/assets/node');
const libnodeTarget = path.resolve('android/app/src/main/jniLibs', abi, 'libnode.so');
const buildProvenancePath = path.resolve('vendor/nodejs-mobile/libnode-arm64-build.json');

/** 串行执行外部命令；任何一步非零退出都立即中断。 */
function run(command, args, options = {}) {
    const result = spawnSync(command, args, { stdio: 'inherit', ...options });
    if (result.error) {
        if (result.error.code === 'ENOENT') {
            throw new Error(`找不到命令 ${command}；请先安装 curl/unzip（Windows/macOS 请用对应包管理器）`);
        }
        throw result.error;
    }
    if (result.status !== 0) {
        throw new Error(`${command} exited with ${result.status}`);
    }
}

function sha256File(file) {
    const digest = createHash('sha256');
    const buffer = Buffer.alloc(64 * 1024);
    const fd = fs.openSync(file, 'r');
    try {
        let read;
        while ((read = fs.readSync(fd, buffer, 0, buffer.length, null)) > 0) {
            digest.update(buffer.subarray(0, read));
        }
    } finally {
        fs.closeSync(fd);
    }
    return digest.digest('hex');
}

/** 读取本轨道源码构建 provenance；不存在时返回 null，回退到 pinned release 下载。 */
function readBuildProvenance() {
    if (!fs.existsSync(buildProvenancePath)) {
        return null;
    }
    const manifest = JSON.parse(fs.readFileSync(buildProvenancePath, 'utf8'));
    if (manifest.format !== 1 || manifest.abi !== abi) {
        throw new Error(
            `libnode-arm64-build.json 的 format/abi 与当前目标不一致：${manifest.format} / ${manifest.abi}`,
        );
    }
    if (!/^[0-9a-f]{64}$/.test(manifest.libnodeSha256 || '')) {
        throw new Error('libnode-arm64-build.json 缺少合法的 libnodeSha256');
    }
    if (!Number.isInteger(manifest.libnodeBytes) || manifest.libnodeBytes <= 0) {
        throw new Error('libnode-arm64-build.json 缺少合法的 libnodeBytes');
    }
    if (
        !manifest.artifact ||
        typeof manifest.artifact.path !== 'string' ||
        manifest.artifact.sha256 !== manifest.libnodeSha256 ||
        manifest.artifact.bytes !== manifest.libnodeBytes
    ) {
        throw new Error(
            'libnode-arm64-build.json 的 artifact.path/指纹与顶层 libnodeSha256/libnodeBytes 不一致',
        );
    }
    if (!/^[0-9a-f]{40}$/.test(manifest.source?.commit || '')) {
        throw new Error('libnode-arm64-build.json 缺少合法的 source.commit');
    }
    return manifest;
}

/** 使用本轨道从受支持源码构建的 16 KB libnode（产物不入 Git，按 provenance 校验）。 */
function prepareBuiltLibnode(manifest) {
    // APK 轨道可把 handoff 的 libnode.so 放在任一受控路径；SHA 仍由 provenance 固定。
    const artifact = path.resolve(process.env.RHINE_LIBNODE_SO || manifest.artifact.path);
    if (!fs.existsSync(artifact)) {
        throw new Error(
            `缺少源码构建产物 ${path.relative(root, artifact)}；先运行 ` +
                'ANDROID_NDK_HOME=<ndk-r24> scripts/build-libnode-android.sh（见 libnode-arm64-build.json）',
        );
    }
    const actual = sha256File(artifact);
    if (actual !== manifest.libnodeSha256) {
        throw new Error(
            `源码构建 libnode 校验失败：期望 ${manifest.libnodeSha256}，实际 ${actual}`,
        );
    }
    const bytes = fs.statSync(artifact).size;
    if (bytes !== manifest.libnodeBytes) {
        throw new Error(
            `源码构建 libnode 大小不符：期望 ${manifest.libnodeBytes}，实际 ${bytes}`,
        );
    }
    fs.mkdirSync(path.dirname(libnodeTarget), { recursive: true });
    const tempTarget = `${libnodeTarget}.tmp`;
    try {
        fs.copyFileSync(artifact, tempTarget);
        if (sha256File(tempTarget) !== manifest.libnodeSha256) {
            throw new Error(`复制后的 ${tempTarget} 校验失败`);
        }
        fs.chmodSync(tempTarget, 0o644);
        fs.renameSync(tempTarget, libnodeTarget);
    } catch (error) {
        fs.rmSync(tempTarget, { force: true });
        throw error;
    }
    console.log(
        `  libnode.so <- ${manifest.source.commit.slice(0, 12)} 源码构建 provenance ` +
            `(${(bytes / 1024 / 1024).toFixed(1)} MB, sha ${manifest.libnodeSha256.slice(0, 12)}…)`,
    );
}

/** 下载并按 android-source.json 校验 nodejs-mobile 压缩包，然后取出 libnode.so。 */
function prepareLibnode() {
    const built = readBuildProvenance();
    if (built) {
        prepareBuiltLibnode(built);
        return;
    }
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
    if (!nodeMobile.libnodeSha256 || !/^[0-9a-f]{64}$/.test(nodeMobile.libnodeSha256)) {
        throw new Error('android-source.json 缺少合法的 libnodeSha256');
    }
    // 解压目录按 version + 压缩包 sha + libnode sha 分桶：换压缩包或换 libnode 指纹时
    // 都不会复用上一次的旧产物。
    const extractionKey =
        `${nodeMobile.version}-${nodeMobile.sha256.slice(0, 12)}-` +
        nodeMobile.libnodeSha256.slice(0, 12);
    const extractedRoot = path.join(dependencies, 'extracted', extractionKey);
    const extracted = path.join(extractedRoot, nodeMobile.library);
    const extractionMarker = path.join(extractedRoot, '.complete');
    const extractArchive = () => {
        fs.rmSync(extractedRoot, { recursive: true, force: true });
        run('unzip', ['-q', '-o', archive, '-d', extractedRoot]);
    };
    let extractedSha = '';
    // 最多解压两次：已有 bucket 的内容若与指纹不符（例如换过 android-source.json），
    // 先删掉再解一次；仍不符就报错，避免永久命中坏 bucket。marker 只在校验通过后写。
    for (let attempt = 0; attempt < 2; attempt += 1) {
        const cached =
            fs.existsSync(extracted) &&
            fs.statSync(extracted).size > 0 &&
            fs.existsSync(extractionMarker);
        if (cached) {
            extractedSha = sha256File(extracted);
            if (extractedSha === nodeMobile.libnodeSha256) {
                break;
            }
            console.log(`  libnode.so: 缓存校验不符（${extractedSha.slice(0, 12)}…），重新解压`);
            fs.rmSync(extractedRoot, { recursive: true, force: true });
        }
        extractArchive();
        if (!fs.existsSync(extracted) || fs.statSync(extracted).size === 0) {
            throw new Error(`压缩包内缺少 ${nodeMobile.library}`);
        }
        extractedSha = sha256File(extracted);
        if (extractedSha === nodeMobile.libnodeSha256) {
            fs.writeFileSync(extractionMarker, '');
            break;
        }
        fs.rmSync(extractedRoot, { recursive: true, force: true });
    }
    if (extractedSha !== nodeMobile.libnodeSha256) {
        throw new Error(
            `解压出的 ${nodeMobile.library} 校验失败：期望 ${nodeMobile.libnodeSha256}，实际 ${extractedSha}`,
        );
    }
    fs.mkdirSync(path.dirname(libnodeTarget), { recursive: true });
    // 先写同目录临时文件并校验，再原子 rename；中断时不会留下半个 libnode.so。
    const tempTarget = `${libnodeTarget}.tmp`;
    try {
        fs.copyFileSync(extracted, tempTarget);
        if (sha256File(tempTarget) !== nodeMobile.libnodeSha256) {
            throw new Error(`复制后的 ${tempTarget} 校验失败`);
        }
        fs.chmodSync(tempTarget, 0o644);
        fs.renameSync(tempTarget, libnodeTarget);
    } catch (error) {
        fs.rmSync(tempTarget, { force: true });
        throw error;
    }
    console.log(
        `  libnode.so -> ${path.relative(root, libnodeTarget)} ` +
            `(${(fs.statSync(libnodeTarget).size / 1024 / 1024).toFixed(1)} MB)`,
    );
}

/** 跑现有 bundle-bridge，产出与 Qt Android 相同的 worker/upstream/data/modules。 */
function prepareBridge() {
    if (!fs.existsSync(path.join(bridgeSource, 'node_modules'))) {
        throw new Error(
            `缺少 ${path.relative(root, bridgeSource)}/node_modules：先在仓库根运行 ` +
                'RHINE_ANDROID_BUILD=1 node scripts/build.cjs --resources-only',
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

function copyRequired(source, destination) {
    if (!fs.existsSync(source)) {
        throw new Error(`缺少必需文件 ${path.relative(root, source)}`);
    }
    fs.copyFileSync(source, destination);
}

/** 组装 assets/node，保持 Qt resources 的目录形状：MusicBridge/ 与 data/、modules/ 同级。 */
function stageAssets() {
    // staging/backup 放在 build/tmp 而不是 assets 源集内：AGP 会合并 src/main/assets/**，
    // 中断残留的 node.staging/node.previous 会被打进 APK。
    const stagingParent = path.resolve('android/app/build/tmp/node-bundle');
    const stagingRoot = path.join(stagingParent, 'staging');
    fs.mkdirSync(stagingParent, { recursive: true });
    fs.rmSync(stagingRoot, { recursive: true, force: true });
    // 清掉旧版本脚本可能留在 assets 源集里的 staging；.previous 只在 assets 仍存在时
    // 才是可丢弃的旧拷贝，assets 缺失时它可能是崩溃后唯一的好目录，先恢复再继续。
    const legacyPrevious = `${assetsRoot}.previous`;
    if (fs.existsSync(legacyPrevious)) {
        if (!fs.existsSync(assetsRoot)) {
            fs.renameSync(legacyPrevious, assetsRoot);
        } else {
            fs.rmSync(legacyPrevious, { recursive: true, force: true });
        }
    }
    fs.rmSync(`${assetsRoot}.staging`, { recursive: true, force: true });
    fs.mkdirSync(path.join(stagingRoot, 'MusicBridge'), { recursive: true });

    for (const name of ['worker.cjs', 'xhr-sync-worker.js']) {
        fs.copyFileSync(
            path.join(bridgeOutput, 'MusicBridge', name),
            path.join(stagingRoot, 'MusicBridge', name),
        );
    }
    fs.cpSync(
        path.join(bridgeOutput, 'MusicBridge', 'upstream'),
        path.join(stagingRoot, 'MusicBridge', 'upstream'),
        { recursive: true },
    );
    fs.copyFileSync(
        path.resolve('MusicBridge/ios-runtime.cjs'),
        path.join(stagingRoot, 'MusicBridge', 'ios-runtime.cjs'),
    );
    fs.cpSync(path.join(bridgeOutput, 'data'), path.join(stagingRoot, 'data'), { recursive: true });
    fs.cpSync(path.join(bridgeOutput, 'modules'), path.join(stagingRoot, 'modules'), { recursive: true });

    // 许可证与来源元数据：libnode.so 仍然分发，Node 许可证不能省。
    copyRequired(path.resolve('licenses/nodejs-mobile/LICENSE'), path.join(stagingRoot, 'MusicBridge', 'NODE-LICENSE'));
    copyIfExists(path.resolve('MusicBridge/LyricsKit-LICENSE'), path.join(stagingRoot, 'MusicBridge', 'LyricsKit-LICENSE'));
    copyIfExists(path.resolve('MusicBridge/lyrics-source.json'), path.join(stagingRoot, 'MusicBridge', 'lyrics-source.json'));

    try {
        writeManifest(stagingRoot);
        replaceAssets(stagingRoot);
    } finally {
        fs.rmSync(stagingRoot, { recursive: true, force: true });
    }
}

/**
 * 用 staging 目录整体替换 assetsRoot：先把旧目录 rename 成 backup，再 rename staging，
 * 失败时把 backup 换回来；成功后才删除 backup。避免旧实现先 rm 再 rename 的窗口。
 */
function replaceAssets(stagingRoot) {
    // staging 已移到 build/tmp，干净 checkout 里 assets 父目录可能从未存在；
    // rename 不会自动创建父目录，必须先建出来。
    fs.mkdirSync(path.dirname(assetsRoot), { recursive: true });
    const backupRoot = path.resolve('android/app/build/tmp/node-bundle/previous');
    fs.mkdirSync(path.dirname(backupRoot), { recursive: true });
    fs.rmSync(backupRoot, { recursive: true, force: true });
    const hadPrevious = fs.existsSync(assetsRoot);
    if (hadPrevious) {
        fs.renameSync(assetsRoot, backupRoot);
    }
    try {
        fs.renameSync(stagingRoot, assetsRoot);
    } catch (error) {
        if (hadPrevious && !fs.existsSync(assetsRoot)) {
            fs.renameSync(backupRoot, assetsRoot);
        }
        throw error;
    }
    fs.rmSync(backupRoot, { recursive: true, force: true });
}

function walkFiles(directory, base = directory) {
    const files = [];
    for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
        const absolute = path.join(directory, entry.name);
        if (entry.isDirectory()) {
            files.push(...walkFiles(absolute, base));
        } else if (entry.isFile()) {
            files.push(path.relative(base, absolute).split(path.sep).join('/'));
        } else {
            throw new Error(`assets/node 含不支持的条目类型（如符号链接）：${absolute}`);
        }
    }
    return files.sort();
}

/** 写目标目录的 bundle.json；manifest 只列内容文件，不列它自己。 */
function writeManifest(targetRoot) {
    const files = walkFiles(targetRoot)
        .filter((relative) => relative !== 'bundle.json')
        .map((relative) => {
            const absolute = path.join(targetRoot, relative);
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
    // env 只作为前缀；始终追加内容摘要，避免同一版本号下内容变化却因大小相同被 isCurrent 接受。
    const versionPrefix = (process.env.RHINE_NODE_BUNDLE_VERSION || 'bridge').trim() || 'bridge';
    const bundleVersion = `${versionPrefix}-${contentDigest.slice(0, 12)}`;
    const manifest = { format: 1, bundleVersion, files };
    fs.writeFileSync(path.join(targetRoot, 'bundle.json'), JSON.stringify(manifest, null, 2) + '\n');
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
    console.log('完成。下一步（需要设备/构建环境时另行执行）：');
    console.log('  flutter build apk --debug');
}

main();
