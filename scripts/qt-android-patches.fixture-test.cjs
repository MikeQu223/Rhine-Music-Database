// fixture 测试：不碰真实 third_party/qt，只在临时目录里复制真实源文件后跑补丁。
//
// 断言（对应当前 recipe：1 个 patch / 2 个 edit）：
//   (a) 缺上游源码 → exit 1，绝不 SKIP（静默跳过会让「补丁根本没生效」看起来像通过）
//   (b) 干跑只报 .cpp 待改；.h 不在补丁范围
//   (c) 应用成功，且**恰好**只有那两个替换（反推回填必须还原成原始文件）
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
const HDR = 'qtbase/src/plugins/platforms/android/qandroidplatformvulkanwindow.h';
const files = [CPP, HDR];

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
check('recipe 形状：1 个 patch / 2 个 edit / 只动 .cpp，不碰 .h', () => {
    assert.equal(patches.length, 1, 'patch 数量必须为 1');
    const [patch] = patches;
    assert.equal(patch.name, 'android-vulkan-surface-race');
    assert.equal(patch.file, CPP);
    assert.equal(patch.edits.length, 2, 'edit 数量必须为 2');
    assert.ok(!patches.some((p) => p.file === HDR), '.h 不得出现在补丁清单里');
    // 已废弃方案不得回潮
    for (const edit of patch.edits) {
        for (const gone of ['m_vkSurfaceStale', 'destroySurfaceResources']) {
            assert.ok(!edit.find.includes(gone) && !edit.replace.includes(gone), `废弃方案残留：${gone}`);
        }
    }
});

// ---------------------------------------------------------------- 干跑 / 应用
const root = makeFixtureRoot();

check('干跑：只有 .cpp 待应用，.h 不在待改清单', () => {
    assert.deepEqual(pendingQtAndroidPatches(root), [CPP]);
});

check('干跑不写盘：临时目录文件与上游逐字节一致', () => {
    for (const rel of files) assert.equal(read(root, rel), upstream[rel], `${rel} 被干跑改动了`);
});

check('应用补丁：恰好改动 .cpp 一个文件', () => {
    assert.deepEqual(applyQtAndroidPatches(root), [CPP]);
});

check('幂等：第二次应用与干跑都不再改动', () => {
    assert.deepEqual(applyQtAndroidPatches(root), []);
    assert.deepEqual(pendingQtAndroidPatches(root), []);
});

// ---------------------------------------------------------------- (c) 精确两替换
check('恰好两个替换：两个 include 各 +1，原始 include 锚点与旧函数体各归零', () => {
    const cpp = read(root, CPP);
    assert.equal(count(cpp, '#include <QtCore/qcoreapplication.h>'), 1, 'qcoreapplication.h include 数量不对');
    assert.equal(count(cpp, '#include <QtGui/qevent.h>'), 1, 'qevent.h include 数量不对');
    // 原始 include 锚点（三行连续）已被替换掉，但 QSurfaceFormat / qpa 两行仍在
    assert.equal(count(cpp, '#include <QSurfaceFormat>\n#include <qpa/qplatformscreen.h>'), 0, '原始 include 锚点未替换');
    assert.equal(count(cpp, '#include <QSurfaceFormat>'), 1);
    assert.equal(count(cpp, '#include <qpa/qplatformscreen.h>'), 1);
    assert.equal(count(cpp, '#include <qpa/qwindowsysteminterface.h>'), 1);
    // 旧函数体（先销毁再停帧）必须消失
    assert.equal(
        count(cpp, 'if (state <= Qt::ApplicationHidden) {\n        destroyAndClearSurface();\n    }'),
        0,
        '旧的「先销毁后停帧」函数体仍在位',
    );
    // 新增调用点各恰好一次
    assert.equal(count(cpp, 'QPlatformSurfaceEvent surfaceEvent(QPlatformSurfaceEvent::SurfaceAboutToBeDestroyed);'), 1);
    assert.equal(count(cpp, 'QCoreApplication::sendEvent(window(), &surfaceEvent);'), 1);
});

check('只有这两个替换：把替换结果反推回填必须还原成上游原文', () => {
    const cpp = read(root, CPP);
    let rebuilt = cpp;
    for (const edit of patches[0].edits) {
        assert.equal(count(rebuilt, edit.replace), 1, '替换结果出现次数不为 1，无法反推');
        rebuilt = rebuilt.split(edit.replace).join(edit.find);
    }
    assert.equal(rebuilt, upstream[CPP], '.cpp 存在两个替换之外的其他改动（或替换文本被二次污染）');
});

check('上游其它函数与头文件逐字节不变', () => {
    // 头文件不在补丁范围：必须与上游完全一致（含 sha256）
    assert.equal(read(root, HDR), upstream[HDR], '.h 被改动');
    assert.equal(sha256(read(root, HDR)), upstreamSha[HDR], '.h sha256 变化');
    // 其它函数体逐字节保留（这些是真实上游实现，本 recipe 明确不修）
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
check('锚点缺失必须抛错（绝不静默略过）', () => {
    const broken = makeFixtureRoot();
    const cppPath = path.join(broken, 'third_party', 'qt', CPP);
    const tampered = fs
        .readFileSync(cppPath, 'utf8')
        .replace('state <= Qt::ApplicationHidden', 'state < Qt::ApplicationHidden');
    assert.notEqual(tampered, fs.readFileSync(cppPath, 'utf8'), '篡改没生效，用例本身失效');
    fs.writeFileSync(cppPath, tampered);
    try {
        assert.throws(() => applyQtAndroidPatches(broken), /anchor mismatch in .*qandroidplatformvulkanwindow\.cpp/);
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
            /anchor mismatch in .*qandroidplatformvulkanwindow\.cpp: expected 1 occurrence\(s\), found 2/,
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
