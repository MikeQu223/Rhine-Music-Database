'use strict';

const { lookup, maxWordLength } = require('./cantonese-dictionary.cjs');

const han = /\p{Script=Han}/u;
const finals = new Set(
    (
        'aa aai aau aam aan aang aap aat aak a ai au am an ang ap at ak ' +
        'e ei eu em en eng ep et ek i iu im in ing ip it ik o oi ou on ong ot ok ' +
        'oe oeng oet oek eoi eon eot u ui um un ung up ut uk yu yun yut m ng'
    ).split(' '),
);
const onsets = /^(gw|kw|ng|[bpmfdtnlgkhwzcsj])?/;
const toneMarks = ['', '\u0304', '\u0301', '', '\u0300', '\u0301', ''];

function parseSyllable(spelling) {
    const match = /^([a-z]+)([1-6]?)$/.exec(spelling);
    if (!match) {
        return null;
    }
    const [, base, tone] = match;
    const onset = base === 'm' || base === 'ng' ? '' : base.match(onsets)[0];
    const final = base.slice(onset.length);
    return finals.has(final) ? { base, onset, final, tone } : null;
}

// CUHK Cantonese romanization comparison tables. Use high level for Jyutping tone 1.
function displayReading(spelling, scheme) {
    const syllable = parseSyllable(spelling);
    if (!syllable) {
        return '';
    }
    const { onset, final, tone } = syllable;
    if (scheme === 'jyutping') {
        return syllable.base + (tone ? '¹²³⁴⁵⁶'[Number(tone) - 1] : '');
    }
    if (!tone) {
        return '';
    } // Unmarked Yale vowels already mean tone 3.
    let initial = { z: 'j', c: 'ch', j: 'y' }[onset] ?? onset;
    const rime = final === 'aa' ? 'a' : final.replace(/^(oe|eo)/, 'eu');
    if (initial === 'y' && rime.startsWith('yu')) {
        initial = '';
    }
    const low = Number(tone) >= 4 ? 'h' : '';
    const mark = toneMarks[Number(tone)];
    if (rime === 'm' || rime === 'ng') {
        return (initial + rime[0] + mark + rime.slice(1) + low).normalize('NFC');
    }
    const [, glide, vowel, remainingVowels, coda] = /^(y?)([aeiou])([aeiou]*)(.*)$/.exec(rime);
    return (initial + glide + vowel + mark + remainingVowels + low + coda).normalize('NFC');
}

// Keep UTF-16 offsets for Qt, including when an emoji or a supplementary Han character precedes a span.
function lyricWords(text) {
    const tokens = Array.from(
        text.matchAll(/\p{Script=Han}|[\p{Script=Latin}\p{M}]+|\p{Number}+|\p{Letter}/gu),
        (match) => ({
            text: match[0],
            start: match.index,
            han: han.test(match[0]),
            key: match[0].normalize('NFKC').toLowerCase(),
        }),
    );
    const groups = [];
    for (let i = 0; i < tokens.length;) {
        if (!tokens[i].han) {
            i++;
            continue;
        }
        let word = '';
        let length = 1;
        let options = [];
        for (let j = i; j < tokens.length && j - i < maxWordLength && tokens[j].han; j++) {
            if (j > i && tokens[j].start !== tokens[j - 1].start + tokens[j - 1].text.length) {
                break;
            }
            word += tokens[j].text;
            const found = lookup(word);
            if (found.length) {
                length = j - i + 1;
                options = found;
            }
        }
        const readings = options.map((value) => value.split(' ')).filter((value) => value.length === length);
        for (let j = 0; j < length; j++) {
            const token = tokens[i + j];
            token.stems = new Set([...lookup(token.text), ...readings.map((entry) => entry[j])].map(stem));
        }
        groups.push({ start: i, length, readings });
        i += length;
    }
    return { tokens, groups };
}

function stem(value) {
    return value.replace(/[1-6]$/, '');
}

function matches(token, source, base = stem(source)) {
    return token.han ? token.stems.has(base) : token.key === source;
}

// Only anchors shared by every best subsequence may locate a reading. For an equal-length gap
// bounded by anchors, one syllable per Han character (and an exact match for foreign words) suffices.
function align(tokens, source) {
    const positions = new Array(tokens.length).fill(-1);
    if (tokens.length === source.length && tokens.every((token, i) => matches(token, source[i]))) {
        return tokens.map((_, i) => i);
    }
    const width = source.length + 1;
    if (tokens.length * width > 250000) {
        return positions;
    }
    const stems = source.map(stem);
    const suffix = Array.from({ length: tokens.length + 1 }, () => new Uint16Array(width));
    for (let i = tokens.length - 1; i >= 0; i--) {
        for (let j = source.length - 1; j >= 0; j--) {
            suffix[i][j] = matches(tokens[i], source[j], stems[j])
                ? 1 + suffix[i + 1][j + 1]
                : Math.max(suffix[i + 1][j], suffix[i][j + 1]);
        }
    }
    const best = suffix[0][0];
    let prefix = new Uint16Array(width);
    const anchors = [];
    for (let i = 0; i < tokens.length; i++) {
        let canSkip = false;
        const candidates = [];
        const next = new Uint16Array(width);
        for (let j = 0; j < width; j++) {
            if (prefix[j] + suffix[i + 1][j] === best) {
                canSkip = true;
            }
            if (j === source.length) {
                break;
            }
            if (matches(tokens[i], source[j], stems[j])) {
                next[j + 1] = prefix[j] + 1;
                if (next[j + 1] + suffix[i + 1][j + 1] === best) {
                    candidates.push(j);
                }
            } else {
                next[j + 1] = Math.max(prefix[j + 1], next[j]);
            }
        }
        if (!canSkip && candidates.length === 1) {
            anchors.push([i, candidates[0]]);
        }
        prefix = next;
    }
    let from = 0;
    let at = 0;
    for (const [i, j] of [...anchors, [tokens.length, source.length]]) {
        const gap = tokens.slice(from, i);
        if (
            i - from === j - at &&
            gap.every((t, k) => (t.han ? parseSyllable(source[at + k]) : matches(t, source[at + k])))
        ) {
            for (let k = 0; k < gap.length; k++) {
                positions[from + k] = at + k;
            }
        }
        if (i < tokens.length) {
            positions[i] = j;
        }
        from = i + 1;
        at = j + 1;
    }
    return positions;
}

