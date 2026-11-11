/** @internal Bounded transport only: the caller owns the release cache lock. */
import { workerData, type MessagePort } from 'node:worker_threads';
import { inflateIndex, range } from './node.js';
import { ChecksumError, NetworkError, OpenTideConstantsError } from './errors.js';
import type { HttpOptions } from './platform.js';
import type { BlockingResult } from './node-api.js';

type Data = { op?: 'range'; url: string; options: HttpOptions; start: number; length: number; total: number }
    | { op: 'inflate'; bytes: Uint8Array; file: string; sha256: string };
const { port, data } = workerData as { port: MessagePort; data: Data };
let result: BlockingResult;
try {
    result = data.op === 'inflate' ? { ok: true, size: await inflateIndex(data.bytes, data.file, data.sha256) }
        : { ok: true, bytes: await range(data.url, data.options, data.start, data.length, data.total) };
} catch (error) {
    result = { ok: false, message: error instanceof Error ? error.message : String(error) };
    if (error instanceof OpenTideConstantsError) result.code = error.code;
    if (error instanceof NetworkError) Object.assign(result, { url: error.url, status: error.status });
    if (error instanceof ChecksumError) Object.assign(result, { expected: error.expected, actual: error.actual });
}
port.postMessage(result);
