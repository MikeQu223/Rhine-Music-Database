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

function comparableRomaji(value) {
    return value
        .toLowerCase()
        .normalize('NFKD')
        .replace(/[^a-z]/g, '')
        .replace(/ou|oo/g, 'o')
        .replace(/uu/g, 'u')
        .replace(/aa/g, 'a')
        .replace(/ee|ei/g, 'e')
        .replace(/ii/g, 'i');
}

// 两端逐词校验，遇到实际唱法与词典分歧时，保留仍能明确对齐的读音。
function verifiedTokens(tokens, romaji, toRomaji) {
    const reference = comparableRomaji(romaji);
    if (!reference) {
        return null;
    }

    const candidates = tokens.map((token) => {
        if (!token.reading && han.test(token.surface_form)) {
            return [];
        }
        const forms = [token.pronunciation, token.reading, token.surface_form === 'を' ? 'o' : undefined];
        const values = forms.filter(Boolean).map((value) => comparableRomaji(toRomaji(value)));
        return [...new Set(values.length ? values : [comparableRomaji(token.surface_form)])];
    });
    const result = new Set();
    let left = 0;
    let right = reference.length;
    let first = 0;
    while (first < tokens.length) {
        const remaining = reference.slice(left, right);
        const matches = candidates[first].filter((value) => remaining.startsWith(value));
        if (matches.length !== 1) {
            break;
        }
        left += matches[0].length;
        result.add(first++);
    }

    for (let index = tokens.length - 1; index >= first; index--) {
        const remaining = reference.slice(left, right);
        const matches = candidates[index].filter((value) => remaining.endsWith(value));
        if (matches.length !== 1) {
            break;
        }
        right -= matches[0].length;
        result.add(index);
    }
    return first === tokens.length && left !== right ? new Set() : result;
}

function rubySpans(surface, kanaReading, offset, toHiragana) {
    const parts = [
        ...surface.matchAll(/([\p{Script=Han}々〆]+)|([\p{Script=Hiragana}\p{Script=Katakana}ー]+)/gu),
    ];
    if (!parts.length || parts.map((part) => part[0]).join('') !== surface) {
        return [];
    }

    const reading = toHiragana(kanaReading.normalize('NFKC'), { convertLongVowelMark: false });
    if (!/^[\p{Script=Hiragana}ー]+$/u.test(reading)) {
        return [];
    }
    const hiragana = (value) => toHiragana(value.normalize('NFKC'), { convertLongVowelMark: false });
    let start = 0;
    let end = reading.length;
    if (parts[0][2]) {
        const prefix = hiragana(parts.shift()[0]);
        if (!reading.startsWith(prefix)) {
            return [];
        }
        start += prefix.length;
    }
    if (parts.at(-1)?.[2]) {
        const suffix = hiragana(parts.pop()[0]);
        if (!reading.endsWith(suffix)) {
            return [];
        }
        end -= suffix.length;
    }

    const spans = [];
    for (let index = 0; index < parts.length; index += 2) {
        const part = parts[index];
        let boundary = end;
        const next = parts[index + 1];
        let anchorLength = 0;
        if (next) {
            const anchor = hiragana(next[0]);
            anchorLength = anchor.length;
            boundary = reading.indexOf(anchor, start + 1);
            if (boundary < 0 || boundary + anchorLength >= end) {
                return [];
            }
            const repeated = reading.indexOf(anchor, boundary + 1);
            if (repeated >= 0 && repeated + anchorLength < end) {
                return [];
            }
        }
        if (boundary <= start) {
            return [];
        }
        spans.push({
            start: offset + part.index,
            length: part[0].length,
            reading: reading.slice(start, boundary),
        });
        start = boundary + anchorLength;
    }
    return spans;
}

function annotateLine(tokenizer, { text, romaji }, { toRomaji, toHiragana }) {
    if (!han.test(text)) {
        return [];
    }
    const tokens = tokenizer.tokenize(text);
    const verified = romaji ? verifiedTokens(tokens, romaji, toRomaji) : null;
    const spans = [];
    let offset = 0;
    for (const [index, token] of tokens.entries()) {
        const surface = token.surface_form;
        if (!text.startsWith(surface, offset)) {
            return [];
        }
        if (
            token.word_type === 'KNOWN' &&
            token.reading &&
            han.test(surface) &&
            (!verified || verified.has(index))
        ) {
            spans.push(...rubySpans(surface, token.reading, offset, toHiragana));
        }
        offset += surface.length;
    }
    return offset === text.length ? spans : [];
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
