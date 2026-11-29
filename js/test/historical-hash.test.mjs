import { strict as assert } from 'node:assert';
import { createHash } from 'node:crypto';
import { test } from 'node:test';
import { historicalBytes, historicalProjection, historicalSha256 } from '../dist/historical-hash.js';
import { readFileSync } from 'node:fs';

test('synchronous SHA-256 agrees with Node at padding boundaries and on multiblock inputs', () => {
    for (const length of [0, 3, 55, 56, 63, 64, 65, 1000]) {
        const data = length === 3 ? Buffer.from('abc') : Buffer.alloc(length, 0x61);
        assert.equal(historicalSha256(data), createHash('sha256').update(data).digest('hex'));
    }
});

test('held release profile bytes match the independent V1 vectors', { skip: !process.env.OTC_HISTORICAL_FIXTURE || !process.env.OTC_HISTORICAL_VECTORS }, () => {
    const vectors = JSON.parse(readFileSync(process.env.OTC_HISTORICAL_VECTORS, 'utf8')).profile_sha256;
    const rows = readFileSync(process.env.OTC_HISTORICAL_FIXTURE, 'utf8').trim().split('\n').map(JSON.parse);
    const profiles = rows.map(row => row.subordinate_offsets).filter(row => row && vectors[row.offset_id]);
    assert.equal(profiles.length, 2);
    for (const profile of profiles) {
        const bytes = historicalProjection(profile), expected = vectors[profile.offset_id];
        assert.equal(bytes.length, expected.bytes);
        assert.equal(historicalSha256(bytes), expected.sha256);
        assert.equal(createHash('sha256').update(bytes).digest('hex'), expected.sha256);
    }
});

test('historical value encoding follows the typed V1 vectors', () => {
    const values = [
        [null, '5a'], [true, '54'], [false, '46'], [1, '4e3ff0000000000000'],
        [-0, '4e0000000000000000'], ['é', '5300000002c3a9'],
        ['e\u0301', '530000000365cc81'],
        [{y: [null, false], x: 1}, '4f000000025300000001784e3ff000000000000053000000017941000000025a46'],
    ];
    for (const [value, expected] of values) assert.equal(Buffer.from(historicalBytes(value)).toString('hex'), expected);
    assert.throws(() => historicalBytes(Number.NaN));
    assert.throws(() => historicalBytes('\ud800'));
    assert.equal(Buffer.from(historicalBytes('😀')).toString('hex'), '5300000004f09f9880');
});
