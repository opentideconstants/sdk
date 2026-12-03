import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { closeSync, openSync, readSync } from "node:fs";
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
const releaseDate = fileRoot ? "20261130" : "20991231.2";
const fileStem = fileRoot ? "OTC_20261130" : "OTC_20991231.2";
const publicJsonl = source(`${fileStem}.jsonl`);

async function fixture(t, directory) {
    const fixtureDate = directory ? "20991231.2" : releaseDate;
    const fixtureSource = directory ? name => new URL(`../../tests/fixtures/${directory}/${name}`, import.meta.url) : source;
    const meta = await readFile(fixtureSource(`OTC_${fixtureDate}.meta.json`));
    const jsonl = await open(fixtureSource(`OTC_${fixtureDate}.jsonl`));
    t.after(() => jsonl.close());
    const jsonlSize = (await jsonl.stat()).size;
    let index;
    if (fileRoot && !directory) {
        index = gunzipSync(await readFile(source(`${fileStem}.index-v1.json.gz`)));
    } else {
        const base = specifier("");
        const { headerFromMeta, indexJsonl } = await import(new URL("loader.js", base));
        const { storedIndex } = await import(new URL("release.js", base));
        const bytes = await jsonl.readFile();
        const { entries } = indexJsonl(headerFromMeta(meta), bytes, false);
        const digest = createHash("sha256").update(bytes).digest("hex");
        index = new TextEncoder().encode(JSON.stringify(storedIndex(entries, fixtureDate, digest, jsonlSize, "test")));
    }
    const decoded = JSON.parse(new TextDecoder().decode(index));
    const spans = decoded.stations.map(({ station_id, offset, length }) => ({ station_id, offset, length }));
    const prepared = workerModule.prepareWorkerRelease({
        datestamp: fixtureDate, meta, index, spans, jsonlSize, jsonlSha256: decoded.jsonl_sha256,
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

test("strict HTTP prediction uses a request-local selection with one verified station row", async t => {
    const { prepared, read, reads } = await fixture(t, "knc");
    const id = "OTC-T-0181";
    const from = "2099-11-29T00:00:00-08:00", to = "2099-11-30T00:00:00-08:00";
    const path = `/stations/${id}/timeline?` + new URLSearchParams({ from, to, step: 600 });
    for (const [query, set] of [["&commercial_only=true", "w-ok"], ["", "x-nc"]]) {
        reads.length = 0;
        const response = await workerModule.handleWorkerRoute(request(path + query), prepared, read, { maxRows: 1 });
        assert.equal(response.status, 200);
        assert.deepEqual(reads, [id]);
        assert.equal((await response.json()).result.prediction.set_id, `${id}/${set}`);
    }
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
    // merged_into links that loop are invalid_release, as in the SDK lookups (Release.station)
    assert.throws(() => resolvePublicStationId(release, "loop", "noaa"), (e) => e.code === "invalid_release");
    assert.deepEqual(reads, ["OTC-T-0005", "OTC-T-0021", "OTC-T-0098", "OTC-T-0099"]);
});

async function boundedFixture(t, legacyBins = false) {
    const { meta, index, jsonlSize, jsonlSha256 } = await fixture(t);
    const base = specifier("");
    const { queryPublicStations, usableIndex } = await import(new URL("release.js", base));
    const { headerFromMeta, releaseFromJsonl } = await import(new URL("loader.js", base));
    const { discoveryDocument } = await import(new URL("bgzf.js", base));
    const header = headerFromMeta(meta);
    let discovery = discoveryDocument(index);
    if (legacyBins) {
        discovery = JSON.parse(new TextDecoder().decode(index));
        for (const entry of discovery.stations) for (const set of entry.sets) delete set.current_bins;
    }
    const entries = usableIndex(discovery, releaseDate, jsonlSha256, jsonlSize,
        new Set(header.conventions.map((row) => row.convention_id)), new Set(header.licences.map((row) => row.licence_id)));
    assert.ok(entries, "the release discovery index was verified");
    const file = openSync(publicJsonl);
    t.after(() => closeSync(file));
    const reads = new Set();
    const budget = fileRoot ? 32 : 8;
    const reader = (offset, length) => {
        reads.add(offset);
        if (reads.size > budget) throw new Error("station reads exceed the Worker row budget");
        const row = Buffer.alloc(length);
        assert.equal(readSync(file, row, 0, length, offset), length);
        return row;
    };
    const fresh = () => releaseFromJsonl(meta, null, { eager: false, files: [], index: { entries }, reader });
    return { fresh, queryPublicStations, reads, budget };
}

test("late indexed pages match direct SDK order within the row budget", async (t) => {
    const { fresh, queryPublicStations, reads, budget } = await boundedFixture(t);
    const normal = await OpenTideConstants.open({ file: fileURLToPath(publicJsonl) });
    t.after(() => normal.close());
    const flags = { includeFlagged: true, includeFallback: true };
    const requests = fileRoot ? [
        [{ kind: "list", options: flags }, 40, 3],
        [{ kind: "search", options: { ...flags, name: "harbor" } }, 40, 3],
        [{ kind: "near", options: { ...flags, lat: 40.7, lon: -73.9, radiusKm: 1500 } }, 40, 3],
        [{ kind: "bbox", options: { ...flags, west: -100, south: 20, east: -50, north: 60 } }, 40, 3],
    ] : [
        [{ kind: "list", options: flags }, 3, 1],
        [{ kind: "search", options: { ...flags, name: "antimeridian" } }, 1, 1],
        [{ kind: "near", options: { ...flags, lat: 0, lon: 180, radiusKm: 100 } }, 1, 1],
        [{ kind: "bbox", options: { ...flags, west: 179, south: -1, east: -179, north: 1 } }, 1, 1],
    ];
    function firstPage(release, query, stop) {
        const { kind, options } = query;
        if (kind === "list") {
            const stations = [];
            for (const station of release.iterStations(options)) {
                stations.push({ station });
                if (stations.length === stop) break;
            }
            return stations;
        }
        if (kind === "near") return release.near({ ...options, limit: stop });
        return release[kind]({ ...options, limit: stop }).map((station) => ({ station }));
    }
    const summary = (hits) => hits.map(({ station, distance_km }) => [station.station_id, distance_km]);
    for (const [query, offset, length] of requests) {
        reads.clear();
        const bounded = fresh();
        const expected = firstPage(normal.release, query, offset + length).slice(offset);
        const actual = queryPublicStations === undefined
            ? firstPage(bounded, query, offset + length).slice(offset)
            : queryPublicStations(bounded, query, offset, length);
        assert.equal(expected.length, length, query.kind);
        assert.deepEqual(summary(actual), summary(expected), query.kind);
        assert.ok(reads.size <= budget, query.kind);
        t.diagnostic(`${query.kind} offset ${offset}: ${reads.size} rows for ${actual.length} results`);
    }
});

if (fileRoot) test("indexed current-family discovery includes the verified offset-only station", async (t) => {
    const { fresh, queryPublicStations, reads } = await boundedFixture(t);
    const stationId = "OTC-0034ae14";
    const options = { lat: 41.02167, lon: -72.12333, radiusKm: 0.01 };
    const name = "Acabonack Hbr. ent., 0.6 mile ESE of";
    const baseline = fresh().near({ ...options, kind: "current", limit: 1 });
    assert.deepEqual(baseline, [], "the public SDK kind behavior stays the same");
    reads.clear();
    const results = queryPublicStations === undefined ? baseline :
        queryPublicStations(fresh(), { kind: "near", family: "current", options }, 0, 1);
    assert.deepEqual(results.map((hit) => hit.station.station_id), [stationId]);
    assert.equal(results[0].distance_km, 0);
    assert.equal(results[0].station.kind, null);
    assert.equal(reads.size, 1);
    reads.clear();
    const byName = queryPublicStations(fresh(), { kind: "search", family: "current", options: { name, match: "exact" } }, 0, 1);
    assert.deepEqual(byName.map((hit) => hit.station.station_id), [stationId]);
    assert.equal(reads.size, 1);
    reads.clear();
    const bySource = queryPublicStations(fresh(), { kind: "list", family: "current",
        options: { country: "USA", source: "noaa-currents" } }, 0, 1);
    assert.deepEqual(bySource.map((hit) => hit.station.station_id), [stationId]);
    assert.equal(reads.size, 1);
    t.diagnostic("near, search, and list each read exactly one station row");
    const legacy = await boundedFixture(t, true);
    const legacyResults = queryPublicStations(legacy.fresh(), { kind: "near", family: "current", options }, 0, 1);
    assert.deepEqual(legacyResults.map((hit) => hit.station.station_id), [stationId]);
    assert.equal(legacy.reads.size, 2, "verify the reference row when the compact index omits its bins");
});
