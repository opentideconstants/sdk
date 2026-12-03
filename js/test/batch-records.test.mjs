// Station records read over the network come in batches. A discovery query tells the BGZF source the records it
// reads, and a network read brings the uncached ones in multi-range requests. Each record is still checked and cached
// alone, and a server that does not send multipart/byteranges gets one Range request per span, a few at once.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { deflateRawSync, gzipSync, crc32 } from 'node:zlib';
import { Worker } from 'node:worker_threads';
import { once } from 'node:events';
import { fileURLToPath } from 'node:url';
import { OpenTideConstants } from '../dist/index.js';
import * as bgzf from '../dist/bgzf.js';
import { headerFromMeta, indexJsonl } from '../dist/loader.js';
import { storedIndex } from '../dist/release.js';

const d = '20991231.2', stem = `OTC_${d}`, archiveName = `${stem}.jsonl.gz`;
const good = new URL('../../tests/fixtures/good/', import.meta.url);
const sha = bytes => createHash('sha256').update(bytes).digest('hex');
const world = { south: -90, west: -180, north: 90, east: 180 };

function member(bytes) {
    const compressed = deflateRawSync(bytes);
    const header = Buffer.from([31, 139, 8, 4, 0, 0, 0, 0, 0, 255, 6, 0, 66, 67, 2, 0, 0, 0]);
    header.writeUInt16LE(header.length + compressed.length + 8 - 1, 16);
    const footer = Buffer.alloc(8);
    footer.writeUInt32LE(crc32(bytes), 0);
    footer.writeUInt32LE(bytes.length, 4);
    return Buffer.concat([header, compressed, footer]);
}

let fixtureRows = [];

/** The good fixture as a BGZF release with one member per JSONL line, and a pointer to it: {name: bytes}. With extra,
 * that many more active stations, copies of OTC-T-0007 named OTC-X-0001 and on. */
