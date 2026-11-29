import {test} from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {OpenTideConstants} from '../dist/index.js';

test('strict attribution follows the admitted reference prediction', async () => {
    const fixture = JSON.parse(fs.readFileSync(new URL('../../conformance/fixtures/predict/OTC_20991231.7.json', import.meta.url), 'utf8'));
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'otc-strict-attribution-'));
    try {
        for (const alternate of [false, true]) {
            const doc = structuredClone(fixture);
            doc.stations = doc.stations.filter(s => ['OTC-P-0001', 'OTC-P-0035'].includes(s.station_id));
            const reference = doc.stations.find(s => s.station_id === 'OTC-P-0001');
            const source = reference.constant_sets.find(s => s.set_id === 'OTC-P-0001/noaa');
            source.fallback = {reason: 'licence_reading', basis: 'Synthetic policy control'};
            reference.constant_sets = [source];
            const subordinate = doc.stations.find(s => s.station_id === 'OTC-P-0035');
            subordinate.subordinate_offsets.licence_id = 'kartverket';
            if (alternate) {
                const later = structuredClone(source);
                later.set_id = 'OTC-P-0001/noaa-z'; later.licence_id = 'gesla-derived'; delete later.fallback;
                reference.constant_sets.push(later);
            }
            const file = path.join(dir, 'OTC_20991231.7.jsonl');
            const {stations, ...meta} = doc;
            fs.writeFileSync(file, stations.map(s => JSON.stringify(s)).join('\n') + '\n');
            fs.writeFileSync(file.replace(/jsonl$/, 'meta.json'), JSON.stringify(meta));
            for (const basis of ['strict', 'as_published_upstream']) {
                const client = await OpenTideConstants.open({file, mode: 'stream', commercialOnly: true, commercialBasis: basis});
                try {
                    const options = {start: new Date('2027-01-01T08:00:00Z'), stop: new Date('2027-01-02T08:00:00Z')};
                    const station = client.release.requireStation('OTC-P-0035');
                    const attribution = client.release.attribution([station]);
                    if (basis === 'strict' && !alternate) {
                        await assert.rejects(client.release.extremes(station, options), e => e.code === 'reference_unavailable');
                        assert.doesNotMatch(attribution, /Example Ocean Service|Example Mapping Authority/);
                    } else {
                        const result = await client.release.extremes(station, options);
                        assert.equal(result.set_id, basis === 'strict' ? 'OTC-P-0001/noaa-z' : 'OTC-P-0001/noaa');
                        assert.match(attribution, /Example Mapping Authority/);
                        assert.match(attribution, basis === 'strict' ? /Example Gauge Agency/ : /Example Ocean Service/);
                        if (basis === 'strict') assert.doesNotMatch(attribution, /Example Ocean Service/);
                    }
                } finally { client.close(); }
            }
        }
    } finally { fs.rmSync(dir, {recursive: true, force: true}); }
});
