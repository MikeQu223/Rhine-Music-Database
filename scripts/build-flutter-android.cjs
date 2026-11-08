#!/usr/bin/env node
// Flutter Android debug/release 构建入口（只编排，不安装设备、不下载工具链）。
//
// 顺序是刻意串行的：先确认仓库与 Flutter，再决定是否准备原生输入，随后跑真实的
// libnode 16KB 页对齐门禁，最后才调用 flutter build apk。任何一步失败都立即退出，
// 不重试、不把子进程的非零状态改写成成功。
//
// 原生输入由 scripts/prepare-flutter-android-bundle.cjs 准备：它只取 pinned 的
// nodejs-mobile 运行时并组装桥接资源，不编译 Node；本脚本也不重复编译。
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const root = path.resolve(__dirname, '..');
const libnodePath = path.join(root, 'android/app/src/main/jniLibs/arm64-v8a/libnode.so');
const nodeAssetsDir = path.join(root, 'android/app/src/main/assets/node');
const nodeBundlePath = path.join(nodeAssetsDir, 'bundle.json');
const prepareScript = path.join(root, 'scripts/prepare-flutter-android-bundle.cjs');
const pageSizeCheck = path.join(root, 'scripts/check-libnode-16kb.sh');

class BuildError extends Error {
    constructor(message, exitCode = 1) {
        super(message);
        this.name = 'BuildError';
        this.exitCode = exitCode;
    }
}

function usage() {
    return [
        '用法: node scripts/build-flutter-android.cjs --debug|--release [--prepare]',
        '',
        '构建 Flutter Android APK；显式只选 android-arm64，包名与签名沿用 android/app/build.gradle.kts 的现状。',
        '',
        '选项:',
        '  --debug      构建 debug APK',
        '  --release    构建 release APK（沿用当前 Gradle 的 debug 签名）',
        '  --prepare    先运行 scripts/prepare-flutter-android-bundle.cjs',
        '  -h, --help   单独使用时显示本帮助',
        '',
        'Flutter 查找顺序: RHINE_FLUTTER 文件 > FLUTTER_ROOT/bin/flutter > PATH。',
        '不会下载 Flutter 或 Android 工具链。',
        '',
        '构建前需已显式完成 flutter pub get；本脚本传 --no-pub，不隐式解析依赖。',
        '退出码: 0 成功；1 前置条件/工具/构建失败；2 参数错误；127 启动命令时不存在（spawn ENOENT）。',
        '子进程的非零退出码会原样返回。',
    ].join('\n');
}

function parseArgs(argv) {
    if (argv.length === 1 && (argv[0] === '--help' || argv[0] === '-h')) {
        return { help: true };
    }

    let mode = null;
    let prepare = false;
    for (const arg of argv) {
        if (arg === '--debug' || arg === '--release') {
            if (mode !== null) {
                throw new BuildError(
                    `只能指定一个构建模式（已有 --${mode}，又收到 ${arg}）。\n\n${usage()}`,
                    2,
                );
            }
            mode = arg.slice(2);
        } else if (arg === '--prepare') {
            if (prepare) {
                throw new BuildError(`--prepare 不能重复。\n\n${usage()}`, 2);
            }
            prepare = true;
        } else {
            throw new BuildError(`未知参数 ${arg}。\n\n${usage()}`, 2);
        }
    }

    if (mode === null) {
        throw new BuildError(`必须指定 --debug 或 --release。\n\n${usage()}`, 2);
    }
    return { mode, prepare, help: false };
}

function isFile(file) {
    try {
        return fs.statSync(file).isFile();
    } catch {
        return false;
    }
}

function isDirectory(dir) {
    try {
        return fs.statSync(dir).isDirectory();
    } catch {
        return false;
    }
}

function isExecutable(file) {
    if (!isFile(file)) {
        return false;
    }
    if (process.platform === 'win32') {
        return true;
    }
    try {
        fs.accessSync(file, fs.constants.X_OK);
        return true;
    } catch {
        return false;
    }
}

function displayPath(file) {
    return path.relative(root, file) || file;
}

function flutterExecutableNames() {
    return process.platform === 'win32'
        ? ['flutter.bat', 'flutter.cmd', 'flutter.exe']
        : ['flutter'];
}