function assets(extra = 0) {
    let logical = fs.readFileSync(new URL(`${stem}.jsonl`, good));
    const meta = fs.readFileSync(new URL(`${stem}.meta.json`, good));
    if (extra) {
        const line = logical.toString('utf8').split('\n').find(l => l.includes('"station_id":"OTC-T-0007"'));
        const copies = Array.from({ length: extra }, (_, i) => { const id = `OTC-X-${String(i + 1).padStart(4, '0')}`; return line.replaceAll('OTC-T-0007', id).replace(/"name":"[^"]*"/, `"name":"Copy ${id}"`); });
        logical = Buffer.from(logical.toString('utf8') + copies.join('\n') + '\n');
    }
    const entries = indexJsonl(headerFromMeta(meta), logical, false).entries;
    const discovery = Buffer.from(JSON.stringify(storedIndex(entries, d, sha(logical), logical.length, 'test')));
    const members = [], rows = [], pairs = [];
    let physical = 0;
    for (const [i, e] of [...entries].sort((a, b) => a.offset - b.offset).entries()) {
        const m = member(logical.subarray(e.offset, e.offset + e.length + 1));
        if (i) pairs.push([physical, e.offset]);
        rows.push({ station_id: e.station_id, offset: e.offset, length: e.length, sha256: sha(logical.subarray(e.offset, e.offset + e.length)),
            bgzf_virtual_offset: String(physical * 65536), compressed_offset: physical, compressed_length: m.length, block_count: 1 });
        members.push(m); physical += m.length;
    }
    fixtureRows = rows;
    const archive = Buffer.concat(members), gzi = Buffer.alloc(8 + 16 * pairs.length);
    gzi.writeBigUInt64LE(BigInt(pairs.length), 0);
    pairs.forEach(([c, u], i) => { gzi.writeBigUInt64LE(BigInt(c), 8 + 16 * i); gzi.writeBigUInt64LE(BigInt(u), 16 + 16 * i); });
    const out = { [archiveName]: archive, [`${archiveName}.gzi`]: gzi, [`${stem}.index-v1.json.gz`]: gzipSync(discovery), [`${stem}.meta.json`]: meta };
    const directory = { index_version: 1, datestamp: d, jsonl: `${stem}.jsonl`, jsonl_sha256: sha(logical), jsonl_size: logical.length,
        bgzf: { filename: archiveName, sha256: sha(archive), bytes: archive.length, gzi_filename: `${archiveName}.gzi`, gzi_sha256: sha(gzi) },
        provenance: { existing_index_sha256: sha(discovery), metadata_sha256: sha(meta), sealed_final_sha256: '0'.repeat(64) }, stations: rows };
    out[`${stem}.station-index.json.gz`] = gzipSync(JSON.stringify(directory));
    const names = Object.keys(out).sort();
    out[`${stem}.sha256`] = Buffer.from(names.map(name => `${sha(out[name])}  ${name}\n`).join(''));
    const doc = JSON.parse(meta);
    out['OTC_latest-f1.json'] = Buffer.from(JSON.stringify({ datestamp: d, format_version: doc.format_version, min_reader_version: doc.release.min_reader_version,
        files: Object.keys(out).sort().map(name => ({ name, url: name, sha256: sha(out[name]), size: out[name].length })) }));
    return out;
}

// The server runs in a worker thread: a query blocks the main thread while its records are read. mode: "multipart",
// "ignore" (a multi-range request gets 200 and the whole file), "corrupt-one" (the last part's last byte flipped) or
// "corrupt-all" (every part flipped). A single Range is always answered correctly. Each archive request is logged.
const serverSource = `
const http = require('node:http'), fs = require('node:fs');
const { workerData, parentPort } = require('node:worker_threads');
const { files, mode, log } = workerData;
let active = 0;
http.createServer((req, res) => {
    const name = decodeURIComponent(req.url.slice(1)), body = files[name] && Buffer.from(files[name]);
    if (!body) { res.writeHead(404).end(); return; }
    const range = req.headers.range;
    if (name !== '${archiveName}' || !range) { res.writeHead(200, { 'Content-Length': body.length }).end(body); return; }
    active++;
    fs.appendFileSync(log, JSON.stringify({ range, active }) + '\\n');
    const spans = range.slice(6).split(',').map(s => s.split('-').map(Number));
    const done = (status, headers, out) => setTimeout(() => { active--; res.writeHead(status, { ...headers, 'Content-Length': out.length }).end(out); }, mode === 'ignore' ? 50 : 0);
    if (spans.length === 1) {
        const [a, b] = spans[0];
        return done(206, { 'Content-Range': 'bytes ' + a + '-' + b + '/' + body.length }, body.subarray(a, b + 1));
    }
    if (mode === 'ignore') return done(200, {}, body);
    const parts = spans.map(([a, b], i) => {
        const data = Buffer.from(body.subarray(a, b + 1));
        if (mode === 'corrupt-all' || mode === 'corrupt-one' && i === spans.length - 1) data[data.length - 1] ^= 0xff;
        return Buffer.concat([Buffer.from('\\r\\n--b\\r\\nContent-Type: application/gzip\\r\\nContent-Range: bytes ' + a + '-' + b + '/' + body.length + '\\r\\n\\r\\n'), data]);
    });
    done(206, { 'Content-Type': 'multipart/byteranges; boundary=b' }, Buffer.concat([...parts, Buffer.from('\\r\\n--b--\\r\\n')]));
}).listen(0, '127.0.0.1', function () { parentPort.postMessage(this.address().port); });
`;

async function withServer(mode, run, { extra = 0 } = {}) {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'batch-records-')), log = path.join(root, 'ranges.log');
    const gap = bgzf.recordRanges?.mergeGap;
    // one range per member: without this the fixture's adjacent members are read as one range
    if (bgzf.recordRanges) bgzf.recordRanges.mergeGap = -1;
    const worker = new Worker(serverSource, { eval: true, workerData: { files: assets(extra), mode, log } });
    try {
        const [port] = await once(worker, 'message');
        const requests = () => fs.existsSync(log) ? fs.readFileSync(log, 'utf8').trim().split('\n').map(line => JSON.parse(line)) : [];
        await run({ baseUrl: `http://127.0.0.1:${port}/`, cacheDir: path.join(root, 'cache'), requests, extra });
    } finally {
        if (bgzf.recordRanges) bgzf.recordRanges.mergeGap = gap;
        await worker.terminate();
        fs.rmSync(root, { recursive: true, force: true });
    }
}