function unique(values) {
    return values.length && values.every((value) => value === values[0]) ? values[0] : '';
}

function annotateLine({ text, romaji = '' }, scheme, sourceScheme) {
    if (!han.test(text) || (romaji && sourceScheme && sourceScheme !== 'jyutping')) {
        return { spans: [], line: romaji };
    }
    const { tokens, groups } = lyricWords(text);
    const sourceText = romaji.trim().normalize('NFKC');
    const pieces = [...sourceText.matchAll(/[\p{L}\p{M}]+[1-6]?|\p{N}+/gu)];
    const source = pieces.map(([word]) => word.toLowerCase());
    const positions = source.length ? align(tokens, source) : [];
    if (
        sourceText &&
        (source.length === 0 ||
            (!sourceScheme &&
                !tokens.some(
                    (token, i) => token.han && positions[i] >= 0 && matches(token, source[positions[i]]),
                )))
    ) {
        return { spans: [], line: romaji };
    }
    const spans = [];
    const replacements = new Map();
    for (const { start, length, readings } of groups) {
        const given = Array.from({ length }, (_, j) => source[positions[start + j]]);
        // Context can disambiguate a toneless syllable. An explicit provider tone always wins.
        const compatible = readings.filter((entry) =>
            entry.every(
                (syllable, j) =>
                    !given[j] ||
                    (/[1-6]$/.test(given[j]) ? syllable === given[j] : stem(syllable) === given[j]),
            ),
        );
        for (let j = 0; j < length; j++) {
            const token = tokens[start + j];
            const supplied = given[j];
            if (sourceText && !supplied) {
                continue;
            }
            let spelling = supplied;
            if (!spelling || !/[1-6]$/.test(spelling)) {
                let candidates = (compatible.length ? compatible : readings).map((entry) => entry[j]);
                if (supplied) {
                    candidates = candidates.filter((item) => stem(item) === supplied);
                    if (!candidates.length) {
                        candidates = lookup(token.text).filter((item) => stem(item) === supplied);
                    }
                }
                spelling = unique(candidates) || supplied || '';
            }
            const reading = displayReading(spelling, scheme);
            token.display = reading;
            if (supplied) {
                replacements.set(positions[start + j], reading);
            }
            if (reading) {
                spans.push({ start: token.start, length: token.text.length, reading });
            }
        }
    }
    if (!sourceText) {
        let line = '';
        let end = 0;
        for (const token of tokens) {
            line += text.slice(end, token.start);
            if (end && end === token.start) {
                line += ' ';
            }
            line += token.han ? token.display : token.text;
            end = token.start + token.text.length;
        }
        return { spans, line: spans.length ? (line + text.slice(end)).trim() : '' };
    }
    let line = '';
    let end = 0;
    for (const [j, piece] of pieces.entries()) {
        line += sourceText.slice(end, piece.index);
        if (j && piece.index === end) {
            line += ' ';
        }
        line += replacements.get(j) ?? piece[0];
        end = piece.index + piece[0].length;
    }
    return { spans, line: (line + sourceText.slice(end)).trim() };
}

async function lyricsCantonese(lines, spelling = 'yale', sourceScheme = '') {
    if (
        !['yale', 'jyutping'].includes(spelling) ||
        typeof sourceScheme !== 'string' ||
        !Array.isArray(lines) ||
        lines.length > 5000 ||
        lines.some(
            (line) =>
                typeof line?.text !== 'string' ||
                line.text.length > 2000 ||
                (line.romaji !== undefined && (typeof line.romaji !== 'string' || line.romaji.length > 2000)),
        ) ||
        lines.reduce((n, line) => n + line.text.length + (line.romaji?.length ?? 0), 0) > 250000
    ) {
        return { code: 400, message: '粤语注音内容无效' };
    }
    const value = [];
    const lineReadings = [];
    const scheme = sourceScheme.trim().toLowerCase();
    for (const [i, lyric] of lines.entries()) {
        if (i && i % 32 === 0) {
            await new Promise(setImmediate);
        }
        const { spans, line } = annotateLine(lyric, spelling, scheme === 'unknown' ? '' : scheme);
        value.push(spans);
        lineReadings.push(line);
    }
    return { code: 200, value, lineReadings };
}

module.exports = { lyricsCantonese };
