import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createHash } from 'node:crypto';
import { headerFromMeta, indexJsonl } from '../dist/loader.js';
import { Release, storedIndex, usableIndex } from '../dist/release.js';

const d = '20991231.2', stem = `OTC_${d}`;
const dir = new URL('../../tests/fixtures/knc/', import.meta.url);
const meta = fs.readFileSync(new URL(`${stem}.meta.json`, dir));
const jsonl = fs.readFileSync(new URL(`${stem}.jsonl`, dir));
const header = headerFromMeta(meta);
const sha = createHash('sha256').update(jsonl).digest('hex');

/** A station-record transport that counts each record it fetches, as a sparse BGZF release does per range request. */
function countingSource() {
    const reads = [];
    return {
        reads,
        doc(entry) {
            reads.push(entry.station_id);
            return JSON.parse(jsonl.subarray(entry.offset, entry.offset + entry.length).toString('utf8'));
        },
        close() {},
    };
}

/** The published discovery index omits per-set fallback policy, so every station's policy needs its record. */
function slimEntries() {
    const index = storedIndex(indexJsonl(header, jsonl, false).entries, d, sha, jsonl.length, 'test');
    for (const station of index.stations) for (const cs of station.sets) delete cs.fallback;
    const entries = usableIndex(JSON.parse(JSON.stringify(index)), d, sha, jsonl.length,
        new Set(header.conventions.map(c => String(c.convention_id))), new Set(header.licences.map(l => String(l.licence_id))));
    assert.ok(entries, 'the slim index is usable');
    assert.ok(entries.some(e => e.indexPresence.fallback.some(present => !present)), 'the index omits fallback policy');
    return entries;
}

const open = (source, entries, commercialOnly) => new Release(header, entries, source, [], false, null, () => undefined, commercialOnly, 'strict');

test('commercialOnly open fetches no station record; policy is resolved per station on use', () => {
    const entries = slimEntries();
    const active = entries.filter(e => e.status === 'active').length;
    assert.ok(active > 3, `the fixture has ${active} active stations`);
    const source = countingSource();
    const release = open(source, entries, true);
    assert.equal(source.reads.length, 0, `open fetched ${source.reads.length} of ${active} station records`);

    // The lazy policy gives the same answers as one resolved from complete station records.
    const full = open(countingSource(), indexJsonl(header, jsonl, false).entries, true);
    const ids = list => list.map(s => s.station_id);
    assert.deepEqual(ids(release.stations()), ids(full.stations()));
    assert.deepEqual(ids(release.stations({ includeFlagged: true, includeFallback: true })),
        ids(full.stations({ includeFlagged: true, includeFallback: true })));
    for (const s of full.stations({ includeFlagged: true, includeFallback: true })) {
        const lazy = release.requireStation(s.station_id);
        assert.equal(lazy.recommendedSet?.set_id ?? null, s.recommendedSet?.set_id ?? null, s.station_id);
        assert.equal(release.attribution([lazy]), full.attribution([s]), s.station_id);
    }

    // One lookup reads only the stations its answer needs.
    const one = countingSource();
    const lookup = open(one, entries, true);
    const first = full.stations()[0];
    lookup.requireStation(first.station_id).recommendedSet;
    assert.ok(one.reads.length > 0 && one.reads.length < active, `a lookup read ${one.reads.length} of ${active} records`);
});
