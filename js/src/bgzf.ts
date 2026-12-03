/** @internal Authenticated native BGZF source; logical JSONL identity stays distinct from physical files. */
import { RANGE_CONCURRENCY } from './constants.js';
import { ChecksumError, InvalidReleaseError, NetworkError, OfflineError, UnsupportedError } from './errors.js';
import { isObject, type Json } from './json.js';
import { parseSha256, releaseFromJsonl } from './loader.js';
import { usableIndex, type Release } from './release.js';
import type { NodeMod } from './node-api.js';
import type { Ctx, Verified, PointerEntry } from './core.js';
import { fetchChecked, httpRetryBudgetMs, parseEntry, relDir } from './core.js';
import type { FileInfo } from './types.js';
import type { HttpOptions } from './platform.js';

export const bgzfNames = (d: string) => ({ archive: `OTC_${d}.jsonl.gz`, gzi: `OTC_${d}.jsonl.gz.gzi`, directory: `OTC_${d}.station-index.json.gz`, discovery: `OTC_${d}.index-v1.json.gz`, meta: `OTC_${d}.meta.json`, manifest: `OTC_${d}.sha256` });
export function hasBgzf(d: string, rows: { has(name: string): boolean }): boolean {
    const n = bgzfNames(d); return rows.has(n.directory) || rows.has(n.gzi);
}
export function bgzfBootstrap(d: string): string[] { const n = bgzfNames(d); return [n.directory, n.discovery, n.gzi, n.meta]; }
export function requireBgzf(d: string, rows: ReadonlyMap<string, string>): void {
    for (const name of [...bgzfBootstrap(d), bgzfNames(d).archive]) if (!rows.has(name)) throw new ChecksumError(`${name} is not listed in ${bgzfNames(d).manifest}`, { file: name, expected: null, actual: null });
}
export function bgzfUsable(d: string, present: Set<string>, verified?: Verified | null): boolean {
    return !!verified && bgzfBootstrap(d).every(name => present.has(name) && verified.files[name]?.sha256 != null);
}
/** The blocking budget of a batch of `spans` ranges, in request timeouts: its multi-range requests and then the
 * single-range reads they may fall back to, each RANGE_CONCURRENCY at once. There are at most `spans` of each. */
export const batchRounds = (spans: number): number => 2 * Math.ceil(spans / RANGE_CONCURRENCY);
/** Compressed spans closer than `mergeGap` bytes are read as one range (a test lowers it to read each span alone). */
export const recordRanges = { mergeGap: 16 << 10 };
export const bgzfHttp = (ctx: Ctx): HttpOptions => ({ headers: { 'User-Agent': ctx.userAgent, 'Accept-Encoding': 'identity' }, timeout: ctx.timeout, proxy: ctx.proxy, caFile: ctx.caFile });

export async function bgzfWrites(ctx: Ctx, d: string, rows: Map<string, string>, entry: PointerEntry | null): Promise<[string, Uint8Array][]> {
    if (ctx.platform.name !== 'node') throw new UnsupportedError('BGZF Range station loading needs native Node');
    requireBgzf(d, rows);
    const writes: [string, Uint8Array][] = [];
    for (const name of bgzfBootstrap(d)) writes.push([name, await fetchChecked(ctx, name, rows, entry)]);
    return writes;
}

interface RecordSpan { station_id: string; offset: number; length: number; sha256: string; compressed_offset: number; compressed_length: number; block_count: number; within: number; }
interface Directory { jsonl_sha256: string; jsonl_size: number; archive_sha256: string; archive_size: number; spans: Map<number, RecordSpan>; index_sha256: string; }
const sha = (value: unknown): value is string => typeof value === 'string' && /^[0-9a-f]{64}$/.test(value);
const integer = (value: unknown): value is number => typeof value === 'number' && Number.isSafeInteger(value) && value >= 0;
function bad(message: string): never { throw new InvalidReleaseError(message); }
function decode(bytes: Uint8Array, name: string): Json {
    try { return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes)); }
    catch (cause) { throw new InvalidReleaseError(`${name} is not valid JSON`, { cause }); }
}
function unzip(node: NodeMod, bytes: Uint8Array, name: string): Uint8Array {
    try { return node.gunzipSync(bytes); } catch (cause) { throw new InvalidReleaseError(`${name} does not decompress`, { cause }); }
}

