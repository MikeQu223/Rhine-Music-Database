// 按显式白名单组装干净的应用，禁止整目录复制暂存区。
const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve('output/resources');
const out = path.resolve(process.argv[2]);
const files = [
    'archive-baked-surface.bin',
    'archive-baked-surface-bc7.bin',
    'archive-baked-light.bin',
    'archive-baked-normal.bin',
    'archive-cassette.bin',
    'archive-cassette-indices.bin',
    'archive-cassette.json',
    'archive-assembly.bin',
    'archive-assembly-indices.bin',
    'archive-assembly.json',
    ...['archive-cassette', 'archive-assembly'].flatMap((name) =>
        ['.json', '.bin', '-indices.bin'].map((suffix) => `glass/${name}${suffix}`),
    ),
    'glass/glass-surface-bc7.bin',
    'NotoSansSymbols2-Regular.ttf',
    'slots.json',
    'scene-fixture.json',
    'boot-lettering-art.json',
    'misans-glyphs.json',
    ...['light', 'regular', 'demibold', 'bold'].map((w) => `RhineMiSans-${w}.otf`),
];
fs.mkdirSync(out, {
    recursive: true,
});
for (const name of files) {
    fs.mkdirSync(path.dirname(path.join(out, name)), { recursive: true });
    fs.copyFileSync(path.join(root, name), path.join(out, name));
}
const bridge = path.join(root, 'MusicBridge');
const bundle = path.resolve('output/bridge-build');
const target = path.join(out, 'MusicBridge');
fs.mkdirSync(target, {
    recursive: true,
});
// 发布包只放单文件桥接；平台插件和词典资源单独复制。
fs.copyFileSync(path.join(bundle, 'MusicBridge/worker.cjs'), path.join(target, 'worker.cjs'));
for (const name of ['lyrics-source.json', 'LyricsKit-LICENSE', 'NODE-LICENSE']) {
    fs.copyFileSync(path.join(bridge, name), path.join(target, name));
}
fs.copyFileSync(
    path.join(bundle, 'MusicBridge/plugin-control-cli.cjs'),
    path.join(target, 'plugin-control-cli.cjs'),
);
const nodeName = process.platform === 'win32' ? 'node.exe' : 'node';
fs.copyFileSync(path.join(bridge, nodeName), path.join(target, nodeName));
fs.chmodSync(path.join(target, nodeName), 0o755);
for (const name of ['plugins', 'local-plugins', 'kuromoji-dict', 'kuromoji-licenses', 'cantonese-data']) {
    const source = path.join(bundle, 'MusicBridge', name);
    if (fs.existsSync(source)) {
        fs.cpSync(source, path.join(target, name), { recursive: true });
    }
}
fs.copyFileSync('NOTICE', path.join(out, 'NOTICE'));
// 许可证原样复制，不转换字体或替换资源。
fs.copyFileSync('licenses/NotoSansSymbols2-OFL.txt', path.join(out, 'NotoSansSymbols2-OFL.txt'));
fs.copyFileSync('licenses/MiSans-license.pdf', path.join(out, 'MiSans-license.pdf'));
fs.writeFileSync(path.join(out, 'runtime-packages.json'), JSON.stringify({ core: true }, null, 2) + '\n');
console.log(`Clean resources: ${files.length} files, core bridge`);
