// fixture 测试：不碰真实 third_party/qt，只在临时目录里复制真实源文件后跑补丁。
//
// 断言：Vulkan lifecycle patch + separately registered attachment-generation API。
//   (a) 缺上游源码 → exit 1，绝不 SKIP（静默跳过会让「补丁根本没生效」看起来像通过）
//   (b) 干跑列出三个有明确recipe的Qt源文件
//   (c) 应用成功，且逐文件反推回填必须还原成原始文件
//   (d) 幂等：二次应用与干跑都不再改动
//   (e) applicationStateChanged 隐藏分支的执行代码顺序：基类槽（停帧）→
//       SurfaceAboutToBeDestroyed（同步 sendEvent，释放 swapchain）→ destroyAndClearSurface()
//       —— 顺序断言一律在**去注释**的代码上做，避免注释里同名文字恒真
//   (f) 锚点缺失 / 锚点重复都必须抛错，绝不静默略过
//   (g) 上游其它函数与头文件逐字节不变；已废弃的「失效标记 + 延迟销毁」方案不得回潮
//   (h) 不引入每帧同步 / 阻塞跨线程 / 发明 API
//
// 跑法（174 工作树里 third_party/qt 是未初始化的空子模块，必须指向只读主树）：
//   QT_ANDROID_SOURCE_ROOT=/home/aibeto/code/Rhine-Music-Database/third_party/qt \
//     node scripts/qt-android-patches.fixture-test.cjs
//
// 临时目录策略：每个 fixture 目录跑完都**保留**并打印绝对路径（禁永久删），
// 便于失败后直接进去比对；脚本不清理任何历史 tmp 内容。
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const repoRoot = path.resolve(__dirname, '..');
const qtRoot = process.env.QT_ANDROID_SOURCE_ROOT || path.join(repoRoot, 'third_party', 'qt');

const CPP = 'qtbase/src/plugins/platforms/android/qandroidplatformvulkanwindow.cpp';
const EMBEDDING_CPP = 'qtbase/src/plugins/platforms/android/androidwindowembedding.cpp';
const EMBEDDING_HDR = 'qtbase/src/plugins/platforms/android/androidwindowembedding.h';
const HDR = 'qtbase/src/plugins/platforms/android/qandroidplatformvulkanwindow.h';
const files = [CPP, EMBEDDING_CPP, EMBEDDING_HDR, HDR];

// (a) 缺源码必须失败。旧版本这里 print SKIP 后 exit 0，等于把「没测」当成「过了」。
const missing = files.filter((rel) => !fs.existsSync(path.join(qtRoot, rel)));
if (missing.length) {
    console.error(
        `FAIL: 找不到上游源码，无法生成 fixture：\n` +
            missing.map((rel) => `  ${path.join(qtRoot, rel)}`).join('\n') +
            `\n请把 QT_ANDROID_SOURCE_ROOT 指向已初始化的 qtbase 源码树。缺源码不是 SKIP。`,
    );
    process.exit(1);
}

const { applyQtAndroidPatches, pendingQtAndroidPatches, patches } = require('./qt-android-patches.cjs');

const sha256 = (buf) => crypto.createHash('sha256').update(buf).digest('hex');
const upstream = Object.fromEntries(files.map((rel) => [rel, fs.readFileSync(path.join(qtRoot, rel), 'utf8')]));
const upstreamSha = Object.fromEntries(files.map((rel) => [rel, sha256(upstream[rel])]));

/** 造一个临时 root，其 third_party/qt 下是本机真实源文件的副本。 */
function makeFixtureRoot() {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'qt-android-patch-fixture-'));
    for (const rel of files) {
        const dst = path.join(root, 'third_party', 'qt', rel);
        fs.mkdirSync(path.dirname(dst), { recursive: true });
        fs.copyFileSync(path.join(qtRoot, rel), dst);
    }
    return root;
}

const read = (root, rel) => fs.readFileSync(path.join(root, 'third_party', 'qt', rel), 'utf8');
const write = (root, rel, text) => fs.writeFileSync(path.join(root, 'third_party', 'qt', rel), text);