/** The cached station records: each file's name is the SHA-256 of its bytes. */
function records(cacheDir) {
    const dir = path.join(cacheDir, 'v1', 'releases', d, 'station-records');
    const names = fs.existsSync(dir) ? fs.readdirSync(dir).filter(name => name.endsWith('.json')) : [];
    for (const name of names) assert.equal(name, `${sha(fs.readFileSync(path.join(dir, name)))}.json`);
    return names;
}

async function query(options) {
    const client = await OpenTideConstants.open(options);
    try { return client.bbox(world).map(s => JSON.stringify(s.raw)); } finally { client.close(); }
}

const local = await OpenTideConstants.open({ file: fileURLToPath(new URL(`${stem}.json`, good)), mode: 'eager' });
const expected = local.bbox(world).map(s => JSON.stringify(s.raw));
local.close();
// the world bbox reads every active station's record: its eligibility, then the stations it returns
const active = fs.readFileSync(new URL(`${stem}.jsonl`, good), 'utf8').trim().split('\n').filter(line => JSON.parse(line).status === 'active').length;

test('a discovery query reads its records in one multi-range request', async () => {
    await withServer('multipart', async ({ baseUrl, cacheDir, requests }) => {
        assert.deepEqual(await query({ baseUrl, cacheDir }), expected);
        const ranges = requests().map(r => r.range);
        assert.equal(ranges.length, 1, JSON.stringify(ranges));
        assert.equal(ranges[0].split(',').length, active);
        assert.equal(records(cacheDir).length, active);
    });
});

test('a server that ignores multi-range gets bounded single ranges', async () => {
    await withServer('ignore', async ({ baseUrl, cacheDir, requests }) => {
        assert.deepEqual(await query({ baseUrl, cacheDir }), expected);
        const all = requests(), multi = all.filter(r => r.range.includes(',')), single = all.filter(r => !r.range.includes(','));
        assert.equal(multi.length, 1, JSON.stringify(all));
        assert.deepEqual(single.map(r => r.range).sort(), multi[0].range.slice(6).split(',').map(s => `bytes=${s}`).sort());
        const peak = Math.max(...single.map(r => r.active));
        assert.ok(peak > 1 && peak <= 8, `at most 8 single ranges at once, and more than 1: ${peak}`);
        assert.equal(records(cacheDir).length, active);
    });
});

test('a corrupt part is not cached and is read again', async () => {
    await withServer('corrupt-one', async ({ baseUrl, cacheDir, requests }) => {
        assert.deepEqual(await query({ baseUrl, cacheDir }), expected);
        const ranges = requests().map(r => r.range);
        assert.equal(ranges.filter(r => r.includes(',')).length, 1, JSON.stringify(ranges));
        // the corrupt record came again in a Range of its own, and only its checked bytes are cached
        assert.equal(ranges.filter(r => !r.includes(',')).length, 1, JSON.stringify(ranges));
        assert.equal(records(cacheDir).length, active);
    });
});

test('a corrupt record that the query needs is a checksum error', async () => {
    await withServer('corrupt-all', async ({ baseUrl, cacheDir, requests }) => {
        await assert.rejects(query({ baseUrl, cacheDir }), error => error.code === 'checksum_mismatch');
        assert.ok(requests().some(r => r.range.includes(',')), JSON.stringify(requests()));
        assert.deepEqual(records(cacheDir), []);
    });
});

/** The station ids of one archive request's ranges. */
const ids = range => range.slice(6).split(',').map(span => fixtureRows.find(row => row.compressed_offset === Number(span.split('-')[0])).station_id);