/** @internal Parse the existing discovery envelope and expose rows individually to the native validator. */
type IndexBytes = { readonly length: number; byteAt(index: number): number | undefined; subarray(start: number, end?: number): Uint8Array };
export function discoveryDocument(bytes: Uint8Array | IndexBytes): unknown {
    const byteAt = bytes instanceof Uint8Array ? (index: number) => bytes[index] : bytes.byteAt;
    let quoted = false, escaped = false, depth = 0, keyStart = -1, arrayStart = -1;
    for (let i = 0; i < bytes.length; i++) {
        const byte = byteAt(i);
        if (quoted) {
            if (escaped) escaped = false;
            else if (byte === 92) escaped = true;
            else if (byte === 34) {
                quoted = false;
                if (depth === 1 && keyStart >= 0) {
                    const key = decode(bytes.subarray(keyStart, i + 1), 'discovery key');
                    let after = i + 1; while (byteAt(after) === 32 || byteAt(after) === 9 || byteAt(after) === 10 || byteAt(after) === 13) after++;
                    if (byteAt(after) === 58 && key === 'stations') {
                        after++; while (byteAt(after) === 32 || byteAt(after) === 9 || byteAt(after) === 10 || byteAt(after) === 13) after++;
                        if (byteAt(after) !== 91) return bad('discovery stations is not an array');
                        arrayStart = after; break;
                    }
                }
            }
            continue;
        }
        if (byte === 34) { quoted = true; keyStart = depth === 1 ? i : -1; }
        else if (byte === 123 || byte === 91) depth++;
        else if (byte === 125 || byte === 93) depth--;
    }
    if (arrayStart < 0) return bad('discovery has no stations array');
    const spans: [number, number][] = [];
    let start = arrayStart + 1, end = -1;
    quoted = false; escaped = false; depth = 1;
    const append = (until: number, final: boolean) => {
        let first = start, last = until;
        while (first < last && (byteAt(first) === 32 || byteAt(first) === 9 || byteAt(first) === 10 || byteAt(first) === 13)) first++;
        while (last > first && (byteAt(last - 1) === 32 || byteAt(last - 1) === 9 || byteAt(last - 1) === 10 || byteAt(last - 1) === 13)) last--;
        if (first === last) { if (!final || spans.length) bad('empty discovery station row'); }
        else spans.push([first, last]);
    };
    for (let i = start; i < bytes.length; i++) {
        const byte = byteAt(i);
        if (quoted) { if (escaped) escaped = false; else if (byte === 92) escaped = true; else if (byte === 34) quoted = false; continue; }
        if (byte === 34) quoted = true;
        else if (byte === 123 || byte === 91) depth++;
        else if (byte === 125 || byte === 93) {
            depth--;
            if (depth === 0) { if (byte !== 93) bad('broken discovery array'); append(i, true); end = i; break; }
        } else if (byte === 44 && depth === 1) { append(i, false); start = i + 1; }
    }
    if (end < 0) return bad('truncated discovery array');
    const envelope = new Uint8Array(arrayStart + 1 + bytes.length - end);
    envelope.set(bytes.subarray(0, arrayStart + 1)); envelope.set(bytes.subarray(end), arrayStart + 1);
    const doc = decode(envelope, 'discovery envelope');
    if (!isObject(doc)) return bad('invalid discovery envelope');
    const target: Json[] = new Array(spans.length);
    let cachedIndex = -1, cached: Json = null;
    const row = (index: number) => {
        if (index !== cachedIndex) { const span = spans[index]; cached = decode(bytes.subarray(span[0], span[1]), 'discovery station'); cachedIndex = index; }
        return cached;
    };
    doc['stations'] = new Proxy(target, {
        has: (array, key) => typeof key === 'string' && /^(0|[1-9][0-9]*)$/.test(key) ? Number(key) < spans.length : Reflect.has(array, key),
        get: (array, key, receiver) => typeof key === 'string' && /^(0|[1-9][0-9]*)$/.test(key) && Number(key) < spans.length ? row(Number(key)) : Reflect.get(array, key, receiver),
    });
    return doc;
}
function directory(node: NodeMod, d: string, bytes: Uint8Array, gzi: Uint8Array, rows: Map<string, string>): Directory {
    const n = bgzfNames(d);
    const doc = decode(unzip(node, bytes, n.directory), n.directory);
    if (!isObject(doc) || doc['index_version'] !== 1 || doc['datestamp'] !== d || doc['jsonl'] !== `OTC_${d}.jsonl`
        || !sha(doc['jsonl_sha256']) || !integer(doc['jsonl_size']) || !isObject(doc['bgzf']) || !isObject(doc['provenance']) || !Array.isArray(doc['stations'])) bad('invalid BGZF station directory');
    const bg = doc['bgzf'], provenance = doc['provenance'];
    if (bg['filename'] !== n.archive || bg['gzi_filename'] !== n.gzi || bg['sha256'] !== rows.get(n.archive) || bg['gzi_sha256'] !== rows.get(n.gzi)
        || !integer(bg['bytes']) || !sha(provenance['existing_index_sha256']) || provenance['metadata_sha256'] !== rows.get(n.meta)) bad('BGZF directory manifest identity differs');
    const logicalSize = doc['jsonl_size'], archiveSize = bg['bytes'];
    if (gzi.length < 8) bad('GZI is truncated');
    const view = new DataView(gzi.buffer, gzi.byteOffset, gzi.byteLength);
    const count = view.getBigUint64(0, true);
    if (count > BigInt(Number.MAX_SAFE_INTEGER) || BigInt(gzi.length) !== 8n + count * 16n) bad('GZI count differs from byte length');
    const blocks: [number, number][] = [[0, 0]];
    for (let i = 0; i < Number(count); i++) {
        const c = view.getBigUint64(8 + i * 16, true), u = view.getBigUint64(16 + i * 16, true);
        const previous = blocks[blocks.length - 1];
        if (c >= BigInt(archiveSize) || u >= BigInt(logicalSize) || c <= BigInt(previous[0]) || u <= BigInt(previous[1])) bad('GZI offsets are invalid');
        blocks.push([Number(c), Number(u)]);
    }
    const preceding = (offset: number) => {
        let low = 0, high = blocks.length;
        while (low + 1 < high) { const middle = Math.floor((low + high) / 2); if (blocks[middle][1] <= offset) low = middle; else high = middle; }
        return low;
    };
    const spans = new Map<number, RecordSpan>(), ids = new Set<string>();
    let previousEnd = 0;
    for (const row of doc['stations']) {
        if (!isObject(row) || typeof row['station_id'] !== 'string' || ids.has(row['station_id']) || !integer(row['offset']) || !integer(row['length']) || row['length'] <= 0
            || row['offset'] < previousEnd || row['offset'] + row['length'] > logicalSize || !sha(row['sha256']) || !integer(row['compressed_offset']) || !integer(row['compressed_length']) || row['compressed_length'] <= 0
            || row['compressed_offset'] + row['compressed_length'] > archiveSize || !integer(row['block_count']) || row['block_count'] <= 0 || typeof row['bgzf_virtual_offset'] !== 'string' || !/^(0|[1-9][0-9]*)$/.test(row['bgzf_virtual_offset'])) bad('invalid BGZF directory record');
        const first = preceding(row['offset']), last = preceding(row['offset'] + row['length'] - 1);
        const within = row['offset'] - blocks[first][1];
        const virtual = BigInt(row['bgzf_virtual_offset']);
        const end = blocks[last + 1]?.[0];
        if (within >= 65536 || virtual > 0xffffffffffffffffn || virtual !== BigInt(blocks[first][0]) * 65536n + BigInt(within)
            || row['compressed_offset'] !== blocks[first][0] || row['block_count'] !== last - first + 1 || end !== undefined && row['compressed_length'] !== end - blocks[first][0]) bad('BGZF record span does not agree with GZI');
        const span: RecordSpan = { station_id: row['station_id'], offset: row['offset'], length: row['length'], sha256: row['sha256'], compressed_offset: row['compressed_offset'], compressed_length: row['compressed_length'], block_count: row['block_count'], within };
        spans.set(span.offset, span); ids.add(span.station_id); previousEnd = span.offset + span.length;
    }
    return { jsonl_sha256: doc['jsonl_sha256'], jsonl_size: logicalSize, archive_sha256: bg['sha256'] as string, archive_size: archiveSize, spans, index_sha256: provenance['existing_index_sha256'] };
}

