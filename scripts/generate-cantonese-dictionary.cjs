// Run with the two pinned upstream checkouts listed in MusicBridge/cantonese-data/NOTICE.txt.
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { brotliCompressSync, constants } = require('node:zlib');
const { maxWordLength } = require('../MusicBridge/cantonese-dictionary.cjs');

const [rime, opencc] = process.argv.slice(2);
const destination = path.resolve(__dirname, '../MusicBridge/cantonese-data');
const words = new Map();

function checkRevision(directory, expected) {
    if (
        !directory ||
        execFileSync('git', ['-C', directory, 'rev-parse', 'HEAD'], { encoding: 'utf8' }).trim() !== expected
    ) {
        throw new Error(`Expected a checkout of ${expected}`);
    }
}

function lines(directory, file) {
    return fs.readFileSync(path.join(directory, file), 'utf8').split(/\r?\n/);
}

checkRevision(rime, '259f0e48bba840c3a2e0d117539e96937f3d89bc');
checkRevision(opencc, '556ed22496d650bd0b13b6c163be9814637970ae');

// OpenCC t2s uses the longest matching phrase before its character-level fallback.
const simplified = new Map();
let maxMappingLength = 1;
for (const file of ['TSCharacters.txt', 'TSPhrases.txt']) {
    for (const line of lines(opencc, 'data/dictionary/' + file)) {
        const [original, aliases] = line.split('\t');
        if (aliases) {
            simplified.set(original, aliases.split(' ')[0]);
            maxMappingLength = Math.max(maxMappingLength, [...original].length);
        }
    }
}

function simplify(chars) {
    let result = '';
    for (let at = 0; at < chars.length;) {
        let length = Math.min(maxMappingLength, chars.length - at);
        let replacement;
        while (length > 0 && replacement === undefined) {
            replacement = simplified.get(chars.slice(at, at + length).join(''));
            if (replacement === undefined) {
                length--;
            }
        }
        result += replacement ?? chars[at];
        at += length || 1;
    }
    return result;
}

function add(word, reading) {
    if (!words.has(word)) {
        words.set(word, new Set());
    }
    words.get(word).add(reading);
}

for (const file of ['jyut6ping3.chars.dict.yaml', 'jyut6ping3.words.dict.yaml']) {
    for (const line of lines(rime, file)) {
        const [word, reading] = line.split('\t');
        if (!reading || !/^\p{Script=Han}+$/u.test(word) || !/^(?:[a-z]+[1-6] )*[a-z]+[1-6]$/.test(reading)) {
            continue;
        }
        const chars = [...word];
        if (chars.length > maxWordLength || chars.length !== reading.split(' ').length) {
            continue;
        }
        add(word, reading);
        const alias = simplify(chars);
        if (alias !== word && [...alias].length === chars.length) {
            add(alias, reading);
        }
    }
}
// The source lists 好 as both hou2 and hou3, but omits the common greeting as a word.
add('你好', 'nei5 hou2');

const rows = Array.from(words, ([word, readings]) => word + '\t' + [...readings].sort().join(',')).sort();
const packed = brotliCompressSync(Buffer.from(rows.join('\n')), {
    params: {
        [constants.BROTLI_PARAM_QUALITY]: 10,
        [constants.BROTLI_PARAM_MODE]: constants.BROTLI_MODE_TEXT,
    },
});
fs.mkdirSync(destination, { recursive: true });
fs.writeFileSync(path.join(destination, 'readings.tsv.br'), packed);
fs.copyFileSync(path.join(rime, 'LICENSE-CC-BY'), path.join(destination, 'Rime-CC-BY-4.0.txt'));
fs.copyFileSync(path.join(opencc, 'LICENSE'), path.join(destination, 'OpenCC-Apache-2.0.txt'));
fs.copyFileSync(path.join(opencc, 'AUTHORS'), path.join(destination, 'OpenCC-AUTHORS.txt'));
console.log(`${rows.length} words, ${packed.length} bytes`);