/** 去掉 // 与 /* *\/ 注释，避免把注释里的示例文字当成真实调用（顺序断言必须在代码上做）。 */
function stripComments(src) {
    return src
        .replace(/\/\*[\s\S]*?\*\//g, '')
        .split('\n')
        .map((line) => line.replace(/\/\/.*$/, ''))
        .join('\n');
}

const count = (haystack, needle) => haystack.split(needle).length - 1;

/**
 * 临时目录一律**保留**并打印绝对路径（禁永久删）：失败时可以直接进去比对源码，
 * 也避免误删别人的 /tmp 内容。不主动清理任何历史 tmp 目录。
 */
function keepTmpDir(dir) {
    console.log(`保留临时目录（禁永久删）：${dir}`);
}

/** 截出 `signature` 起、到 `nextSignature` 之前的函数体（不含注释）。 */
function bodyBetween(src, signature, nextSignature) {
    const start = src.indexOf(signature);
    assert.notEqual(start, -1, `找不到函数起点：${signature}`);
    const end = src.indexOf(nextSignature, start + signature.length);
    assert.notEqual(end, -1, `找不到函数终点（${nextSignature}）`);
    return src.slice(start, end);
}

const failures = [];
function check(name, fn) {
    try {
        fn();
        console.log(`ok   ${name}`);
    } catch (e) {
        failures.push(`${name}: ${e.message}`);
        console.log(`FAIL ${name}: ${e.message}`);
    }
}

// ---------------------------------------------------------------- (a) 自检
check('缺上游源码时子进程退出码为 1（不是 SKIP / 0）', () => {
    const empty = fs.mkdtempSync(path.join(os.tmpdir(), 'qt-android-patch-nosrc-'));
    try {
        const r = spawnSync(process.execPath, [__filename], {
            env: { ...process.env, QT_ANDROID_SOURCE_ROOT: empty },
            encoding: 'utf8',
        });
        assert.equal(r.status, 1, `期望 exit 1，实际 ${r.status}；stderr=${String(r.stderr).trim()}`);
        assert.match(String(r.stderr), /缺源码不是 SKIP/);
        assert.doesNotMatch(String(r.stdout), /^SKIP/m, '不允许 SKIP 语义');
    } finally {
        keepTmpDir(empty);
    }
});

// ---------------------------------------------------------------- 元数据
check('recipe 保留 stock createRootWindow ABI，并分别patch header与native implementation', () => {
    assert.equal(patches.length, 3);
    const byFile = Object.fromEntries(patches.map((patch) => [patch.file, patch]));
    assert.deepEqual(Object.keys(byFile).sort(), [CPP, EMBEDDING_CPP, EMBEDDING_HDR].sort());
    assert.equal(byFile[CPP].edits.length, 2);
    assert.equal(byFile[EMBEDDING_HDR].edits.length, 1);
    assert.equal(byFile[EMBEDDING_CPP].edits.length, 2);
    for (const patch of patches) {
        for (const edit of patch.edits) {
            for (const gone of ['m_vkSurfaceStale', 'destroySurfaceResources']) {
                assert.ok(!edit.find.includes(gone) && !edit.replace.includes(gone), `废弃方案残留：${gone}`);
            }
        }
    }
});

// ---------------------------------------------------------------- 干跑 / 应用
const root = makeFixtureRoot();

check('干跑列出全部尚未应用的Qt源文件', () => {
    assert.deepEqual(pendingQtAndroidPatches(root), [EMBEDDING_HDR, EMBEDDING_CPP, CPP]);
});

check('干跑不写盘：临时目录文件与上游逐字节一致', () => {
    for (const rel of files) assert.equal(read(root, rel), upstream[rel], `${rel} 被干跑改动了`);
});

check('应用补丁：恰好改动三个声明/实现文件', () => {
    assert.deepEqual(applyQtAndroidPatches(root), [EMBEDDING_HDR, EMBEDDING_CPP, CPP]);
});

check('token-aware native root keeps the stock JNI API and deletes only rejected roots', () => {
    const native = stripComments(read(root, EMBEDDING_CPP));
    const header = stripComments(read(root, EMBEDDING_HDR));
    const legacy = bodyBetween(native, 'void createRootWindow(JNIEnv *, jclass, QtJniTypes::View rootView,', '\n    void deleteWindow');
    const create = bodyBetween(native, 'void createRootWindowForAttachment(', '\n    bool registerNatives');
    assert.match(legacy, /QMetaObject::invokeMethod/);
    assert.match(header, /void createRootWindow\(JNIEnv \*, jclass, QtJniTypes::View rootView,/);
    assert.match(header, /void createRootWindowForAttachment\([\s\S]*?jlong attachmentGeneration\)/);
    assert.match(header, /Q_DECLARE_JNI_NATIVE_METHOD_IN_CURRENT_SCOPE\(createRootWindowForAttachment\)/);
    assert.match(create, /jlong\s+attachmentGeneration/);
    assert.match(create, /\[rootView,\s*x,\s*y,\s*width,\s*height,\s*attachmentGeneration\]/);
    assert.match(create, /createWindowForAttachment/);
    assert.match(create, /if\s*\(!accepted\)[\s\S]*?parentWindow->deleteLater\(\)/);
    assert.match(native, /Q_JNI_NATIVE_SCOPED_METHOD\(createRootWindow, QtAndroidWindowEmbedding\)/);
    assert.match(native, /Q_JNI_NATIVE_SCOPED_METHOD\(createRootWindowForAttachment, QtAndroidWindowEmbedding\)/);
});

check('幂等：第二次应用与干跑都不再改动', () => {
    assert.deepEqual(applyQtAndroidPatches(root), []);
    assert.deepEqual(pendingQtAndroidPatches(root), []);
});

// ---------------------------------------------------------------- (c) 精确函数/多文件反向还原
check('Vulkan顺序补丁只增加两个include并替换目标函数', () => {
    const cpp = read(root, CPP);
    assert.equal(count(cpp, '#include <QtCore/qcoreapplication.h>'), 1, 'qcoreapplication.h include数量不对');
    assert.equal(count(cpp, '#include <QtGui/qevent.h>'), 1, 'qevent.h include数量不对');
    assert.equal(count(cpp, '#include <QSurfaceFormat>'), 1);
    assert.equal(count(cpp, '#include <qpa/qplatformscreen.h>'), 1);
    assert.equal(count(cpp, '#include <qpa/qwindowsysteminterface.h>'), 1);
    assert.equal(count(cpp, 'if (state <= Qt::ApplicationHidden) {\n        destroyAndClearSurface();\n    }'), 0);
    assert.equal(count(cpp, 'QPlatformSurfaceEvent surfaceEvent(QPlatformSurfaceEvent::SurfaceAboutToBeDestroyed);'), 1);
    assert.equal(count(cpp, 'QCoreApplication::sendEvent(window(), &surfaceEvent);'), 1);
});

check('三个patch文件分别反向还原为上游原文', () => {
    for (const patch of patches) {
        let rebuilt = read(root, patch.file);
        for (const edit of [...patch.edits].reverse()) {
            assert.equal(count(rebuilt, edit.replace), 1, `${patch.file}: replacement出现次数不为1`);
            rebuilt = rebuilt.split(edit.replace).join(edit.find);
        }
        assert.equal(rebuilt, upstream[patch.file], `${patch.file}: 存在recipe之外的改动`);
    }
});

check('未列入recipe的Qt头文件逐字节不变', () => {
    assert.equal(read(root, HDR), upstream[HDR], '.h被改动');
    assert.equal(sha256(read(root, HDR)), upstreamSha[HDR], '.h sha256变化');
    // 其它函数体逐字节保留（这些是真实上游实现，本recipe明确不修）
    const stripped = stripComments(read(root, CPP));
    for (const sig of [
        'void QAndroidPlatformVulkanWindow::setGeometry(const QRect &rect)',
        'QSurfaceFormat QAndroidPlatformVulkanWindow::format() const',
        'void QAndroidPlatformVulkanWindow::clearSurface()',
        'void QAndroidPlatformVulkanWindow::destroyAndClearSurface()',
        'VkSurfaceKHR *QAndroidPlatformVulkanWindow::vkSurface()',
    ]) {
        const before = bodyBetween(stripComments(upstream[CPP]), sig, '\n}\n');
        const after = bodyBetween(stripped, sig, '\n}\n');
        assert.equal(after, before, `上游函数被改动：${sig}`);
    }
    // destroyAndClearSurface 仍走上游的 destroySurface() + clearSurface()
    const dac = bodyBetween(stripped, 'void QAndroidPlatformVulkanWindow::destroyAndClearSurface()', '\n}\n');
    assert.match(dac, /destroySurface\(\);/, 'destroyAndClearSurface 丢了 destroySurface()');
    assert.match(dac, /clearSurface\(\);/, 'destroyAndClearSurface 应保持上游的 clearSurface() 调用');
});

// ---------------------------------------------------------------- (e) 执行顺序（去注释）
check('隐藏分支执行顺序（去注释）：基类槽 → SurfaceAboutToBeDestroyed 同步 sendEvent → destroyAndClearSurface', () => {
    const code = stripComments(read(root, CPP));
    const fn = bodyBetween(
        code,
        'void QAndroidPlatformVulkanWindow::applicationStateChanged(Qt::ApplicationState state)',
        'QSurfaceFormat QAndroidPlatformVulkanWindow::format',
    );

    const blockStart = fn.indexOf('if (state <= Qt::ApplicationHidden) {');
    assert.notEqual(blockStart, -1, '隐藏分支不在位');
    const blockEnd = fn.indexOf('return;', blockStart);
    assert.notEqual(blockEnd, -1, '隐藏分支缺少 return 收尾');
    const block = fn.slice(blockStart, blockEnd);

    const base = block.indexOf('QAndroidPlatformWindow::applicationStateChanged(state);');
    const event = block.indexOf('QPlatformSurfaceEvent surfaceEvent(QPlatformSurfaceEvent::SurfaceAboutToBeDestroyed);');
    const send = block.indexOf('QCoreApplication::sendEvent(window(), &surfaceEvent);');
    const destroy = block.indexOf('destroyAndClearSurface();');

    assert.ok(base !== -1, '缺少基类槽调用');
    assert.ok(event !== -1, '缺少 SurfaceAboutToBeDestroyed 构造');
    assert.ok(send !== -1, '缺少同步 sendEvent');
    assert.ok(destroy !== -1, '缺少 destroyAndClearSurface()');

    // 顺序是硬要求；特别注意「先销毁再停帧」正是 tombstone 的来源，必须被这条卡住
    assert.ok(base < event, '顺序错：基类槽（停帧屏障）必须在 SurfaceAboutToBeDestroyed 之前');
    assert.ok(event < send, '顺序错：事件必须先构造再投递');
    assert.ok(send < destroy, '顺序错：SurfaceAboutToBeDestroyed 必须在 destroyAndClearSurface() 之前');
    assert.ok(
        block.indexOf('destroyAndClearSurface();', destroy + 1) === -1,
        '隐藏分支只允许销毁一次',
    );
    assert.ok(!/postEvent\s*\(\s*(new\s+)?QPlatformSurfaceEvent/.test(code), '不允许异步投递平台 surface 事件');
    assert.ok(
        block.includes('if (m_nativeWindow || m_vkSurface)'),
        '销毁必须被「确实有窗口/surface」守卫',
    );

    // 恢复路径仍要落到基类槽（且整函数内基类槽恰好两处：隐藏分支 + 恢复分支）
    assert.equal(count(fn, 'QAndroidPlatformWindow::applicationStateChanged(state);'), 2, '基类槽调用应为 2 处（隐藏 + 恢复）');
    assert.ok(
        fn.indexOf('QAndroidPlatformWindow::applicationStateChanged(state);', blockEnd) !== -1,
        '恢复分支缺少基类槽调用',
    );
});

check('不引入每帧同步 / 阻塞跨线程调用 / 发明 API', () => {
    const after = stripComments(read(root, CPP));
    const before = stripComments(upstream[CPP]);
    for (const banned of ['vkQueueWaitIdle(', 'vkDeviceWaitIdle(', 'Qt::BlockingQueuedConnection', 'handlePlatformSurfaceEvent']) {
        assert.equal(count(after, banned), count(before, banned), `补丁不得引入 ${banned}`);
    }
    assert.equal(count(after, 'Qt::BlockingQueuedConnection'), 0, '出现 BlockingQueuedConnection');
    for (const gone of ['m_vkSurfaceStale', 'destroySurfaceResources']) {
        assert.equal(count(after, gone), 0, `废弃方案回潮：${gone}`);
    }
});

// ---------------------------------------------------------------- (f) 锚点失配
check('后续patch锚点缺失时抛错且不写入任何已暂存文件', () => {
    const broken = makeFixtureRoot();
    const cppPath = path.join(broken, 'third_party', 'qt', EMBEDDING_CPP);
    const headerBefore = read(broken, EMBEDDING_HDR);
    const brokenText = read(broken, EMBEDDING_CPP).replace(
        'bool registerNatives(QJniEnvironment& env)',
        'bool registerNativesMissing(QJniEnvironment& env)',
    );
    assert.notEqual(brokenText, read(broken, EMBEDDING_CPP), '篡改没生效，用例本身失效');
    fs.writeFileSync(cppPath, brokenText);
    try {
        assert.throws(() => applyQtAndroidPatches(broken), /anchor mismatch in .*androidwindowembedding\.cpp/);
        assert.equal(read(broken, EMBEDDING_HDR), headerBefore,
                     'later-file anchor failure must not partially write the staged header');
        assert.equal(read(broken, CPP), upstream[CPP], 'later-file failure must not apply the final Vulkan patch');
    } finally {
        keepTmpDir(broken);
    }
});

check('锚点重复必须抛错（命中次数必须严格等于 expect）', () => {
    const broken = makeFixtureRoot();
    const cppPath = path.join(broken, 'third_party', 'qt', CPP);
    const text = fs.readFileSync(cppPath, 'utf8');
    const anchor = '#include <QSurfaceFormat>\n#include <qpa/qplatformscreen.h>\n#include <qpa/qwindowsysteminterface.h>';
    assert.equal(count(text, anchor), 1, '原始 include 锚点应为 1 处，用例前提不成立');
    const duplicated = text.replace(anchor, `${anchor}\n${anchor}`);
    fs.writeFileSync(cppPath, duplicated);
    try {
        assert.throws(
            () => applyQtAndroidPatches(broken),
            /anchor mismatch in .*qandroidplatformvulkanwindow\.cpp: expected 1 pending occurrence\(s\), found 2/,
        );
        // 抛错时不得写盘：文件仍是篡改后的原文，没有半个补丁落进去
        assert.equal(read(broken, CPP), duplicated, '抛错路径不应写盘');
    } finally {
        keepTmpDir(broken);
    }
});

// ---------------------------------------------------------------- (g) 只读主树
check('全程没有写真实 third_party/qt（sha256 不变）', () => {
    for (const rel of files) {
        assert.equal(sha256(fs.readFileSync(path.join(qtRoot, rel), 'utf8')), upstreamSha[rel], `真实树被改动：${rel}`);
    }
});

keepTmpDir(root);

console.log(
    `\nsource root: ${qtRoot}\n` +
        files.map((rel) => `  ${rel}  sha256=${upstreamSha[rel]}`).join('\n'),
);

if (failures.length) {
    console.error(`\n${failures.length} 项失败`);
    process.exit(1);
}
console.log('\nqt-android-patches fixture: all checks passed');