test('a reference station comes with its subordinate', async () => {
    await withServer('multipart', async ({ baseUrl, cacheDir, requests }) => {
        const client = await OpenTideConstants.open({ baseUrl, cacheDir });
        try { assert.deepEqual(client.near({ lat: 37.772, lon: -122.3, radiusKm: 1 }).map(h => h.station.station_id), ['OTC-T-0003']); }
        finally { client.close(); }
        // OTC-T-0003 is a subordinate of OTC-T-0001, 15 km away, whose record its station reads
        assert.deepEqual(requests().map(r => ids(r.range)), [['OTC-T-0001', 'OTC-T-0003']]);
    });
});

test('a batch holds only what the query can use', async () => {
    await withServer('multipart', async ({ baseUrl, cacheDir, requests }) => {
        const client = await OpenTideConstants.open({ baseUrl, cacheDir });
        try {
            assert.equal(client.nearest({ lat: 21.3, lon: -157.9 }).station.station_id, 'OTC-T-0020');
            assert.deepEqual(requests().map(r => ids(r.range)), [['OTC-T-0020']]);
            const before = requests().length;
            assert.deepEqual(client.bbox({ ...world, country: 'NOR' }).map(s => s.station_id), ['OTC-T-0006', 'OTC-T-0011']);
            assert.deepEqual(requests().slice(before).map(r => ids(r.range)), [['OTC-T-0006', 'OTC-T-0011']]);
        } finally { client.close(); }
    });
});

test('iterStations reads its records in batches, and a step after another query still uses its batch', async () => {
    await withServer('multipart', async ({ baseUrl, cacheDir, requests }) => {
        const client = await OpenTideConstants.open({ baseUrl, cacheDir });
        try {
            const iterator = client.iterStations();
            const first = iterator.next().value;
            // another query between two steps: its hint must not end the iterator's
            assert.equal(client.nearest({ lat: 21.3, lon: -157.9 }).station.station_id, 'OTC-T-0020');
            const rest = [...iterator].map(s => JSON.stringify(s.raw));
            assert.deepEqual([JSON.stringify(first.raw), ...rest], expected);
            // one request for the iterator's records; the nearest station's record came with it
            assert.equal(requests().length, 1, JSON.stringify(requests()));
        } finally { client.close(); }
        assert.equal(records(cacheDir).length, active);
    });
});

test('subordinatesOf reads its stations in one request', async () => {
    await withServer('multipart', async ({ baseUrl, cacheDir, requests }) => {
        const client = await OpenTideConstants.open({ baseUrl, cacheDir });
        try {
            const reference = client.station('OTC-T-0001');
            const before = requests().length;
            assert.deepEqual(client.release.subordinatesOf(reference).map(s => s.station_id), ['OTC-T-0003', 'OTC-T-0004']);
            assert.deepEqual(requests().slice(before).map(r => ids(r.range).sort()), [['OTC-T-0003', 'OTC-T-0004']]);
        } finally { client.close(); }
    });
});

// Record files are written without fsync, so a crash can leave one empty or short. Every read checks it.
const recordFile = (cacheDir, id) => path.join(cacheDir, 'v1', 'releases', d, 'station-records', `${fixtureRows.find(row => row.station_id === id).sha256}.json`);
const tear = (cacheDir, id, keep) => { const file = recordFile(cacheDir, id); fs.writeFileSync(file, fs.readFileSync(file).subarray(0, keep)); };

test('online, torn record files are read again in one batch and replaced', async () => {
    await withServer('multipart', async ({ baseUrl, cacheDir, requests }) => {
        assert.deepEqual(await query({ baseUrl, cacheDir }), expected);
        tear(cacheDir, 'OTC-T-0007', 0);
        tear(cacheDir, 'OTC-T-0009', 100);
        const before = requests().length;
        assert.deepEqual(await query({ baseUrl, cacheDir }), expected);
        // both torn records in the first read's batch, not one request each
        assert.deepEqual(requests().slice(before).map(r => ids(r.range).sort()), [['OTC-T-0007', 'OTC-T-0009']]);
        assert.equal(records(cacheDir).length, active); // each file's name is again the SHA-256 of its bytes
    });
});

