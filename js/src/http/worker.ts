import { discoveryDocument } from "../bgzf.js";
import { checkBytes as checkReleaseBytes, parseEntry as parseReleaseEntry, readable as readableRelease } from "../core.js";
import { InvalidReleaseError } from "../errors.js";
import { headerFromMeta, jsonlLineSource, parseSha256 as parseReleaseManifest } from "../loader.js";
import { prepareReleaseFields, releaseFromPrepared, usableIndex, type PreparedReleaseFields } from "../release.js";
import type { FileInfo, ReleaseInfo } from "../types.js";
import { executeRoute, planRoute } from "./routes.js";

export interface WorkerReleasePointer extends ReleaseInfo {
    readonly min_reader_version: string | null;
}

// Expose the existing checks with public declaration types. Their implementation modules have private types.
export const parseEntry: (value: unknown, url: string, what?: string) => WorkerReleasePointer = parseReleaseEntry;
export const readable: (entry: { format_version: string | null; min_reader_version?: string | null }) => boolean = readableRelease;
export const checkBytes: (name: string, sha: string, size: number, expectedSha: string | null, expectedSize: number | null) => void = checkReleaseBytes;
export const parseSha256: (bytes: Uint8Array, what?: string) => Map<string, string> = parseReleaseManifest;

export interface WorkerStationSpan {
    readonly station_id: string;
    readonly offset: number;
    readonly length: number;
}

export interface WorkerReleaseInput {
    readonly datestamp: string;
    /** Metadata and uncompressed discovery bytes, already checked by the transport against its manifest. */
    readonly meta: Uint8Array;
    readonly index: Uint8Array;
    readonly jsonlSha256: string;
    readonly jsonlSize: number;
    readonly spans: readonly WorkerStationSpan[];
    readonly files?: readonly FileInfo[];
    readonly zenodoVersionDoi?: string | null;
}

export interface WorkerRelease {
    readonly datestamp: string;
}

interface WorkerReleaseData {
    fields: PreparedReleaseFields;
    spans: ReadonlyMap<number, WorkerStationSpan>;
}

const releases = new WeakMap<WorkerRelease, WorkerReleaseData>();

/** Pair the SDK's canonical index with a transport's authenticated station ranges. */
export function prepareWorkerRelease(input: WorkerReleaseInput): WorkerRelease {
    const header = headerFromMeta(input.meta);
    if (header.release["datestamp"] !== input.datestamp || !/^[0-9a-f]{64}$/.test(input.jsonlSha256)
        || !Number.isSafeInteger(input.jsonlSize) || input.jsonlSize < 0) {
        throw new InvalidReleaseError("the Worker metadata does not identify the requested release");
    }
    const conventions = new Set(header.conventions.map(row => String(row["convention_id"])));
    const licences = new Set(header.licences.map(row => String(row["licence_id"])));
    const entries = usableIndex(discoveryDocument(input.index), input.datestamp, input.jsonlSha256, input.jsonlSize, conventions, licences);
    if (entries === null || entries.length !== input.spans.length) {
        throw new InvalidReleaseError("the Worker discovery index does not identify the verified JSONL");
    }
    const spans = new Map(input.spans.map(span => [span.offset, { ...span }]));
    if (spans.size !== entries.length || entries.some(({ station_id, offset, length }) => {
        const span = spans.get(offset);
        return span === undefined || span.length !== length || span.station_id !== station_id;
    })) {
        throw new InvalidReleaseError("the Worker discovery and station directory records differ");
    }
    const release = Object.freeze({ datestamp: input.datestamp });
    const unboundSource = {
        doc() { throw new InvalidReleaseError("the Worker index has no request reader"); },
        close() {},
    };
    const fields = prepareReleaseFields(header, entries, unboundSource, input.files ?? [], false, input.zenodoVersionDoi ?? null);
    releases.set(release, { fields, spans });
    return release;
}

export interface WorkerRouteLimits {
    readonly maxRows?: number;
    readonly maxBytes?: number;
}

class NeedStationRow {
    constructor(readonly span: WorkerStationSpan) {}
}

function failure(datestamp: string, status: number, code: string, message: string): Response {
    return Response.json({ ok: false, error: { code, message, fields: {} } }, { status, headers: { DATESTAMP: datestamp } });
}

/** Run the installed native route using the same SDK selection and only the rows it asks for. */
export async function handleWorkerRoute(request: Request, prepared: WorkerRelease,
    fetchStation: (stationId: string) => Promise<Uint8Array>, limits: WorkerRouteLimits = {}): Promise<Response | null> {
    const plan = planRoute(request);
    if (plan === null) return null;
    const data = releases.get(prepared);
    if (data === undefined) throw new TypeError("a prepared Worker release is required");
    const { maxRows = 32, maxBytes = 16 * 1024 * 1024 } = limits;
    if (![maxRows, maxBytes].every(limit => Number.isSafeInteger(limit) && limit > 0)) {
        throw new RangeError("Worker station budgets must be positive safe integers");
    }

    const unavailable = () => failure(prepared.datestamp, 503, "release_unavailable", "the requested release data is unavailable");
    const rows = new Map<number, Uint8Array>();
    let bytes = 0;
    // Index metadata is shared. The row source and both hydration caches belong to this request.
    const source = jsonlLineSource(data.fields.authenticHeader, (offset, length) => {
        const span = data.spans.get(offset);
        if (span === undefined || span.length !== length) throw new InvalidReleaseError("the Worker station span is missing");
        const row = rows.get(offset);
        if (row === undefined) throw new NeedStationRow(span);
        return row;
    }, { fromIndex: true });
    const release = releaseFromPrepared({
        ...data.fields, source, policy: new Map(), cache: new Map(),
    });
    const context = {
        getRelease: async () => release,
        defer: (error: unknown) => error instanceof NeedStationRow || error instanceof InvalidReleaseError,
    };
    try {
        for (;;) {
            try {
                return await executeRoute(plan, context);
            } catch (error) {
                if (error instanceof InvalidReleaseError) return unavailable();
                if (!(error instanceof NeedStationRow)) throw error;
                const { station_id, offset, length } = error.span;
                if (rows.size === maxRows || length > maxBytes - bytes) {
                    return failure(prepared.datestamp, 422, "request_budget_exceeded", "the exact request exceeds the station read budget");
                }
                let row: Uint8Array;
                try {
                    row = await fetchStation(station_id);
                } catch {
                    return unavailable();
                }
                if (row.length !== length) return unavailable();
                rows.set(offset, row);
                bytes += length;
            }
        }
    } finally {
        release._close();
    }
}
