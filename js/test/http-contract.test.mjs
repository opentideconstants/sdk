import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { test } from "node:test";
import { OpenTideConstants } from "opentideconstants";
import { handleRoute } from "opentideconstants/http";

const publicRoot = process.env.OTC_HTTP_PLAN_FIXTURES;
const year = publicRoot ? "2026" : "2099";
const id = publicRoot ? "OTC-ee4593cd" : "OTC-T-0001";
const alias = publicRoot ? "9414290" : "9900001";
const currentId = publicRoot ? "OTC-0034ae14" : "OTC-T-0019";
const releaseFile = publicRoot ? join(publicRoot, "OTC_20261129.jsonl")
    : fileURLToPath(new URL("../../tests/fixtures/good/OTC_20991231.2.jsonl", import.meta.url));
const start = new Date(year + "-11-29T00:00:00-08:00");
const end = new Date(start.getTime() + 7 * 86400_000);

async function surface(t, clock = start) {
    const client = await OpenTideConstants.open({ file: releaseFile, ...(publicRoot ? { mode: "stream" } : {}) });
    t.after(() => client.close());
    const context = { getClient: async () => client, now: () => clock };
    const get = (path) => handleRoute(new Request(new URL(path, "https://test.example")), context);
    return { client, get };
}

test("preflight never opens a release and route inventory covers both compatibility families", async () => {
    const context = { getClient: () => { throw new Error("preflight must not open a release"); } };
    const options = await handleRoute(new Request("https://test.example/currents/events", { method: "OPTIONS" }), context);
    assert.equal(options.status, 204);
    assert.equal(await options.text(), "");
    assert.equal(options.headers.get("access-control-allow-origin"), "*");
    assert.match(options.headers.get("access-control-expose-headers"), /OTC-Release, Link, Retry-After/);
    const source = JSON.parse(await readFile(new URL("../src/http/openapi.json", import.meta.url), "utf8"));
    const unresolved = [];
    const visit = (node) => {
        if (node === null || typeof node !== "object") return;
        if (node.$ref?.startsWith("#/")) {
            const resolved = node.$ref.slice(2).split("/").reduce((value, part) => value?.[part], source);
            if (!resolved) unresolved.push(node.$ref);
        }
        Object.values(node).forEach(visit);
    };
    visit(source);
    assert.deepEqual(unresolved, []);
    for (const [family, event] of [["tides", "extremes"], ["currents", "events"]]) {
        const response = await handleRoute(new Request("https://test.example/" + family + "/openapi.json"), context);
        assert.equal(response.status, 200);
        const doc = await response.json();
        assert.ok(doc.paths["/" + family + "/stations/{source}/{id}/" + event].get);
        assert.ok(doc.paths["/" + family + "/timeline"].options);
        assert.ok(Object.keys(doc.paths).every(path => path.startsWith("/" + family + "/")));
    }
});

test("native timeline stays exclusive while tide compatibility includes the aligned endpoint and actual rights", async t => {
    const { get, client } = await surface(t);
    const native = await get("/stations/" + id + "/timeline?" + new URLSearchParams({ from: start.toISOString(), to: end.toISOString(), step: 600 }));
    assert.equal(native.status, 200);
    const result = (await native.json()).result.prediction;
    assert.equal(result.items.length, 1008);
    assert.equal(result.otc.sets[0].set_id, result.set_id);
    const compat = await get("/tides/stations/noaa/" + alias + "/timeline?datum=mean_level");
    assert.equal(compat.status, 200);
    const tide = await compat.json();
    assert.equal(tide.timeline.length, 1009);
    assert.equal(tide.timeline.at(-1).time, end.toISOString());
    assert.equal(tide.otc.sets[0].set_id, result.set_id);
    assert.equal(tide.otc.sets[0].licence_id, client.station(id).constantSet(result.set_id).licence.licence_id);
    for (let i = 0; i < result.items.length; i++) assert.equal(tide.timeline[i].level, result.items[i].height_m);
    const datums = await get("/stations/" + id + "/datums");
    assert.equal(datums.status, 200);
    assert.equal((await datums.json()).result.station_id, id);
    const unknown = await get("/stations/unknown/timeline");
    assert.deepEqual(await unknown.json(), { ok: true, result: { prediction: null } });
});

test("tide compatibility accepts a standard uppercase datum code and keeps native datum semantics", async t => {
    const { get } = await surface(t);
    const datum = publicRoot ? "msl" : "mllw";
    const from = start.toISOString();
    const to = new Date(start.getTime() + 7_200_000).toISOString();
    const compat = "/tides/stations/noaa/" + alias + "/timeline?" + new URLSearchParams({ start: from, end: to, units: "meters" });
    const native = "/stations/" + id + "/timeline?" + new URLSearchParams({ from, to, step: 600 });
    const upper = await get(compat + "&datum=" + datum.toUpperCase());
    const lower = await get(compat + "&datum=" + datum);
    assert.equal(lower.status, 200);
    assert.equal(upper.status, 200);
    const timeline = await upper.json();
    assert.deepEqual(timeline, await lower.json());
    assert.equal(timeline.datum, datum);
    assert.equal(timeline.timeline.length, 13);
    const unknown = await get(compat + "&datum=NoSuchDatum");
    assert.equal(unknown.status, 400);
    assert.equal((await unknown.json()).otc.code, "datum_unavailable");
    const nativeUpper = await get(native + "&datum=" + datum.toUpperCase());
    assert.equal(nativeUpper.status, 400);
    assert.equal((await nativeUpper.json()).error.code, "datum_unavailable");
    const nativeLower = await get(native + "&datum=" + datum);
    assert.equal(nativeLower.status, 200);
    const prediction = (await nativeLower.json()).result.prediction;
    assert.deepEqual(timeline.timeline.slice(0, -1).map(row => row.level), prediction.items.map(row => row.height_m));
    assert.deepEqual(timeline.otc, prediction.otc);
});