test('offline with no archive, a torn record file is checksum_mismatch', async () => {
    await withServer('multipart', async ({ baseUrl, cacheDir }) => {
        assert.deepEqual(await query({ baseUrl, cacheDir }), expected);
        tear(cacheDir, 'OTC-T-0007', 100);
        const client = await OpenTideConstants.open({ cacheDir, offline: true });
        try { assert.throws(() => client.station('OTC-T-0007'), error => error.code === 'checksum_mismatch'); }
        finally { client.close(); }
    });
});

test('offline with the archive cached, a torn record file is rebuilt from the archive', async () => {
    await withServer('multipart', async ({ baseUrl, cacheDir, requests }) => {
        assert.deepEqual(await query({ baseUrl, cacheDir }), expected);
        // the archive beside the bootstrap files, with its receipt
        const dir = path.join(cacheDir, 'v1', 'releases', d), archive = assets()[archiveName];
        fs.writeFileSync(path.join(dir, archiveName), archive);
        const receipt = JSON.parse(fs.readFileSync(path.join(dir, '.verified'), 'utf8'));
        receipt.files[archiveName] = { sha256: sha(archive), size: archive.length, url: `${baseUrl}${archiveName}` };
        fs.writeFileSync(path.join(dir, '.verified'), JSON.stringify(receipt));
        tear(cacheDir, 'OTC-T-0007', 0);
        tear(cacheDir, 'OTC-T-0012', 100);
        const before = requests().length;
        const client = await OpenTideConstants.open({ cacheDir, offline: true });
        try { assert.deepEqual(client.bbox(world).map(s => JSON.stringify(s.raw)), expected); }
        finally { client.close(); }
        assert.equal(requests().length, before);
        assert.equal(records(cacheDir).length, active);
    });
});

test('only station record files are written without fsync', async () => {
    const { createRequire, syncBuiltinESMExports } = await import('node:module');
    const nodeFs = createRequire(import.meta.url)('node:fs');
    const { openSync, fsyncSync, renameSync } = nodeFs, paths = new Map(), synced = new Set(), placed = [];
    nodeFs.openSync = function (file, ...rest) { const fd = openSync.call(this, file, ...rest); paths.set(fd, String(file)); return fd; };
    nodeFs.fsyncSync = function (fd) { synced.add(paths.get(fd)); return fsyncSync.call(this, fd); };
    nodeFs.renameSync = function (from, to) { placed.push([String(from), String(to)]); return renameSync.call(this, from, to); };
    syncBuiltinESMExports();
    try {
        await withServer('multipart', async ({ baseUrl, cacheDir }) => {
            assert.deepEqual(await query({ baseUrl, cacheDir }), expected);
            const recordsPlaced = placed.filter(([, to]) => to.includes(`${path.sep}station-records${path.sep}`));
            const others = placed.filter(([from, to]) => !recordsPlaced.some(([f]) => f === from) && to.startsWith(cacheDir));
            assert.equal(recordsPlaced.length, active);
            assert.ok(recordsPlaced.every(([from]) => !synced.has(from)), 'a station record file was fsynced');
            assert.ok(others.length > 0 && others.every(([from]) => synced.has(from)), `every other cache file is fsynced: ${JSON.stringify(others.filter(([from]) => !synced.has(from)))}`);
        });
    } finally {
        Object.assign(nodeFs, { openSync, fsyncSync, renameSync });
        syncBuiltinESMExports();
    }
});

test('iterStations: a caller that stops early has read at most 64 records; the window then grows', async () => {
    await withServer('multipart', async ({ baseUrl, cacheDir, requests }) => {
        const client = await OpenTideConstants.open({ baseUrl, cacheDir });
        try {
            const taken = [];
            for (const s of client.iterStations()) { taken.push(s.station_id); if (taken.length === 10) break; }
            assert.equal(requests().length, 1, JSON.stringify(requests().map(r => ids(r.range).length)));
            assert.equal(records(cacheDir).length, 64);
            // the rest: each blocking read is a worker; with a window fixed at 64 the 154 records left take 3 reads
            const { createRequire, syncBuiltinESMExports } = await import('node:module');
            const threads = createRequire(import.meta.url)('node:worker_threads'), Original = threads.Worker;
            let reads = 0;
            threads.Worker = class extends Original { constructor(...args) { reads++; super(...args); } };
            syncBuiltinESMExports();
            let all;
            try { all = [...client.iterStations()].length; }
            finally { threads.Worker = Original; syncBuiltinESMExports(); }
            assert.equal(all, expected.length + 200);
            assert.ok(records(cacheDir).length >= all);
            assert.equal(reads, 2, `the window grows with the stations taken: ${reads} reads`);
        } finally { client.close(); }
    }, { extra: 200 });
});

