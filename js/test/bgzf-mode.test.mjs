import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { deflateRawSync, gzipSync, crc32 } from 'node:zlib';
import { OpenTideConstants } from '../dist/index.js';
import { usable } from '../dist/core.js';
import { headerFromMeta, indexJsonl } from '../dist/loader.js';
import { storedIndex } from '../dist/release.js';

const d = '20991231.2', stem = `OTC_${d}`;
const sha = bytes => createHash('sha256').update(bytes).digest('hex');

function block(bytes) {
    const compressed = deflateRawSync(bytes);
    const header = Buffer.from([31, 139, 8, 4, 0, 0, 0, 0, 0, 255, 6, 0, 66, 67, 2, 0, 0, 0]);
    header.writeUInt16LE(header.length + compressed.length + 8 - 1, 16);
    const footer = Buffer.alloc(8);
    footer.writeUInt32LE(crc32(bytes), 0);
    footer.writeUInt32LE(bytes.length, 4);
    return Buffer.concat([header, compressed, footer]);
}

function fixture(dir, sparse = false) {
    fs.mkdirSync(dir, { recursive: true });
    const source = new URL('../../tests/fixtures/good/', import.meta.url);
    const original = JSON.parse(fs.readFileSync(new URL(`${stem}.json`, source)));
    const station = original.stations.find(row => row.station_id === 'OTC-T-0001');
    const record = Buffer.from(JSON.stringify(station));
    const logical = Buffer.concat([record, Buffer.from('\n')]);
    const meta = fs.readFileSync(new URL(`${stem}.meta.json`, source));
    const discovery = Buffer.from(JSON.stringify(storedIndex(indexJsonl(headerFromMeta(meta), logical, false).entries,
        d, sha(logical), logical.length, 'test')));
    const archive = Buffer.concat([block(logical), block(Buffer.alloc(0))]);
    const directory = { index_version: 1, datestamp: d, jsonl: `${stem}.jsonl`, jsonl_sha256: sha(logical), jsonl_size: logical.length,
        bgzf: { filename: `${stem}.jsonl.gz`, sha256: sha(archive), bytes: archive.length,
            gzi_filename: `${stem}.jsonl.gz.gzi`, gzi_sha256: sha(Buffer.alloc(8)) },
        provenance: { existing_index_sha256: sha(discovery), metadata_sha256: sha(meta), sealed_final_sha256: '0'.repeat(64) },
        stations: [{ station_id: station.station_id, offset: 0, length: record.length, sha256: sha(record),
            bgzf_virtual_offset: '0', compressed_offset: 0, compressed_length: archive.length - 28, block_count: 1 }] };
    const assets = { [`${stem}.jsonl.gz`]: archive, [`${stem}.jsonl.gz.gzi`]: Buffer.alloc(8),
        [`${stem}.index-v1.json.gz`]: gzipSync(discovery), [`${stem}.station-index.json.gz`]: gzipSync(JSON.stringify(directory)),
        [`${stem}.meta.json`]: meta };
    fs.writeFileSync(path.join(dir, `${stem}.sha256`), Object.entries(assets).map(([name, bytes]) => `${sha(bytes)}  ${name}\n`).join(''));
    const files = {};
    for (const [name, bytes] of Object.entries(assets)) {
        if (sparse && name === `${stem}.jsonl.gz`) continue;
        fs.writeFileSync(path.join(dir, name), bytes);
        files[name] = { sha256: sha(bytes), size: bytes.length, url: null };
    }
    if (sparse) fs.writeFileSync(path.join(dir, '.verified'), JSON.stringify({ files, datestamp: d, format_version: '1.0', min_reader_version: '1.0', by: 'test' }));
    return path.join(dir, `${stem}.jsonl.gz`);
}

test('explicit eager rejects BGZF FILE while omitted mode streams authentic station data', async () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'bgzf-file-mode-'));
    let client;
    try {
        const file = fixture(root);
        await assert.rejects(async () => {
            client = await OpenTideConstants.open({ file, mode: 'eager' });
        }, error => error.code === 'unsupported');
        client = await OpenTideConstants.open({ file });
        assert.equal(client.requireStation('OTC-T-0001').station_id, 'OTC-T-0001');
    } finally { client?.close(); fs.rmSync(root, { recursive: true, force: true }); }
});

test('sparse BGZF eager admission preserves the verified STREAM receipt', async () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'bgzf-cache-mode-'));
    const dir = path.join(root, `v1/releases/${d}`);
    let client;
    try {
        fixture(dir, true);
        const receipt = fs.readFileSync(path.join(dir, '.verified'));
        client = await OpenTideConstants.open({ release: d, cacheDir: root, offline: true });
        client.close(); client = null;
        await assert.rejects(OpenTideConstants.open({ release: d, cacheDir: root, offline: true, mode: 'eager' }),
            error => error.code === 'offline_unavailable');
        assert.deepEqual(fs.readFileSync(path.join(dir, '.verified')), receipt);
        client = await OpenTideConstants.open({ release: d, cacheDir: root, offline: true });
        assert.equal(client.loadedFrom, 'cache');
    } finally { client?.close(); fs.rmSync(root, { recursive: true, force: true }); }
});

test('raw JSONL remains eager-usable and opens through the public FILE path', async () => {
    assert.equal(usable('eager', d, new Set([`${stem}.jsonl`, `${stem}.meta.json`])), true);
    assert.equal(usable('eager', d, new Set([`${stem}.json`])), true);
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'raw-eager-control-'));
    let client;
    try {
        for (const suffix of ['jsonl', 'meta.json', 'sha256']) {
            const name = `${stem}.${suffix}`;
            fs.copyFileSync(new URL(`../../tests/fixtures/good/${name}`, import.meta.url), path.join(root, name));
        }
        client = await OpenTideConstants.open({ file: path.join(root, `${stem}.jsonl`), mode: 'eager' });
        assert.equal(client.requireStation('OTC-T-0001').station_id, 'OTC-T-0001');
    } finally { client?.close(); fs.rmSync(root, { recursive: true, force: true }); }
});