/** 只解析已有的 Flutter；显式环境变量无效时直接失败，绝不静默回退到别的安装。 */
function resolveFlutter() {
    const explicit = process.env.RHINE_FLUTTER;
    if (explicit) {
        const candidate = path.resolve(root, explicit);
        if (!isExecutable(candidate)) {
            throw new BuildError(
                `RHINE_FLUTTER 指向的 Flutter 不存在或不可执行：${candidate}。`,
                1,
            );
        }
        return { command: candidate, source: 'RHINE_FLUTTER' };
    }

    const flutterRoot = process.env.FLUTTER_ROOT;
    if (flutterRoot) {
        const bin = path.join(path.resolve(root, flutterRoot), 'bin');
        for (const name of flutterExecutableNames()) {
            const candidate = path.join(bin, name);
            if (isExecutable(candidate)) {
                return { command: candidate, source: 'FLUTTER_ROOT' };
            }
        }
        throw new BuildError(
            `FLUTTER_ROOT 下找不到可执行的 bin/flutter：${path.resolve(root, flutterRoot)}。`,
            1,
        );
    }

    const pathDirs = (process.env.PATH || '').split(path.delimiter).filter(Boolean);
    for (const dir of pathDirs) {
        for (const name of flutterExecutableNames()) {
            const candidate = path.resolve(dir, name);
            if (isExecutable(candidate)) {
                return { command: candidate, source: 'PATH' };
            }
        }
    }

    throw new BuildError(
        '找不到 Flutter。请设置 RHINE_FLUTTER（可执行文件）或 FLUTTER_ROOT，或把 flutter 放进 PATH。',
        1,
    );
}