test('QueryDocs keeps at most its cap of documents, the newest, and forgets one dropped', async () => {
    const { QueryDocs } = await import('../dist/release.js');
    assert.equal(typeof QueryDocs, 'function', 'release.js exports QueryDocs');
    const docs = new QueryDocs(3), e = n => ({ station_id: `S${n}` });
    const entries = [1, 2, 3, 4].map(e);
    entries.forEach((entry, i) => docs.set(entry, { i }));
    assert.equal(docs.get(entries[0]), undefined, 'the oldest goes past the cap');
    assert.deepEqual([1, 2, 3].map(i => docs.get(entries[i])), [{ i: 1 }, { i: 2 }, { i: 3 }]);
    docs.drop(entries[2]);
    assert.equal(docs.get(entries[2]), undefined);
    assert.equal(docs.size, 2);
});

test('a record batch has a blocking budget for its multi-range rounds and its single-range fallback', async () => {
    assert.equal(typeof bgzf.batchRounds, 'function', 'bgzf.js exports batchRounds');
    for (const spans of [1, 8, 9, 64, 65, 130, 513, 1024]) {
        const groups = Math.ceil(spans / 64);
        assert.ok(bgzf.batchRounds(spans) >= Math.ceil(groups / 8) + Math.ceil(spans / 8), `${spans} spans: ${bgzf.batchRounds(spans)}`);
    }
});

// Transport: a file served for Range requests. mode: "shuffled" (the parts in reverse order), "omit" (the last part
// left out), "extra" (a part that was not asked for first), "oversized" (one part from the first start to the last
// end), "refuse" (416), "merged" (one 206 part, not multipart, that covers every span). A single Range is always
// answered correctly.
const DATA = Buffer.alloc(102400, 0).map((_, i) => i % 256);
const SPANS = [[100, 50], [40000, 60], [80000, 70]];

async function readSpans(mode, spans = SPANS) {
    const { ranges } = await import('../dist/node.js');
    const { createServer } = await import('node:http');
    const seen = [], total = DATA.length;
    const server = createServer((req, res) => {
        seen.push(req.headers.range);
        const asked = req.headers.range.slice(6).split(',').map(s => s.split('-').map(Number));
        const send = (status, headers, body) => res.writeHead(status, { ...headers, 'Content-Length': body.length }).end(body);
        if (asked.length === 1) return send(206, { 'Content-Range': `bytes ${asked[0][0]}-${asked[0][1]}/${total}` }, DATA.subarray(asked[0][0], asked[0][1] + 1));
        if (mode === 'refuse') return send(416, { 'Content-Range': `bytes */${total}` }, Buffer.alloc(0));
        const [a, b] = [asked[0][0], asked[asked.length - 1][1]];
        if (mode === 'merged') return send(206, { 'Content-Range': `bytes ${a}-${b}/${total}` }, DATA.subarray(a, b + 1));
        const parts = mode === 'oversized' ? [[a, b]] : mode === 'shuffled' ? [...asked].reverse() : mode === 'omit' ? asked.slice(0, -1) : [[total - 10, total - 1], ...asked];
        send(206, { 'Content-Type': 'multipart/byteranges; boundary=b' }, Buffer.concat([...parts.map(([x, y]) =>
            Buffer.concat([Buffer.from(`\r\n--b\r\nContent-Range: bytes ${x}-${y}/${total}\r\n\r\n`), DATA.subarray(x, y + 1)])), Buffer.from('\r\n--b--\r\n')]));
    });
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
    try {
        const got = await ranges(`http://127.0.0.1:${server.address().port}/f`, { headers: { 'User-Agent': 'test' } }, spans, total);
        assert.deepEqual(new Map(got.map(([s, bytes]) => [s, Buffer.from(bytes).toString('hex')])),
            new Map(spans.map(([s, n]) => [s, DATA.subarray(s, s + n).toString('hex')])));
        return seen;
    } finally { server.close(); }
}

