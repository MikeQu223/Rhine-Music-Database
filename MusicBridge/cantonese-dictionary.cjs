'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { brotliDecompressSync } = require('node:zlib');

const maxWordLength = 20;
let rows;

/** Return all attested tone-numbered Jyutping readings of the original lyric word. */
function lookup(word) {
    if (!rows) {
        const packed = fs.readFileSync(path.join(__dirname, 'cantonese-data', 'readings.tsv.br'));
        rows = brotliDecompressSync(packed).toString('utf8').split('\n');
    }
    const prefix = word + '\t';
    let lo = 0;
    let hi = rows.length;
    while (lo < hi) {
        const mid = Math.floor((lo + hi) / 2);
        const row = rows[mid];
        if (row.startsWith(prefix)) {
            return row.slice(prefix.length).split(',');
        }
        if (row < prefix) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return [];
}

module.exports = { lookup, maxWordLength };