function recordBytes(node: NodeMod, compressed: Uint8Array, span: RecordSpan): Uint8Array {
    const output = new Uint8Array(span.length);
    let position = 0, written = 0, skip = span.within, blocks = 0;
    try {
        while (position < compressed.length) {
            const member = compressed.subarray(position);
            if (member.length < 26 || member[0] !== 31 || member[1] !== 139 || member[2] !== 8 || member[3] !== 4) bad('invalid BGZF member header');
            const extra = member[10] + member[11] * 256;
            let cursor = 12, size = 0;
            while (cursor + 4 <= 12 + extra && cursor + 4 <= member.length) {
                const length = member[cursor + 2] + member[cursor + 3] * 256;
                if (member[cursor] === 66 && member[cursor + 1] === 67 && length === 2 && cursor + 6 <= member.length) size = member[cursor + 4] + member[cursor + 5] * 256 + 1;
                cursor += 4 + length;
            }
            if (cursor !== 12 + extra || size < 26 || size > 65536 || size > member.length) bad('invalid BGZF member size');
            const decoded = node.gunzipMember(member.subarray(0, size));
            if (skip > decoded.length) bad('BGZF virtual offset exceeds member');
            const take = Math.min(span.length - written, decoded.length - skip);
            output.set(decoded.subarray(skip, skip + take), written); written += take; skip = 0;
            position += size; blocks++;
        }
    } catch (cause) { throw new ChecksumError(`BGZF record ${span.station_id} does not decompress`, { file: span.station_id, expected: span.sha256, actual: null, cause }); }
    if (blocks !== span.block_count || written !== span.length || node.sha256Sync(output) !== span.sha256) throw new ChecksumError(`BGZF record ${span.station_id} checksum differs`, { file: span.station_id, expected: span.sha256, actual: node.sha256Sync(output) });
    return output;
}

