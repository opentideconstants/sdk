import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile, open } from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { gunzipSync } from "node:zlib";
import { test } from "node:test";

const specifier = (part) => import.meta.resolve(`opentideconstants${part}`);
const workerModule = await import(specifier("/http/worker"));
const http = await import(specifier("/http"));
const { OpenTideConstants } = await import(specifier(""));
const fileRoot = process.env.OTC_HTTP_PLAN_FIXTURES;
const source = fileRoot ? (name) => pathToFileURL(join(fileRoot, name)) : (name) => new URL(`../../tests/fixtures/good/${name}`, import.meta.url);
const releaseDate = fileRoot ? "20261129" : "20991231.2";
const fileStem = fileRoot ? "OTC_20261129" : "OTC_20991231.2";
const publicJsonl = source(`${fileStem}.jsonl`);

async function fixture(t) {
    const meta = await readFile(source(`${fileStem}.meta.json`));
    const jsonl = await open(publicJsonl);
    t.after(() => jsonl.close());
    const jsonlSize = (await jsonl.stat()).size;
    let index;
    if (fileRoot) {
        index = gunzipSync(await readFile(source(`${fileStem}.index-v1.json.gz`)));
    } else {
        const base = specifier("");
        const { headerFromMeta, indexJsonl } = await import(new URL("loader.js", base));
        const { storedIndex } = await import(new URL("release.js", base));
        const bytes = await jsonl.readFile();
        const { entries } = indexJsonl(headerFromMeta(meta), bytes, false);
        const digest = createHash("sha256").update(bytes).digest("hex");
        index = new TextEncoder().encode(JSON.stringify(storedIndex(entries, releaseDate, digest, jsonlSize, "test")));
    }
    const decoded = JSON.parse(new TextDecoder().decode(index));
    const spans = decoded.stations.map(({ station_id, offset, length }) => ({ station_id, offset, length }));
    const prepared = workerModule.prepareWorkerRelease({
        datestamp: releaseDate, meta, index, spans, jsonlSize, jsonlSha256: decoded.jsonl_sha256,
    });
    const reads = [];
    const byId = new Map(spans.map((span) => [span.station_id, span]));
    async function read(station) {
        reads.push(station);
        const { offset, length } = byId.get(station);
        const buffer = Buffer.alloc(length);
        const { bytesRead } = await jsonl.read(buffer, 0, length, offset);
        assert.equal(bytesRead, length);
        return buffer;
    }
    return { prepared, reads, read, spans, meta, index, jsonlSize, jsonlSha256: decoded.jsonl_sha256 };
}

function request(path) {
    return new Request(new URL(path, "https://example.org"));
}

test("packaged Worker and regular SDK execute the same native route plan", async (t) => {
    const { prepared, reads, read } = await fixture(t);
    const client = await OpenTideConstants.open({ file: fileURLToPath(publicJsonl) });
    t.after(() => client.close());
    const cases = fileRoot ? [
        "/stations?q=San%20Francisco&limit=1",
        "/stations/OTC-ee4593cd/timeline?from=2026-11-29T00:00:00-08:00&to=2026-12-06T00:00:00-08:00&step=600&datum=mean_level&set_id=OTC-ee4593cd%2Fnoaa%2F9414290",
        "/stations/OTC-0034ae14/current-events?from=2026-11-29T00:00:00-08:00&to=2026-11-30T00:00:00-08:00&bin=1",
    ] : [
        "/stations?limit=3", "/stations/OTC-T-0008", "/stations/unknown/timeline",
        "/stations?q=San%20Francisco&limit=1",
        "/stations?lat=37.665&lon=-122.38&radius_km=100&limit=1",
        "/stations?lat=0&lon=180&radius_km=100&limit=2",
        "/stations?bbox=179,-1,-179,1&limit=2",
    ];
    for (const path of cases) {
        reads.length = 0;
        const direct = await http.handleRoute(request(path), { getClient: async () => client });
        const bounded = await workerModule.handleWorkerRoute(request(path), prepared, read);
        assert.equal(direct.status, 200, path);
        assert.equal(bounded.status, direct.status, path);
        const actual = await bounded.json();
        assert.deepEqual(actual, await direct.json(), path);
        assert.deepEqual([...bounded.headers], [...direct.headers], path);
        assert.equal(reads.length, new Set(reads).size);
        assert.ok(reads.length < 8, `${path} loaded ${reads.length} station rows`);
        if (path.includes("OTC-0034ae14")) assert.ok(reads.includes("OTC-0cfcf1db"), "selected current reference was read");
        if (path.includes("OTC-ee4593cd/timeline")) assert.equal(actual.result.prediction.items.length, 1008);
        if (path.includes("lat=37.665&")) assert.notEqual(actual.result.station_ids[0], "OTC-T-0002", "nearer flagged station is ineligible");
    }
});

