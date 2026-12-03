'use strict';

const fs = require('node:fs');
const path = require('node:path');

const han = /[\p{Script=Han}々〆]/u;
const kana = /[\p{Script=Hiragana}\p{Script=Katakana}]/u;
let tokenizerPromise;

function tokenizer() {
    if (!tokenizerPromise) {
        const kuromoji = require('kuromoji');
        const bundled = path.join(__dirname, 'kuromoji-dict');
        const dicPath = fs.existsSync(bundled) ? bundled : path.join(__dirname, 'node_modules/kuromoji/dict');
        tokenizerPromise = new Promise((resolve, reject) => {
            kuromoji.builder({ dicPath }).build((error, instance) => {
                if (error) {
                    reject(error);
                } else {
                    resolve(instance);
                }
            });
        }).catch((error) => {
            tokenizerPromise = undefined;
            throw error;
        });
    }
    return tokenizerPromise;
}

const hiraganaReading = /^[\p{Script=Hiragana}ー]+$/u;
const romanizationPieces =
    /[\p{Script=Latin}\p{M}'’]+|\p{Decimal_Number}+|[\p{Script=Hiragana}\p{Script=Katakana}ー]+/gu;
const longVowels = {
    ā: 'aa',
    ī: 'ii',
    ū: 'uu',
    ē: 'ee',
    ō: 'ou',
    â: 'aa',
    î: 'ii',
    û: 'uu',
    ê: 'ee',
    ô: 'ou',
};
const vowels = { あ: 'a', い: 'i', う: 'u', え: 'e', お: 'o' };
const moraVowels = new Map();
const MAX_ALIGNMENT_CELLS = 750000;

function hiragana(value, toHiragana) {
    return toHiragana(value.normalize('NFKC'), { convertLongVowelMark: false });
}

function moraVowel(char, toRomaji) {
    if (!moraVowels.has(char)) {
        const end = hiraganaReading.test(char) ? toRomaji(char).at(-1) : '';
        moraVowels.set(char, end && 'aeiou'.includes(end) ? end : '');
    }
    return moraVowels.get(char);
}

function extendsVowel(vowel, char) {
    const next = vowels[char];
    return (
        vowel &&
        (char === 'ー' ||
            next === vowel ||
            (vowel === 'o' && next === 'u') ||
            (vowel === 'e' && next === 'i'))
    );
}

// 词尾最多去掉一个延长音拍，词中假名保留用于精确比较。
function withoutFinalLongVowel(reading, toRomaji) {
    return reading.length >= 2 && extendsVowel(moraVowel(reading.at(-2), toRomaji), reading.at(-1))
        ? reading.slice(0, -1)
        : reading;
}

// 对齐时也容许词中长音的转写差异。
function foldedReading(value, toRomaji) {
    let key = '';
    let vowel = '';
    let offset = 0;
    const offsets = [0];
    for (const char of value) {
        offset += char.length;
        if (extendsVowel(vowel, char)) {
            offsets[key.length] = offset;
            vowel = '';
            continue;
        }
        key += char;
        while (offsets.length <= key.length) {
            offsets.push(offset);
        }
        vowel = moraVowel(char, toRomaji);
    }
    return { key, offsets };
}

function sourceReading(romaji, { toHiragana, toRomaji }) {
    const normalized = romaji.normalize('NFKC').toLowerCase().replaceAll('’', "'");
    let text = '';
    let key = '';
    const offsets = [0];
    const boundaries = new Set([0]);
    for (const [piece] of normalized.matchAll(romanizationPieces)) {
        // 也接收来源直接给出的假名、数字和外文。保留无法转写的外文作为定位依据。
        const spelling = piece
            .replace(/[āīūēōâîûêô]/g, (vowel) => longVowels[vowel])
            .replace(/m(?=[bp])/g, 'n');
        const converted = hiragana(spelling, toHiragana);
        const value = hiraganaReading.test(converted) ? converted : piece;
        const folded = foldedReading(value, toRomaji);
        for (let i = 1; i < folded.offsets.length; i++) {
            offsets.push(text.length + folded.offsets[i]);
        }
        text += value;
        key += folded.key;
        boundaries.add(key.length);
    }
    return { text, key, offsets, boundaries };
}

function lyricTokens(tokenizer, text, { toHiragana, toRomaji }) {
    const tokens = [];
    let offset = 0;
    for (const token of tokenizer.tokenize(text)) {
        const surface = token.surface_form;
        if (!text.startsWith(surface, offset)) {
            return [];
        }
        const start = offset;
        offset += surface.length;
        if (
            !han.test(surface) &&
            !kana.test(surface) &&
            !/[\p{Script=Latin}\p{Decimal_Number}]/u.test(surface)
        ) {
            continue;
        }

        const written = !han.test(surface);
        const candidates = [token.reading, token.pronunciation];
        if (written) {
            candidates.push(surface === 'を' ? 'お' : surface);
        }
        const forms = new Set();
        for (const candidate of candidates.filter(Boolean)) {
            const normalized = candidate.normalize('NFKC').toLowerCase();
            // LATIN spelled in the lyric is itself a boundary, even if it also looks like romaji.
            const value = kana.test(normalized) ? hiragana(normalized, toHiragana) : normalized;
            if (
                hiraganaReading.test(value) ||
                (written && /^[\p{Script=Latin}\p{Decimal_Number}]+$/u.test(value))
            ) {
                forms.add(foldedReading(value, toRomaji).key);
            }
        }
        tokens.push({ surface, start, end: offset, reading: token.reading, written, forms });
    }
    return offset === text.length ? tokens : [];
}

// 按原词和来源中的顺序寻找一致片段。重复读音有多种同样可信的位置时，不用它来切分汉字。
function stableAnchors(tokens, reference) {
    const width = reference.key.length + 1;
    if (tokens.length * width > MAX_ALIGNMENT_CELLS) {
        return { anchors: [], ambiguous: [] };
    }
    const matches = tokens.map((token) => {
        const starts = new Map();
        for (const key of token.forms) {
            for (
                let start = reference.key.indexOf(key);
                start >= 0;
                start = reference.key.indexOf(key, start + 1)
            ) {
                const end = start + key.length;
                const score =
                    key.length * 4 +
                    Number(reference.boundaries.has(start)) +
                    Number(reference.boundaries.has(end)) +
                    Number(token.written);
                const atStart = starts.get(start) ?? [];
                atStart.push({ start, end, score });
                starts.set(start, atStart);
            }
        }
        return starts;
    });
    const suffix = Array.from({ length: tokens.length + 1 }, () => new Uint32Array(width));
    for (let index = tokens.length - 1; index >= 0; index--) {
        for (let at = width - 1; at >= 0; at--) {
            let score = Math.max(suffix[index + 1][at], suffix[index][at + 1] ?? 0);
            for (const match of matches[index].get(at) ?? []) {
                score = Math.max(score, match.score + suffix[index + 1][match.end]);
            }
            suffix[index][at] = score;
        }
    }
    const best = suffix[0][0];
    let prefix = new Uint32Array(width);
    const anchors = [];
    const ambiguous = [];
    for (let index = 0; index < tokens.length; index++) {
        const next = prefix.slice();
        let bestWithoutToken = 0;
        const locations = [];
        for (let at = 0; at < width; at++) {
            bestWithoutToken = Math.max(bestWithoutToken, prefix[at] + suffix[index + 1][at]);
            next[at] = Math.max(next[at], next[at - 1] ?? 0);
            for (const match of matches[index].get(at) ?? []) {
                const score = match.score + prefix[at];
                next[match.end] = Math.max(next[match.end], score);
                if (score + suffix[index + 1][match.end] === best) {
                    locations.push(match);
                }
            }
        }
        if (bestWithoutToken < best && locations.length === 1) {
            anchors.push({ ...locations[0], index });
        } else if (locations.length) {
            ambiguous.push(index);
        }
        prefix = next;
    }
    return { anchors, ambiguous };
}

function splitRuby(parts, reading, offset, { key, offsets }, anchorKey) {
    let first = 0;
    let last = parts.length;
    let start = 0;
    let end = key.length;
    if (parts[first][2]) {
        const prefix = anchorKey(parts[first++][0]);
        if (!key.startsWith(prefix)) {
            return [];
        }
        start += prefix.length;
    }
    if (first < last && parts[last - 1][2]) {
        const suffix = anchorKey(parts[--last][0]);
        if (!key.endsWith(suffix)) {
            return [];
        }
        end -= suffix.length;
    }

    const spans = [];
    for (let index = first; index < last; index += 2) {
        const part = parts[index];
        let boundary = end;
        let anchorLength = 0;
        if (index + 1 < last) {
            const anchor = anchorKey(parts[index + 1][0]);
            anchorLength = anchor.length;
            boundary = key.indexOf(anchor, start + 1);
            if (boundary < 0 || boundary + anchorLength >= end) {
                return [];
            }
            const repeated = key.indexOf(anchor, boundary + 1);
            if (repeated >= 0 && repeated + anchorLength < end) {
                return [];
            }
        }
        if (boundary <= start) {
            return [];
        }
        if (han.test(part[0])) {
            spans.push({
                start: offset + part.index,
                length: part[0].length,
                reading: reading.slice(offsets?.[start] ?? start, offsets?.[boundary] ?? boundary),
            });
        }
        start = boundary + anchorLength;
    }
    return spans;
}

function rubySpans(surface, reading, offset, conversion) {
    const parts = [
        ...surface.matchAll(
            /([\p{Script=Han}々〆\p{Decimal_Number}]+)|([\p{Script=Hiragana}\p{Script=Katakana}ー]+)/gu,
        ),
    ];
    if (
        !hiraganaReading.test(reading) ||
        !parts.length ||
        parts.map((part) => part[0]).join('') !== surface
    ) {
        return [];
    }
    const writtenReading = (text) => hiragana(text, conversion.toHiragana);
    // 先按实际假名切分，避免把「思う」里的送假名「う」当成长音略过。
    const exact = splitRuby(parts, reading, offset, { key: reading }, writtenReading);
    if (exact.length) {
        return exact;
    }
    const fold = (text) => foldedReading(text, conversion.toRomaji);
    return splitRuby(parts, reading, offset, fold(reading), (text) => fold(writtenReading(text)).key);
}

function annotateLine(tokenizer, { text, romaji }, conversion) {
    if (!han.test(text)) {
        return [];
    }
    const tokens = lyricTokens(tokenizer, text, conversion);
    if (!romaji?.trim()) {
        return tokens.flatMap(({ surface, reading, start }) =>
            reading && han.test(surface)
                ? rubySpans(surface, hiragana(reading, conversion.toHiragana), start, conversion)
                : [],
        );
    }

    const reference = sourceReading(romaji, conversion);
    const read = (start, end) => reference.text.slice(reference.offsets[start], reference.offsets[end]);
    const { anchors, ambiguous } = stableAnchors(tokens, reference);
    const spans = [];
    let originalStart = 0;
    let referenceStart = 0;
    for (const anchor of [...anchors, { index: tokens.length, start: reference.key.length }]) {
        if (originalStart < anchor.index && referenceStart < anchor.start) {
            const from = tokens[originalStart].start;
            const to = tokens[anchor.index - 1].end;
            const surface = text.slice(from, to);
            // 没有写出的假名可进一步定位时，保持重复读音边界不明的汉字片段为空。
            if (
                kana.test(surface) ||
                !ambiguous.some((index) => index >= originalStart && index < anchor.index)
            ) {
                spans.push(...rubySpans(surface, read(referenceStart, anchor.start), from, conversion));
            }
        }
        const token = tokens[anchor.index];
        if (token && han.test(token.surface)) {
            let reading = read(anchor.start, anchor.end);
            if (token.reading) {
                const dictionary = hiragana(token.reading, conversion.toHiragana);
                if (
                    reading !== dictionary &&
                    withoutFinalLongVowel(reading, conversion.toRomaji) ===
                        withoutFinalLongVowel(dictionary, conversion.toRomaji)
                ) {
                    reading = dictionary;
                }
            }
            spans.push(...rubySpans(token.surface, reading, token.start, conversion));
        }
        originalStart = anchor.index + 1;
        referenceStart = anchor.end;
    }
    return spans;
}

async function lyricsFurigana(lines) {
    if (
        !Array.isArray(lines) ||
        lines.length > 5000 ||
        lines.some(
            (line) =>
                typeof line?.text !== 'string' ||
                line.text.length > 2000 ||
                (line.romaji !== undefined && (typeof line.romaji !== 'string' || line.romaji.length > 2000)),
        ) ||
        lines.reduce((length, line) => length + line.text.length + (line.romaji?.length || 0), 0) > 250000
    ) {
        return { code: 400, message: '歌词注音内容无效' };
    }
    // 纯汉字歌词不触发字典加载，避免为中文歌词猜测日语读音。
    if (!lines.some((line) => kana.test(line.text)) || !lines.some((line) => han.test(line.text))) {
        return { code: 200, value: [] };
    }

    try {
        const instance = await tokenizer();
        const conversion = require('wanakana');
        const value = [];
        for (const [index, line] of lines.entries()) {
            if (index && index % 32 === 0) {
                await new Promise(setImmediate);
            }
            value.push(annotateLine(instance, line, conversion));
        }
        return { code: 200, value };
    } catch {
        return { code: 503, message: '暂时无法生成假名注音' };
    }
}

module.exports = { lyricsFurigana };
