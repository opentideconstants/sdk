import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { gzipSync } from 'node:zlib';
import { OpenTideConstants } from '../dist/index.js';
import { headerFromMeta, indexJsonl } from '../dist/loader.js';
import { storedIndex } from '../dist/release.js';

const hash = bytes => createHash('sha256').update(bytes).digest('hex');

test('authenticated BGZF FILE reads without writing an adjacent discovery index', async () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'otc-bgzf-file-'));
    const fixture = new URL('../../tests/fixtures/good/', import.meta.url);
    const stem = 'OTC_20991231.2';
    const meta = fs.readFileSync(new URL(`${stem}.meta.json`, fixture));
    const raw = fs.readFileSync(new URL(`${stem}.jsonl`, fixture));
    const header = headerFromMeta(meta);
    const index = storedIndex(indexJsonl(header, raw, false).entries, '20991231.2', hash(raw), raw.length, 'test');
    const indexBytes = Buffer.from(JSON.stringify(index));
    const gzip = gzipSync(raw);
    const archive = Buffer.concat([Buffer.from([31,139,8,4,0,0,0,0,0,255,6,0,66,67,2,0,0,0]), gzip.subarray(10)]);
    archive.writeUInt16LE(archive.length - 1, 16);
    const gzi = Buffer.alloc(8);
    const directory = {
        index_version: 1, datestamp: '20991231.2', jsonl: `${stem}.jsonl`, jsonl_sha256: hash(raw), jsonl_size: raw.length,
        bgzf: { filename: `${stem}.jsonl.gz`, sha256: hash(archive), bytes: archive.length,
            gzi_filename: `${stem}.jsonl.gz.gzi`, gzi_sha256: hash(gzi) },
        record_checksum_scope: 'exact native record excluding LF',
        provenance: { existing_index_sha256: hash(indexBytes), metadata_sha256: hash(meta), sealed_final_sha256: '0'.repeat(64) },
        stations: index.stations.map(entry => ({ station_id: entry.station_id, offset: entry.offset, length: entry.length,
            sha256: hash(raw.subarray(entry.offset, entry.offset + entry.length)), bgzf_virtual_offset: String(entry.offset),
            compressed_offset: 0, compressed_length: archive.length, block_count: 1 })),
    };
    const assets = {
        [`${stem}.jsonl.gz`]: archive, [`${stem}.jsonl.gz.gzi`]: gzi, [`${stem}.meta.json`]: meta,
        [`${stem}.station-index.json.gz`]: gzipSync(JSON.stringify(directory)), [`${stem}.index-v1.json.gz`]: gzipSync(indexBytes),
    };
    assets[`${stem}.sha256`] = Buffer.from(Object.entries(assets).sort().map(([name, bytes]) => `${hash(bytes)}  ${name}\n`).join(''));
    for (const [name, bytes] of Object.entries(assets)) fs.writeFileSync(path.join(root, name), bytes);
    fs.chmodSync(root, 0o555);
    try {
        const client = await OpenTideConstants.open({ file: path.join(root, `${stem}.jsonl.gz`) });
        try {
            const expected = JSON.parse(raw.toString().split('\n')[0]);
            const station = client.requireStation(expected.station_id);
            assert.equal(station.station_id, expected.station_id);
            assert.equal(station.name, expected.name);
            assert.equal(await client.verify(), true);
            for (const name of [`${stem}.station-index.json.gz`, `${stem}.index-v1.json.gz`]) {
                fs.chmodSync(root, 0o755);
                fs.writeFileSync(path.join(root, name), 'corrupt companion');
                fs.chmodSync(root, 0o555);
                await assert.rejects(client.verify(), error => error.code === 'checksum_mismatch' && error.file === path.join(root, name));
                fs.chmodSync(root, 0o755);
                fs.writeFileSync(path.join(root, name), assets[name]);
                fs.chmodSync(root, 0o555);
            }
        } finally { client.close(); }
        assert.equal(fs.existsSync(path.join(root, 'index-v1.json')), false);
        for (const [name, bytes] of Object.entries(assets)) assert.deepEqual(fs.readFileSync(path.join(root, name)), bytes);
        fs.chmodSync(root, 0o755);
        fs.writeFileSync(path.join(root, `${stem}.index-v1.json.gz`), 'corrupt discovery');
        fs.chmodSync(root, 0o555);
        await assert.rejects(OpenTideConstants.open({ file: path.join(root, `${stem}.jsonl.gz`) }), error => error.code === 'checksum_mismatch');
    } finally {
        fs.chmodSync(root, 0o755);
        fs.rmSync(root, { recursive: true, force: true });
    }
});

test('legacy gzip FILE verify checks the decompressed release JSON manifest row', async () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'otc-legacy-file-'));
    const stem = 'OTC_20991231.2';
    const raw = fs.readFileSync(new URL(`../../tests/fixtures/good/${stem}.json`, import.meta.url));
    const compressed = gzipSync(raw);
    const manifest = rawHash => `${hash(compressed)}  ${stem}.json.gz\n${rawHash}  ${stem}.json\n`;
    fs.writeFileSync(path.join(root, `${stem}.json.gz`), compressed);
    fs.writeFileSync(path.join(root, `${stem}.sha256`), manifest(hash(raw)));
    try {
        const client = await OpenTideConstants.open({ file: path.join(root, `${stem}.json.gz`), mode: 'eager' });
        try {
            assert.equal(await client.verify(), true);
            fs.writeFileSync(path.join(root, `${stem}.sha256`), manifest('0'.repeat(64)));
            await assert.rejects(client.verify(), error => error.code === 'checksum_mismatch'
                && error.file === path.join(root, `${stem}.json`) && error.actual === hash(raw));
        } finally { client.close(); }
    } finally {
        fs.rmSync(root, { recursive: true, force: true });
    }
});