test("budget failure and missing row are distinct from an unknown station", async (t) => {
    const { prepared, read, reads } = await fixture(t);
    const known = fileRoot ? "OTC-ee4593cd" : "OTC-T-0001";
    const missing = await workerModule.handleWorkerRoute(request("/stations/not-listed/timeline"), prepared, read);
    assert.deepEqual(await missing.json(), { ok: true, result: { prediction: null } });
    assert.deepEqual(reads, []);
    const over = await workerModule.handleWorkerRoute(request("/stations?limit=2"), prepared, read, { maxRows: 1 });
    assert.equal(over.status, 422);
    assert.equal((await over.json()).error.code, "request_budget_exceeded");
    assert.equal(reads.length, 1);
    const overBytes = await workerModule.handleWorkerRoute(request(`/stations/${known}`), prepared, read, { maxBytes: 1 });
    assert.equal(overBytes.status, 422);
    assert.equal(reads.length, 1);
    const fault = await workerModule.handleWorkerRoute(request(`/stations/${known}`), prepared, async () => { throw new Error("read failed"); });
    assert.equal(fault.status, 503);
    assert.equal((await fault.json()).error.code, "release_unavailable");
});

test("a release cannot associate a discovery row with another range", async (t) => {
    const { meta, index, spans, jsonlSize, jsonlSha256 } = await fixture(t);
    const wrong = spans.map((span, i) => i === spans.length - 1 ? { ...span, station_id: "unlisted" } : span);
    assert.throws(() => workerModule.prepareWorkerRelease({ datestamp: releaseDate, meta, index, spans: wrong, jsonlSize, jsonlSha256 }));
});

test("concurrent requests share the verified index and own their station reads", async (t) => {
    const { prepared, read, reads } = await fixture(t);
    const known = fileRoot ? "OTC-ee4593cd" : "OTC-T-0001";
    const path = `/stations/${known}`;
    let failedReads = 0;
    const [failed, successful] = await Promise.all([
        workerModule.handleWorkerRoute(request(path), prepared, async () => {
            failedReads++;
            throw new Error("request-local failure");
        }),
        workerModule.handleWorkerRoute(request(path), prepared, read),
    ]);
    assert.equal(failed.status, 503);
    assert.equal(successful.status, 200);
    assert.equal((await successful.json()).result.station.station_id, known);
    assert.equal(failedReads, 1);
    assert.deepEqual(reads, [known]);
    const fresh = await workerModule.handleWorkerRoute(request(path), prepared, read);
    assert.equal(fresh.status, 200);
    assert.deepEqual(reads, [known, known]);
});