export function loadBgzf(ctx: Ctx, node: NodeMod, verified: Verified, d: string, files: readonly FileInfo[], warn: (message: string) => void, fileDirectory?: string): Release {
    const store = ctx.store!;
    const n = bgzfNames(d), dir = fileDirectory ?? store.describe(relDir(d));
    const manifest = node.readIfExists(node.nodePath.join(dir, n.manifest));
    if (!manifest) throw new ChecksumError('cached BGZF manifest is missing', { file: n.manifest, expected: null, actual: null });
    let entry: PointerEntry | null = null;
    for (const pointerName of fileDirectory ? [] : ['OTC_latest-f1.json', 'OTC_latest.json']) {
        const pointer = node.readIfExists(store.describe(`pointer/${pointerName}`));
        if (pointer) {
            const candidate = parseEntry(decode(pointer, pointerName), new URL(pointerName, ctx.baseUrl).href);
            if (candidate.datestamp === d) { entry = candidate; break; }
        }
    }
    if (!entry && !fileDirectory) {
        const catalogue = node.readIfExists(store.describe('pointer/OTC_index.json'));
        if (catalogue) {
            let doc: Json = null;
            try { doc = decode(catalogue, 'OTC_index.json'); }
            catch (error) {
                // This optional catalogue is not evidence that the pinned release is corrupt.
                if (!(error instanceof InvalidReleaseError)) throw error;
            }
            const releases = isObject(doc) ? doc['releases'] : null;
            const selected = Array.isArray(releases) ? releases.find(candidate => isObject(candidate) && candidate['datestamp'] === d) : null;
            if (selected) entry = parseEntry(selected, new URL('OTC_index.json', ctx.baseUrl).href, 'OTC_index.json');
        }
    }
    const rows = parseSha256(manifest, n.manifest);
    if (entry) {
        const manifestRow = entry.files.find(f => f.name === n.manifest);
        if (!manifestRow || manifestRow.sha256 !== node.sha256Sync(manifest) || manifestRow.size !== manifest.length) throw new ChecksumError('cached pointer manifest binding differs', { file: n.manifest, expected: manifestRow?.sha256 ?? null, actual: node.sha256Sync(manifest) });
        for (const [name, digest] of rows) if (entry.files.find(f => f.name === name)?.sha256 !== digest) throw new ChecksumError('cached pointer and manifest differ', { file: name, expected: entry.files.find(f => f.name === name)?.sha256 ?? null, actual: digest });
    }
    requireBgzf(d, rows);
    const checked = (name: string) => {
        const bytes = node.readIfExists(node.nodePath.join(dir, name));
        const receipt = verified.files[name];
        if (!bytes || !receipt || receipt.sha256 !== rows.get(name) || bytes.length !== receipt.size || node.sha256Sync(bytes) !== receipt.sha256) throw new ChecksumError(`${name}: cached bootstrap differs`, { file: name, expected: receipt?.sha256 ?? null, actual: bytes ? node.sha256Sync(bytes) : null });
        return bytes;
    };
    const meta = checked(n.meta), gzi = checked(n.gzi);
    const source = directory(node, d, checked(n.directory), gzi, rows);
    const discovery = checked(n.discovery);
    let indexBytes: Uint8Array | IndexBytes, closeIndex = () => {};
    if (fileDirectory) {
        // A caller-owned FILE bundle need not allow derived cache files beside its authenticated inputs.
        indexBytes = unzip(node, discovery, n.discovery);
        const actual = node.sha256Sync(indexBytes);
        if (actual !== source.index_sha256) throw new ChecksumError('decoded discovery index checksum differs', { file: n.discovery, expected: source.index_sha256, actual });
    } else {
        const indexPath = node.nodePath.join(dir, 'index-v1.json');
        const indexSize = node.prepareIndexFile(discovery, indexPath, source.index_sha256);
        const indexReader = node.openLineReader(indexPath);
        closeIndex = () => indexReader.close();
        // One window of the file in memory: the scan and the row reads go through the file in order, so most of them
        // need no read of their own (a read per row made a warm open spend about half a second in reads).
        const CHUNK = 1 << 20;
        let chunk: Uint8Array = new Uint8Array(), chunkStart = -1;
        const load = (offset: number) => { chunkStart = offset; chunk = indexReader.read(offset, Math.min(CHUNK, indexSize - offset)); };
        indexBytes = {
            length: indexSize,
            subarray(start: number, end = indexSize) {
                if (end - start > CHUNK) return indexReader.read(start, end - start);
                if (start < chunkStart || end > chunkStart + chunk.length) load(start);
                return chunk.subarray(start - chunkStart, end - chunkStart);
            },
            byteAt(offset) {
                if (offset < 0 || offset >= indexSize) return undefined;
                if (offset < chunkStart || offset >= chunkStart + chunk.length) load(offset);
                return chunk[offset - chunkStart];
            },
        };
    }
    const identities = () => {
        const doc = decode(meta, n.meta);
        if (!isObject(doc) || !Array.isArray(doc['conventions']) || !Array.isArray(doc['licences'])) return bad('metadata convention/licence lists are missing');
        return { conventions: new Set(doc['conventions'].map(c => isObject(c) ? String(c['convention_id']) : '')),
            licences: new Set(doc['licences'].map(l => isObject(l) ? String(l['licence_id']) : '')) };
    };
    const ids = identities();
    let entries;
    try { entries = usableIndex(discoveryDocument(indexBytes), d, source.jsonl_sha256, source.jsonl_size, ids.conventions, ids.licences); }
    finally { closeIndex(); }
    if (!entries || entries.length !== source.spans.size || entries.some(e => { const span = source.spans.get(e.offset); return !span || span.length !== e.length || span.station_id !== e.station_id; })) bad('discovery and BGZF directory records differ');
    const archivePath = node.nodePath.join(dir, n.archive);
    const archiveRow = verified.files[n.archive];
    const local = archiveRow?.sha256 === source.archive_sha256 && archiveRow.size === source.archive_size && node.statSize(archivePath) === source.archive_size ? node.openLineReader(archivePath) : null;
    let closed = false;
    // The running query's hint. Queries are synchronous, so one query runs at a time.
    // A query that hints one step at a time (iterStations) gives the same offsets array each step: the hint built
    // from it is reused, with its cursor.
    type Hint = { offsets: number[]; at: Map<number, number>; cursor: number; window: number };
    let current: Hint | undefined, last: { from: readonly number[]; hint: Hint | undefined } | undefined;
    const hint = (offsets: readonly number[], window: number) => {
        if (last?.from === offsets && offsets.length) {
            current = last.hint;
            if (current) current.window = window;
            return current;
        }
        const kept = offsets.filter(o => source.spans.has(o)), at = new Map<number, number>();
        kept.forEach((o, i) => { if (!at.has(o)) at.set(o, i); });
        current = kept.length ? { offsets: kept, at, cursor: 0, window } : undefined;
        if (offsets.length) last = { from: offsets, hint: current };
        return current;
    };
    // Every read of a cached record checks its SHA-256 (cached() below), so a record file needs no fsync. One fsync per
    // record made a cold discovery query of a few hundred stations spend over a second in fsync.
    const recordWrite = { fsync: false };
    const recordPathOf = (span: RecordSpan) => node.nodePath.join(dir, 'station-records', `${span.sha256}.json`);
    // The uncached hinted records after span (or after the last hinted read), at most window - 1 of them.
    const following = (span: RecordSpan): RecordSpan[] => {
        if (!current) return [];
        const at = current.at.get(span.offset);
        if (at !== undefined) current.cursor = at;
        const out: RecordSpan[] = [], seen = new Set([span.offset]);
        for (const offset of current.offsets.slice(at ?? current.cursor)) {
            if (out.length + 1 >= current.window) break;
            if (seen.has(offset)) continue;
            seen.add(offset);
            const other = source.spans.get(offset)!;
            // a file of another size is torn (record files are not fsynced): it comes in the batch too
            if (node.statSize(recordPathOf(other)) !== other.length) out.push(other);
        }
        return out;
    };
    const reader = (offset: number, length: number) => {
        if (closed) throw new InvalidReleaseError('BGZF source is closed');
        const span = source.spans.get(offset);
        if (!span || span.length !== length) return bad('logical read does not match an authenticated BGZF record');
        if (fileDirectory && local) return recordBytes(node, local.read(span.compressed_offset, span.compressed_length), span);
        const recordPath = recordPathOf(span);
        const cached = () => {
            const bytes = node.readIfExists(recordPath);
            if (bytes && (bytes.length !== span.length || node.sha256Sync(bytes) !== span.sha256)) {
                // offline with the archive cached, the locked read below rebuilds the record from it
                if (ctx.offline && !local) throw new ChecksumError('cached station record checksum differs', { file: recordPath, expected: span.sha256, actual: node.sha256Sync(bytes) });
                return null;
            }
            return bytes;
        };
        const hit = cached();
        if (hit) return hit;
        if (ctx.offline && !local) throw new OfflineError(`station ${span.station_id} is not cached and the client is offline`);
        const unlock = node.lockRecord(dir);
        try {
            const again = cached(); if (again) return again;
            let compressed: Uint8Array;
            if (local) compressed = local.read(span.compressed_offset, span.compressed_length);
            else {
                const url = files.find(f => f.name === n.archive && f.sha256 === source.archive_sha256 && f.size === source.archive_size)?.url
                    ?? entry?.files.find(f => f.name === n.archive)?.url ?? new URL(n.archive, ctx.baseUrl).href;
                // Keep the blocking boundary outside all attempts and permitted Retry-After waits.
                const timeoutMs = httpRetryBudgetMs(((ctx.timeout ?? 10) + (ctx.timeout ?? 60)) * 1000) + 5000;
                const batch = [span, ...following(span)];
                if (batch.length === 1) {
                    const result = node.runBlocking(new URL('./range-worker.js', import.meta.url), { url, options: bgzfHttp(ctx), start: span.compressed_offset, length: span.compressed_length, total: source.archive_size }, timeoutMs);
                    if (!result.ok || !result.bytes) throw new NetworkError(result.message ?? 'BGZF Range worker failed', { url, status: result.status ?? null });
                    compressed = result.bytes;
                } else compressed = fetchBatch(url, batch, timeoutMs);
            }
            const bytes = recordBytes(node, compressed, span);
            node.mkdirp(node.nodePath.dirname(recordPath)); node.writeAtomicSync(recordPath, bytes, recordWrite);
            return bytes;
        } finally { unlock(); }
    };
    /**
     * The compressed span of batch[0]. The other records come in the same requests; each is checked as a single read
     * is and cached. One that fails its check is not cached: the read that needs it fetches it again and throws.
     */
    const fetchBatch = (url: string, batch: RecordSpan[], timeoutMs: number): Uint8Array => {
        const merged: [number, number][] = [];
        for (const r of [...batch].sort((a, b) => a.compressed_offset - b.compressed_offset)) {
            const start = r.compressed_offset, end = start + r.compressed_length, last = merged[merged.length - 1];
            if (last && start <= last[1] + recordRanges.mergeGap) last[1] = Math.max(last[1], end);
            else merged.push([start, end]);
        }
        const rounds = batchRounds(merged.length);
        const result = node.runBlocking(new URL('./range-worker.js', import.meta.url), { op: 'ranges', url, options: bgzfHttp(ctx), spans: merged.map(([a, b]) => [a, b - a]), total: source.archive_size }, timeoutMs * rounds);
        if (!result.ok || !result.spans) throw new NetworkError(result.message ?? 'BGZF Range worker failed', { url, status: result.status ?? null });
        const got = new Map(result.spans);
        const slice = (r: RecordSpan) => {
            let a = merged[0][0];
            for (const [start] of merged) if (start <= r.compressed_offset) a = start;
            const bytes = got.get(a);
            if (!bytes) throw new NetworkError('BGZF Range worker left out a span', { url, status: null });
            return bytes.subarray(r.compressed_offset - a, r.compressed_offset - a + r.compressed_length);
        };
        for (const other of batch.slice(1)) {
            let bytes: Uint8Array;
            try { bytes = recordBytes(node, slice(other), other); }
            catch (error) { if (error instanceof ChecksumError || error instanceof InvalidReleaseError) continue; throw error; }
            const otherPath = recordPathOf(other);
            if (node.statSize(otherPath) !== other.length) { node.mkdirp(node.nodePath.dirname(otherPath)); node.writeAtomicSync(otherPath, bytes, recordWrite); }
        }
        return slice(batch[0]);
    };
    try { return releaseFromJsonl(meta, null, { eager: false, files, zenodoVersionDoi: verified.zenodo_version_doi ?? null, index: { entries }, reader, hint,
        close: () => { closed = true; local?.close(); }, warn, commercialOnly: ctx.commercialOnly, commercialBasis: ctx.commercialBasis, historicalOffsetsPolicy: ctx.historicalOffsetsPolicy }); }
    catch (error) { local?.close(); throw error; }
}