/** 按 cmd.exe 规则引用一个参数；批处理命令必须整体交给 cmd，不能依赖 shell:true 的拼接。 */
function quoteForCmd(value) {
    if (value === '') {
        return '""';
    }
    if (!/[\s"&|<>^()%!]/.test(value)) {
        return value;
    }
    return `"${value.replace(/"/g, '""')}"`;
}

/** 串行执行一步；错误分类和退出码保留在 BuildError 里，顶层只负责打印。 */
function runStep(label, command, args) {
    console.log(`\n[build-flutter-android] ${label}`);
    console.log(`  $ ${[command, ...args].join(' ')}`);

    // Windows 的 flutter.bat/.cmd 必须交给 cmd.exe；命令行自行引用，避免路径含空格时被拆开。
    const isBatch = process.platform === 'win32' && /\.(?:bat|cmd)$/i.test(command);
    const spawnOptions = {
        cwd: root,
        env: process.env,
        stdio: 'inherit',
    };
    let result;
    if (isBatch) {
        const commandLine = [command, ...args].map(quoteForCmd).join(' ');
        result = spawnSync(process.env.ComSpec || 'cmd.exe', ['/d', '/s', '/c', `"${commandLine}"`], {
            ...spawnOptions,
            windowsVerbatimArguments: true,
        });
    } else {
        result = spawnSync(command, args, spawnOptions);
    }

    if (result.error) {
        if (result.error.code === 'ENOENT') {
            throw new BuildError(`找不到命令 ${command}；请安装它或通过环境变量指定路径。`, 127);
        }
        throw new BuildError(`无法启动 ${command}：${result.error.message}`, 1);
    }
    if (result.signal) {
        throw new BuildError(`${label} 被信号 ${result.signal} 终止。`, 1);
    }
    if (result.status === null) {
        throw new BuildError(`${label} 未正常退出（没有退出码）。`, 1);
    }
    if (result.status !== 0) {
        throw new BuildError(
            `${label} 失败：${command} exited with ${result.status}。`,
            result.status,
        );
    }
}

function validateRepository() {
    for (const relative of [
        'pubspec.yaml',
        'android/app/build.gradle.kts',
        'android/app/src/main/AndroidManifest.xml',
    ]) {
        if (!isFile(path.join(root, relative))) {
            throw new BuildError(
                `仓库根不完整：缺少 ${relative}。脚本应位于仓库的 scripts/ 目录下。`,
                1,
            );
        }
    }
}

function prepareNativeInputs() {
    if (!isFile(prepareScript)) {
        throw new BuildError(`缺少 ${displayPath(prepareScript)}，无法执行 --prepare。`, 1);
    }
    runStep(
        '准备原生输入（prepare-flutter-android-bundle.cjs；只取 pinned 运行时，不编译 Node）',
        process.execPath,
        [prepareScript],
    );
}

/** libnode 与 assets/node/bundle.json 必须成对出现，避免出半套原生输入的包。 */
function inspectNativeInputs() {
    const hasLibnode = isFile(libnodePath);
    const hasBundle = isDirectory(nodeAssetsDir) && isFile(nodeBundlePath);
    if (hasLibnode !== hasBundle) {
        const detail = hasLibnode
            ? `存在 ${displayPath(libnodePath)}，但缺少 ${displayPath(nodeBundlePath)}`
            : `存在 ${displayPath(nodeBundlePath)}，但缺少 ${displayPath(libnodePath)}`;
        throw new BuildError(
            `原生输入不成对：${detail}。两者必须同时存在；可加 --prepare 重新准备。`,
            1,
        );
    }
    return { hasLibnode, hasBundle };
}

function ensureNativeInputs(mode, native) {
    if (native.hasLibnode) {
        return;
    }
    if (mode === 'release') {
        throw new BuildError(
            'release 构建需要 libnode.so 与 assets/node/bundle.json 同时存在；' +
                '请先运行 node scripts/prepare-flutter-android-bundle.cjs，或给本脚本加 --prepare。',
            1,
        );
    }
    console.log(
        '[build-flutter-android] 未找到 libnode.so/assets/node；按 Gradle 现状构建不含 NodeHost 的纯 Dart debug 包。' +
            'productionNodeHost 无法启动；B-04（依赖锁）、B-07（原生输入缺失）仍是阻塞，' +
            '不能把该结果当作功能完整的 debug 应用；B-06（release Vulkan 未证实）只影响 release/设备验证。需要 Node 时加 --prepare。',
    );
}

function checkPageSize(native) {
    if (!native.hasLibnode) {
        return;
    }
    if (!isFile(pageSizeCheck)) {
        throw new BuildError(`缺少 ${displayPath(pageSizeCheck)}，无法执行 16KB 门禁。`, 1);
    }
    runStep(
        '检查 libnode 16KB 页对齐（scripts/check-libnode-16kb.sh，失败原样传播）',
        'bash',
        [pageSizeCheck, libnodePath],
    );
}

function buildFlutter(flutter, mode) {
    if (mode === 'release') {
        console.log(
            '[build-flutter-android] 注意：本脚本不校验 Flutter 版本，也不显式启用或验证 Vulkan。' +
                '若实际使用仓库 pin 的 Flutter 3.47.8，源码审查显示 release 的 SelectedRenderingAPI ' +
                '只可能返回 kImpellerAutoselect 或 kSkiaOpenGLES；autoselect 最终选择哪个后端仍需真机 ' +
                'logcat 验证。Manifest 的 ImpellerBackend=vulkan 仅对 debug/profile 有意义；' +
                'ro.hardware.egl 门禁仍 PENDING。',
        );
    }
    runStep(
        `构建 ${mode} APK`,
        flutter.command,
        [
            'build',
            'apk',
            '--target-platform',
            'android-arm64',
            '--no-pub',
            mode === 'debug' ? '--debug' : '--release',
        ],
    );
    console.log(
        '[build-flutter-android] flutter build apk --target-platform android-arm64 --no-pub 退出码 0。' +
            '本脚本不解析或验证 APK 内容，不宣称 16KB/Vulkan/设备门禁通过；这些结果仍以实际检查为准。',
    );
}

async function main(argv) {
    const options = parseArgs(argv);
    if (options.help) {
        console.log(usage());
        return;
    }

    validateRepository();
    process.chdir(root);

    const flutter = resolveFlutter();
    console.log(`[build-flutter-android] 仓库: ${root}`);
    console.log(`[build-flutter-android] 模式: ${options.mode}`);
    console.log(`[build-flutter-android] Flutter: ${flutter.command}（来源: ${flutter.source}）`);

    if (options.prepare) {
        prepareNativeInputs();
    }

    const native = inspectNativeInputs();
    ensureNativeInputs(options.mode, native);
    checkPageSize(native);
    buildFlutter(flutter, options.mode);
}

main(process.argv.slice(2)).catch((error) => {
    if (error instanceof BuildError) {
        console.error(`[build-flutter-android] ${error.message}`);
        process.exitCode = error.exitCode;
        return;
    }
    console.error(error && error.stack ? error.stack : String(error));
    process.exitCode = 1;
});