test("invalid, unknown and mismatched qualified aliases are explicit CORS-safe failures", async t => {
    const { get } = await surface(t);
    for (const [path, status, code] of [
        ["/currents/stations/" + currentId + "@x", 400, "invalid_argument"],
        ["/tides/stations/bogus/" + alias, 404, "station_not_found"],
        ["/tides/timeline?latitude=999&longitude=0", 400, "invalid_argument"],
        ["/tides/stations/noaa/" + alias + "/timeline?start=2026-02-30", 400, "invalid_argument"],
        ...(publicRoot ? [["/tides/stations/833", 400, "ambiguous_station_id"]] : []),
    ]) {
        const response = await get(path);
        assert.equal(response.status, status, path);
        assert.equal(response.headers.get("access-control-allow-origin"), "*", path);
        const error = await response.json();
        assert.equal(error.otc.code, code, path);
        assert.equal(error.otc.sets, undefined);
        if (status === 400) assert.ok(error.errors[0].path, path);
    }
});

test("native discovery and the compatible station arrays keep SDK order with additive rights", async t => {
    const { get, client } = await surface(t);
    const listing = client.iterStations();
    for (const [path, direct] of [
        ["/stations?limit=3", Array.from({ length: 3 }, () => listing.next().value)],
        ["/stations?q=San%20Francisco&limit=2", client.search({ name: "San Francisco", limit: 2 })],
        ["/stations?bbox=179,-1,-179,1&limit=2", client.bbox({ west: 179, south: -1, east: -179, north: 1, limit: 2 })],
        ["/stations?lat=37.66&lon=-122.38&radius_km=100&limit=2", client.near({ lat: 37.66, lon: -122.38, radiusKm: 100, limit: 2 }).map(row => row.station)],
    ]) {
        const response = await get(path);
        assert.equal(response.status, 200, path);
        const { result } = await response.json();
        assert.deepEqual(result.station_ids, direct.map(station => station.station_id), path);
        assert.deepEqual(result.stations.map(station => station.station_id), result.station_ids);
        assert.ok(result.stations.every(station => station.otc.selection === null));
    }
    const first = await get("/tides/stations?query=San%20Francisco&maxResults=1");
    assert.equal(first.status, 200);
    const stations = await first.json();
    assert.ok(Array.isArray(stations));
    assert.equal(stations[0].id, id);
    assert.equal(stations[0].otc.selection, null);
    assert.deepEqual(await (await get("/tides/stations?query=thisstationdoesnotexist")).json(), []);
    const page1 = await get("/stations?limit=3");
    const next = page1.headers.get("link").match(/<([^>]+)>/)[1];
    const firstIds = (await page1.json()).result.station_ids;
    const secondIds = (await (await get(next)).json()).result.station_ids;
    assert.equal(secondIds.length, 3);
    assert.ok(secondIds.every(station => !firstIds.includes(station)));
    const empty = await get("/tides/stations/noaa/" + alias + "/extremes?" + new URLSearchParams({
        start: start.toISOString(), end: new Date(start.getTime() + 1000).toISOString(), datum: "mean_level",
    }));
    assert.equal(empty.status, 200);
    const noEvents = await empty.json();
    assert.deepEqual(noEvents.extremes, []);
    assert.ok(noEvents.otc.sets.some(set => set.role === "selected"));
});

test("current compatibility preserves bin and canonical slack direction with actual reference rights", async t => {
    const { get } = await surface(t);
    const response = await get("/currents/stations/" + currentId + "@1/events?" +
        new URLSearchParams({ start: start.toISOString(), end: new Date(start.getTime() + 86400_000).toISOString() }));
    assert.equal(response.status, 200);
    const result = await response.json();
    assert.equal(result.units, "knots");
    assert.equal(result.otc.selection.bin, 1);
    assert.equal(result.otc.selection.reference_bin, publicRoot ? 13 : null);
    if (publicRoot) assert.equal(result.events.length, 8);
    assert.ok(result.events.some(row => row.kind === "slack" && row.type === "slack_before_ebb"));
    assert.ok(result.events.some(row => row.kind === "slack" && row.type === "slack_before_flood"));
    if (!publicRoot) {
        assert.ok(result.otc.sets.some(set => set.role === "selected" && set.station_id === currentId));
        return;
    }
    assert.ok(result.otc.sets.some(set => set.role === "reference" && set.station_id === "OTC-0cfcf1db"));
    const nearby = await get("/currents/stations?query=Acabonack&maxResults=2");
    assert.ok((await nearby.json()).some(row => row.id === currentId));
    const restricted = await get("/currents/stations/OTC-00054e4a/events");
    assert.equal(restricted.status, 451);
    const refusal = await restricted.json();
    assert.equal(refusal.otc.code, "provider_restricted");
    assert.equal(refusal.otc.sets, undefined);
    const restrictedSet = "OTC-ee4593cd/gesla-fit/san_francisco_ca-551-usa-uhslc_fd";
    const strict = await get("/tides/stations/noaa/9414290/timeline?" + new URLSearchParams({
        datum: "mean_level", set_id: restrictedSet, commercial_only: "true",
    }));
    assert.equal(strict.status, 451);
    const denied = await strict.json();
    assert.equal(denied.otc.code, "licence_restricted");
    assert.equal(denied.otc.sets, undefined);
});