test('transport: parts out of order', async () => assert.equal((await readSpans('shuffled')).length, 1));
test('transport: a part left out is read alone', async () => assert.deepEqual((await readSpans('omit')).slice(1), ['bytes=80000-80069']));
test('transport: a part not asked for is ignored', async () => assert.equal((await readSpans('extra')).length, 1));
test('transport: an oversized answer falls back to single ranges', async () =>
    assert.deepEqual((await readSpans('oversized')).slice(1).sort(), ['bytes=100-149', 'bytes=40000-40059', 'bytes=80000-80069']));
test('transport: a refused multi-range falls back to single ranges', async () => assert.equal((await readSpans('refuse')).length, 4));
test('transport: one part that covers every span', async () =>
    assert.equal((await readSpans('merged', [[100, 50], [200, 60], [300, 70]])).length, 1));

test('transport: the multi-range requests of one read run at once', async () => {
    const { ranges } = await import('../dist/node.js');
    const { createServer } = await import('node:http');
    const total = DATA.length, spans = Array.from({ length: 130 }, (_, i) => [i * 700, 100]);
    let active = 0, peak = 0, multi = 0;
    const server = createServer((req, res) => {
        const asked = req.headers.range.slice(6).split(',').map(s => s.split('-').map(Number));
        if (asked.length > 1) multi++;
        active++; peak = Math.max(peak, active);
        setTimeout(() => {
            active--;
            const body = Buffer.concat([...asked.map(([x, y]) => Buffer.concat([Buffer.from(`\r\n--b\r\nContent-Range: bytes ${x}-${y}/${total}\r\n\r\n`), DATA.subarray(x, y + 1)])), Buffer.from('\r\n--b--\r\n')]);
            res.writeHead(206, { 'Content-Type': 'multipart/byteranges; boundary=b', 'Content-Length': body.length }).end(body);
        }, 100);
    });
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
    try {
        const got = await ranges(`http://127.0.0.1:${server.address().port}/f`, { headers: { 'User-Agent': 'test' } }, spans, total);
        assert.equal(got.length, spans.length);
        for (const [s, bytes] of got) assert.equal(Buffer.from(bytes).toString('hex'), DATA.subarray(s, s + 100).toString('hex'));
        assert.equal(multi, 3);
        assert.equal(peak, 3, `the three multi-range requests overlap: ${peak}`);
    } finally { server.close(); }
});

test('multipart/byteranges parts and bad bodies', async () => {
    const { multipartByteranges } = await import('../dist/node.js');
    const body = Buffer.from('\r\n--b\r\nContent-Range: bytes 0-2/10\r\n\r\nabc\r\n--b\r\ncontent-range: bytes 5-6/10\r\n\r\nxy\r\n--b--\r\n');
    const text = parts => parts.map(([start, bytes]) => [start, Buffer.from(bytes).toString()]);
    assert.deepEqual(text(multipartByteranges(body, 'multipart/byteranges; boundary=b', 10)), [[0, 'abc'], [5, 'xy']]);
    assert.deepEqual(text(multipartByteranges(body, 'multipart/byteranges; boundary="b"', 10)), [[0, 'abc'], [5, 'xy']]);
    for (const [bad, total] of [[body, 11], [Buffer.from(body.toString().replace('abc', 'ab')), 10], [body.subarray(0, -8), 10],
        [Buffer.from(body.toString().replace('0-2', '2-0')), 10]]) {
        assert.throws(() => multipartByteranges(bad, 'multipart/byteranges; boundary=b', total));
    }
    assert.throws(() => multipartByteranges(body, 'multipart/byteranges', 10));
});
