const assert = require('node:assert/strict');
const path = require('node:path');
const fs = require('node:fs');
const { spawn } = require('node:child_process');
const { createInterface } = require('node:readline');
const { bridgeRuntime } = require('./fixtures/bridge-runtime.cjs');

/** 检查本地歌词归一化 */
async function main() {
    const { bridge, runtime } = bridgeRuntime();
    const cases = [
        ['timed', '[00:01.00]第一句\n[00:03.50]第二句'],
        ['plain', '本地纯文本歌词'],
        ['invalid', 123],
        ['korean', '[00:01.00]별빛을 따라 걷는 밤\n[00:02.00]우리의 노래'],
    ];
    const encodingCases = require('./fixtures/lyrics-encodings.json');
    for (const sample of encodingCases) {
        cases.push([sample.name, { contentBase64: sample.base64 }]);
    }
    cases.push(['bad-base64', { contentBase64: '!!!!' }]);
    cases.push(['utf8-fallback', { content: '[00:01.00]内嵌歌词', contentBase64: '//4AAAE=' }]);
    const desktopFurigana = ['darwin', 'win32'].includes(process.platform);
    const cantoneseLines = [
        { text: '👋你好', romaji: 'nei⁵hou' },
        { text: '銀行行路' },
        { text: '银行', romaji: 'ngan4 hong2' },
        { text: '好', romaji: 'hou' },
        { text: '你你好', romaji: 'nei5 hou2' },
        { text: '我 like 你', romaji: 'ngo5 like nei5' },
        { text: '廣東話' },
        { text: '我佢唔食魚月', romaji: 'ngo5 keoi5 m4 sik6 jyu4 jyut6' },
        { text: '香港', romaji: 'unknown spelling' },
        { text: '想吳春追', romaji: 'soeng2 ng4 ceon1 zeoi1' },
    ];
    // 词尾长音采用词典拼写；中间音拍或整词读音不同时保留来源。
    const longVowelCases = [
        ['今日', 'kyo', 0, 2, 'きょう'],
        ['今日', 'kyou', 0, 2, 'きょう'],
        ['今日', 'kyō', 0, 2, 'きょう'],
        ['今日', 'kyô', 0, 2, 'きょう'],
        ['今日', 'kyoo', 0, 2, 'きょう'],
        ['今日', 'きょー', 0, 2, 'きょう'],
        ['春', 'haruu', 0, 1, 'はる'],
        ['東京', 'tokyou', 0, 2, 'ときょう'],
        ['東京', 'tokyo', 0, 2, 'ときょ'],
        ['今日', 'konnichi', 0, 2, 'こんにち'],
        ['また今日から', 'matakyokara', 2, 2, 'きょう'],
    ];
    if (desktopFurigana) {
        cases.push(
            [
                'furigana',
                {
                    lines: [
                        { text: '今日、何を食べる？', romaji: 'Kyō, nani o taberu?' },
                        { text: '👋 夏の思い出' },
                        { text: 'これが運命だ', romaji: 'kore ga sadame da' },
                        {
                            text: '借金ボウルでチンチロハイボール',
                            romaji: 'syakkin bouru de tintiro haibōru',
                        },
                        {
                            text: '温泉旅行3泊4日食事付き',
                            romaji: 'onsen ryokou sanpaku yokka shokuji tsuki',
                        },
                        { text: '運命の時空', romaji: 'sadamenosora' },
                        { text: '運命の時空', romaji: 'sadame no no sora' },
                        {
                            text: '借金ボウルでチンチロハイボール',
                            romaji: 'karigane bouru de chinchiro highball',
                        },
                        { text: 'そう思う', romaji: 'sou omou' },
                        { text: 'そう思う', romaji: 'souomou' },
                        { text: '救う' },
                        { text: '世界', romaji: 'sekai sekai' },
                    ],
                },
                '/local/furigana',
            ],
            [
                'furigana-long-vowels',
                { lines: longVowelCases.map(([text, romaji]) => ({ text, romaji })) },
                '/local/furigana',
            ],
            ['furigana-chinese', { lines: [{ text: '今天的歌' }] }, '/local/furigana'],
            ['furigana-invalid', { lines: [{}] }, '/local/furigana'],
            ['cantonese-yale', { lines: cantoneseLines }, '/local/cantonese'],
            ['cantonese-jyutping', { lines: cantoneseLines, spelling: 'jyutping' }, '/local/cantonese'],
            [
                'cantonese-other-scheme',
                { lines: [{ text: '你好', romaji: 'ni3 hao3' }], sourceScheme: 'pinyin' },
                '/local/cantonese',
            ],
            ['cantonese-invalid', { lines: [{}] }, '/local/cantonese'],
        );
    }
    const optionalCases = [];
    if (process.argv[3]) {
        const root = path.resolve(process.argv[3]);
        for (const file of fs.readdirSync(root, { recursive: true })) {
            if (path.extname(file).toLowerCase() === '.lrc') {
                const request = { contentBase64: fs.readFileSync(path.join(root, file)).toString('base64') };
                cases.push([file, request]);
                optionalCases.push(file);
            }
        }
    }
    const child = spawn(runtime, [path.join(bridge, 'worker.cjs')], {
        cwd: bridge,
        stdio: ['pipe', 'pipe', 'pipe'],
    });
    let errors = '';
    child.stderr.on('data', (chunk) => {
        errors += chunk;
    });
    const timeout = setTimeout(() => child.kill(), 10000);
    const responses = new Map();
    const exited = new Promise((resolve, reject) => {
        child.on('error', reject);
        child.stdin.on('error', reject);
        // close 在 stderr 读完后触发，保留模块加载失败的原始原因。
        child.on('close', (code, signal) => {
            clearTimeout(timeout);
            if (code === 0) {
                resolve();
            } else {
                reject(new Error(`Local lyrics worker failed (${code ?? signal}): ${errors}`));
            }
        });
    });
    createInterface({ input: child.stdout }).on('line', (line) => {
        const response = JSON.parse(line);
        responses.set(response.id, response.body);
        if (responses.size === cases.length) {
            child.stdin.end();
        }
    });
    for (const [id, content, route = '/local/lyrics'] of cases) {
        child.stdin.write(
            JSON.stringify({
                id,
                route,
                params: typeof content === 'object' ? content : { content },
                cookies: {},
            }) + '\n',
        );
    }
    try {
        await exited;
    } finally {
        clearTimeout(timeout);
        if (child.exitCode === null) {
            child.kill();
        }
    }
    const timed = responses.get('timed');
    assert.equal(timed.code, 200);
    assert.equal(timed.document.source, 'local');
    assert.equal(timed.document.timing, 'line');
    assert.deepEqual(
        timed.document.lines.map((line) => line.startMs),
        [1000, 3500],
    );
    assert.equal(responses.get('plain').document.plainText, '本地纯文本歌词');
    assert.equal(responses.get('invalid').code, 400);
    assert.equal(responses.get('korean').document.lines[0].text, '별빛을 따라 걷는 밤');
    for (const sample of encodingCases) {
        const result = responses.get(sample.name);
        assert.equal(result.code, 200, sample.name);
        assert.equal(
            result.document.lines.length
                ? result.document.lines.map((line) => line.text).join('\n')
                : result.document.plainText,
            sample.text.replace(/\[\d+:\d+\.\d+\]/g, '').trim(),
            sample.name,
        );
    }
    assert.equal(responses.get('bad-base64').code, 400);
    assert.equal(responses.get('utf8-fallback').document.plainText, '内嵌歌词');
    if (desktopFurigana) {
        assert.deepEqual(responses.get('furigana'), {
            code: 200,
            value: [
                [
                    { start: 0, length: 2, reading: 'きょう' },
                    { start: 3, length: 1, reading: 'なに' },
                    { start: 5, length: 1, reading: 'た' },
                ],
                [
                    { start: 3, length: 1, reading: 'なつ' },
                    { start: 5, length: 1, reading: 'おも' },
                    { start: 7, length: 1, reading: 'で' },
                ],
                [{ start: 3, length: 2, reading: 'さだめ' }],
                [{ start: 0, length: 2, reading: 'しゃっきん' }],
                [
                    { start: 0, length: 2, reading: 'おんせん' },
                    { start: 2, length: 2, reading: 'りょこう' },
                    { start: 4, length: 4, reading: 'さんぱくよっか' },
                    { start: 8, length: 2, reading: 'しょくじ' },
                    { start: 10, length: 1, reading: 'つ' },
                ],
                [
                    { start: 0, length: 2, reading: 'さだめ' },
                    { start: 3, length: 2, reading: 'そら' },
                ],
                [],
                [{ start: 0, length: 2, reading: 'かりがね' }],
                [{ start: 2, length: 1, reading: 'おも' }],
                [{ start: 2, length: 1, reading: 'おも' }],
                [{ start: 0, length: 1, reading: 'すく' }],
                [],
            ],
        });
        const longVowels = responses.get('furigana-long-vowels');
        assert.equal(longVowels.code, 200);
        assert.equal(longVowels.value.length, longVowelCases.length);
        for (const [index, [text, romaji, start, length, reading]] of longVowelCases.entries()) {
            assert.deepEqual(longVowels.value[index], [{ start, length, reading }], `${text} / ${romaji}`);
        }
        assert.deepEqual(responses.get('furigana-chinese'), { code: 200, value: [] });
        assert.equal(responses.get('furigana-invalid').code, 400);
        const yale = responses.get('cantonese-yale');
        assert.equal(yale.code, 200);
        assert.deepEqual(yale.value[0], [
            { start: 2, length: 1, reading: 'néih' },
            { start: 3, length: 1, reading: 'hóu' },
        ]);
        assert.equal(yale.lineReadings[0], 'néih hóu');
        assert.equal(yale.lineReadings[1], 'ngàhn hòhng hàahng louh');
        assert.equal(yale.lineReadings[2], 'ngàhn hóng');
        assert.equal(yale.lineReadings[3], '');
        assert.deepEqual(yale.value[3], []);
        assert.deepEqual(yale.value[4], [{ start: 2, length: 1, reading: 'hóu' }]);
        assert.equal(yale.lineReadings[5], 'ngóh like néih');
        assert.deepEqual(
            yale.value[5].map((span) => span.start),
            [0, 7],
        );
        assert.equal(yale.lineReadings[6], 'gwóng dūng wá');
        assert.equal(yale.lineReadings[7], 'ngóh kéuih m̀h sihk yùh yuht');
        assert.equal(yale.lineReadings[8], 'unknown spelling');
        assert.deepEqual(yale.value[8], []);
        assert.equal(yale.lineReadings[9], 'séung ǹgh chēun jēui');
        const jyutping = responses.get('cantonese-jyutping');
        assert.equal(jyutping.code, 200);
        assert.deepEqual(jyutping.lineReadings.slice(0, 4), [
            'nei⁵ hou²',
            'ngan⁴ hong⁴ haang⁴ lou⁶',
            'ngan⁴ hong²',
            'hou',
        ]);
        assert.deepEqual(responses.get('cantonese-other-scheme'), {
            code: 200,
            value: [[]],
            lineReadings: ['ni3 hao3'],
        });
        assert.equal(responses.get('cantonese-invalid').code, 400);
    }
    for (const id of optionalCases) {
        const result = responses.get(id);
        assert.equal(result.code, 200, id);
        assert.ok(result.document.lines.length || result.document.plainText, id);
    }
    console.log(
        'Local lyrics private IPC passed; encoding fixtures:',
        encodingCases.length,
        'real files:',
        optionalCases.length,
    );
}
main().catch((error) => {
    console.error(error);
    process.exitCode = 1;
});