test("installed SDK resolves exact public identities and explicit supersessions", async (t) => {
    const { resolvePublicStationId } = await import(new URL("release.js", specifier("")));
    const client = await OpenTideConstants.open({ file: fileURLToPath(publicJsonl) });
    t.after(() => client.close());
    const resolve = (id, system) => {
        if (resolvePublicStationId !== undefined) return resolvePublicStationId(client.release, id, system);
        const station = system === undefined ? client.station(id) : client.stationByAlias(system, id);
        return station === null ? { kind: "missing" } : { kind: "found", stationId: station.station_id };
    };
    const canonical = fileRoot ? "OTC-ee4593cd" : "OTC-T-0001";
    const noaa = fileRoot ? "9414290" : "9900001";
    assert.deepEqual(resolve(noaa), { kind: "found", stationId: canonical });
    assert.deepEqual(resolve(canonical), { kind: "found", stationId: canonical });
    assert.deepEqual(resolve(canonical, "otc"), { kind: "found", stationId: canonical });
    assert.deepEqual(resolve(canonical, "noaa"), { kind: "missing" });
    assert.deepEqual(resolve(noaa, "noaa"), { kind: "found", stationId: canonical });
    assert.deepEqual(resolve(noaa, "shom"), { kind: "missing" });
    assert.deepEqual(resolve("undisclosed-station"), { kind: "missing" });
    if (fileRoot) {
        assert.deepEqual(resolve("833"), { kind: "ambiguous" });
        assert.deepEqual(resolve("833", "shom"), { kind: "found", stationId: "OTC-0657aa03" });
        assert.deepEqual(resolve("833", "uhslc"), { kind: "found", stationId: "OTC-8d43b00b" });
    } else {
        assert.deepEqual(resolve("OTC-T-0005"), { kind: "found", stationId: canonical, superseded: "OTC-T-0005" });
        assert.deepEqual(resolve("OTC-T-0021", "otc"), { kind: "found", stationId: "OTC-T-0022", superseded: "OTC-T-0021" });
        assert.deepEqual(resolve("OTC-T-0005", "noaa"), { kind: "missing" });
    }
});

test("indexed identity lookup reads only explicitly linked tombstones", async () => {
    const base = specifier("");
    const { resolvePublicStationId } = await import(new URL("release.js", base));
    const { headerFromMeta, indexJsonl, releaseFromJsonl } = await import(new URL("loader.js", base));
    const meta = await readFile(source(`${fileStem}.meta.json`));
    const active = { status: "active", lat: 0, lon: 0, type: "reference", constant_sets: [], aliases: { noaa: ["9900001"] } };
    const retired = { station_id: "OTC-T-0005", status: "removed", removed_reason: "merged", merged_into: "OTC-T-0001",
        aliases: { noaa: ["retained", "collision"], uhslc: ["retained"] } };
    const lines = [
        { ...active, station_id: "OTC-T-0001" },
        { ...active, station_id: "OTC-T-0022", aliases: {} },
        retired,
        { ...retired, station_id: "OTC-T-0021", merged_into: "OTC-T-0022", aliases: { noaa: ["collision"] } },
        { ...retired, station_id: "OTC-T-0098", merged_into: "OTC-T-0099", aliases: { noaa: ["loop"] } },
        { ...retired, station_id: "OTC-T-0099", merged_into: "OTC-T-0098", aliases: {} },
    ];
    const bytes = Buffer.from(lines.map((row) => JSON.stringify(row)).join("\n") + "\n");
    const { entries } = indexJsonl(headerFromMeta(meta), bytes, false);
    const byOffset = new Map(entries.map((entry) => [entry.offset, entry.station_id]));
    const reads = [];
    const release = releaseFromJsonl(meta, null, {
        eager: false, files: [], index: { entries },
        reader(offset, length) {
            reads.push(byOffset.get(offset));
            return bytes.subarray(offset, offset + length);
        },
    });
    assert.deepEqual(resolvePublicStationId(release, "9900001"), { kind: "found", stationId: "OTC-T-0001" });
    assert.deepEqual(reads, []);
    assert.deepEqual(resolvePublicStationId(release, "retained"), { kind: "found", stationId: "OTC-T-0001", superseded: "retained" });
    assert.deepEqual(resolvePublicStationId(release, "collision", "noaa"), { kind: "ambiguous" });
    assert.deepEqual(resolvePublicStationId(release, "loop", "noaa"), { kind: "missing" });
    assert.deepEqual(reads, ["OTC-T-0005", "OTC-T-0021", "OTC-T-0098", "OTC-T-0099"]);
});
