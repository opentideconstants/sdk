import assert from "node:assert/strict";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { test } from "node:test";
import { OpenTideConstants } from "opentideconstants";
import { handleRoute, stationTimeline } from "opentideconstants/http";

const publicRoot = process.env.OTC_HTTP_PLAN_FIXTURES;
const year = publicRoot ? "2026" : "2099";
const id = publicRoot ? "OTC-ee4593cd" : "OTC-T-0001";
const alias = publicRoot ? "9414290" : "9900001";
const currentId = publicRoot ? "OTC-0034ae14" : "OTC-T-0019";
const releaseFile = publicRoot ? join(publicRoot, "OTC_20261130.jsonl")
    : fileURLToPath(new URL("../../tests/fixtures/good/OTC_20991231.2.jsonl", import.meta.url));
const start = new Date(year + "-11-29T00:00:00-08:00");
const end = new Date(start.getTime() + 7 * 86400_000);

async function surface(t, clock = start, file = releaseFile) {
    const client = await OpenTideConstants.open({ file, mode: file.endsWith(".jsonl") ? "stream" : "eager" });
    t.after(() => client.close());
    const context = { getClient: async () => client, now: () => clock };
    const get = (path) => handleRoute(new Request(new URL(path, "https://test.example")), context);
    return { client, context, get };
}

const fixture = path => fileURLToPath(new URL("../../tests/fixtures/" + path, import.meta.url));
const from = "2099-11-29T00:00:00-08:00", to = "2099-11-30T00:00:00-08:00";
const nativeWindow = new URLSearchParams({ from, to, step: 600 }).toString();
const tideWindow = new URLSearchParams({ start: from, end: to, datum: "mean_level" }).toString();

test("HTTP commercial selection uses the SDK fallback and named handlers enforce the same policy", async t => {
    const { context, get } = await surface(t, start, fixture("knc/OTC_20991231.2.jsonl"));
    const station = "OTC-T-0181";
    const native = `/stations/${station}/timeline?${nativeWindow}`;
    const compat = `/tides/stations/${station}/timeline?${tideWindow}`;
    const strict = "&commercial_only=true";
    const denied = strict + "&set_id=" + station + "/x-nc";
    for (const request of [native + denied, compat + denied]) {
        const response = await get(request);
        assert.equal(response.status, 451);
        assert.equal((await response.json()).otc.code, "licence_restricted");
    }
    const restricted = await get(native + strict);
    const named = await stationTimeline(new Request(new URL(native + strict, "https://test.example")), context, station);
    const namedDenial = await stationTimeline(new Request(new URL(native + denied, "https://test.example")), context, station);
    assert.equal(restricted.status, 200);
    assert.equal(named.status, 200);
    assert.equal(namedDenial.status, 451);
    const prediction = (await restricted.json()).result.prediction;
    assert.deepEqual((await named.json()).result.prediction, prediction);
    assert.equal(prediction.set_id, station + "/w-ok");
    assert.equal((await (await get(native)).json()).result.prediction.set_id, station + "/x-nc");
    const compatible = await get(compat + strict);
    assert.equal(compatible.status, 200);
    const timeline = await compatible.json();
    assert.equal(timeline.otc.selection.effective_set_id, prediction.set_id);
    assert.deepEqual(timeline.timeline.slice(0, -1).map(row => row.level), prediction.items.map(row => row.height_m));
});

test("prediction attribution and compatibility licence describe an explicitly chosen gauge model", async t => {
    const { get } = await surface(t, start, fixture("good/OTC_20991231.2.jsonl"));
    const setId = "OTC-T-0001/gesla-fit";
    const set = "&set_id=" + setId;
    const native = await get(`/stations/OTC-T-0001/timeline?${nativeWindow}${set}`);
    const compat = await get(`/tides/stations/OTC-T-0001/timeline?${tideWindow}${set}`);
    for (const response of [native, compat]) {
        assert.equal(response.status, 200);
        const attribution = decodeURIComponent(response.headers.get("attribution"));
        assert.match(attribution, /GESLA/);
        assert.doesNotMatch(attribution, /Example Ocean Service/);
    }
    const { station, otc } = await compat.json();
    assert.equal(station.license.type, "CC-BY-4.0");
    assert.equal(station.source.id, "gesla-fit");
    assert.equal(otc.sets[0].licence_id, "gesla-derived");
    for (const field of ["region", "continent"]) assert.equal(Object.hasOwn(station, field), false);
    assert.equal(Object.hasOwn(station.license, "notes"), false);
    assert.equal(station.license.url, "https://example.org/gesla-test");
    assert.equal(station.source.url, station.license.url);
    assert.equal(station.otc.selection, null);
    const datums = await get(`/stations/OTC-T-0001/datums?set_id=${setId}`);
    assert.equal(datums.status, 200);
    const { result } = await datums.json();
    assert.equal(result.datums.set_id, setId);
    assert.equal(Object.hasOwn(station, "defaultDatum"), result.datums.chart_datum !== null);
    assert.equal(station.defaultDatum ?? null, result.datums.chart_datum);
    assert.deepEqual(station.datums, Object.fromEntries(result.datums.levels.map(level => [level.key, level.value_m])));
    const attribution = decodeURIComponent(datums.headers.get("attribution"));
    assert.match(attribution, /GESLA/);
    assert.doesNotMatch(attribution, /Example Ocean Service/);
});

test("current prediction bearings follow the evaluated set or the evaluated station offset and bin", async t => {
    const root = await mkdtemp(join(tmpdir(), "otc-http-current-"));
    t.after(() => rm(root, { recursive: true, force: true }));
    const file = join(root, "OTC_20991231.2.json");
    const release = JSON.parse(await readFile(fixture("good/OTC_20991231.2.json"), "utf8"));
    const row = release.stations.find(row => row.station_id === "OTC-T-0019");
    const alternate = structuredClone(row.constant_sets[0]);
    alternate.set_id = "OTC-T-0019/alternate";
    Object.assign(alternate.current_bins[0], { mean_flood_dir_deg: 211, mean_ebb_dir_deg: 31 });
    row.constant_sets.push(alternate);
    await writeFile(file, JSON.stringify(release));
    const { get } = await surface(t, start, file);
    const window = new URLSearchParams({ start: from, end: to });
    const response = await get(`/currents/stations/OTC-T-0019/timeline?${window}&set_id=${alternate.set_id}`);
    assert.equal(response.status, 200);
    const result = await response.json();
    assert.deepEqual([result.floodDirection, result.ebbDirection], [211, 31]);
    assert.deepEqual(result.station.current, { flood_direction: 211, ebb_direction: 31 });
    assert.equal(result.otc.selection.effective_set_id, alternate.set_id);
    const offset = await surface(t, start, fixture("predict/OTC_20991231.7.jsonl"));
    const period = new URLSearchParams({ start: "2010-02-28T16:00:00-08:00", end: "2010-03-02T16:00:00-08:00" });
    const events = await offset.get(`/currents/stations/OTC-P-0050@1/events?${period}`);
    assert.equal(events.status, 200);
    const body = await events.json();
    assert.deepEqual([body.floodDirection, body.ebbDirection], [45, 225]);
    assert.deepEqual([body.otc.selection.bin, body.otc.selection.reference_bin], [1, 1]);
    assert.deepEqual(body.otc.sets.map(set => [set.role, set.station_id]), [["offset", "OTC-P-0050"], ["reference", "OTC-P-0016"]]);
    assert.match(decodeURIComponent(events.headers.get("attribution")), /Example Ocean Service/);
});

test("current offset events fail closed if the offset licence cannot be resolved", async t => {
    const root = await mkdtemp(join(tmpdir(), "otc-http-offset-licence-"));
    t.after(() => rm(root, { recursive: true, force: true }));
    const file = join(root, "OTC_20991231.7.json");
    const release = JSON.parse(await readFile(fixture("predict/OTC_20991231.7.json"), "utf8"));
    const offset = release.stations.find(row => row.station_id === "OTC-P-0050").current_offsets[0];
    const period = new URLSearchParams({ start: "2010-02-28T16:00:00-08:00", end: "2010-03-02T16:00:00-08:00" });
    const path = `/currents/stations/OTC-P-0050@1/events?${period}`;
    delete offset.licence_id;
    await writeFile(file, JSON.stringify(release));
    const missing = await surface(t, start, file);
    for (const query of ["", "&commercial_only=true"]) {
        const response = await missing.get(path + query);
        assert.equal(response.status, 400);
        const body = await response.json();
        assert.equal(body.otc.code, "invalid_release");
        assert.match(body.message, /offset licence.*OTC-P-0050/);
        assert.equal(body.events, undefined);
    }
    offset.licence_id = "unresolved-licence";
    await writeFile(file, JSON.stringify(release));
    const unknown = await surface(t, start, file);
    const response = await unknown.get(path);
    assert.equal(response.status, 400);
    assert.equal((await response.json()).otc.code, "invalid_release");
});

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
    assert.equal(tide.station.license.commercial_use, true);
    for (let i = 0; i < result.items.length; i++) assert.equal(tide.timeline[i].level, result.items[i].height_m);
    const datums = await get("/stations/" + id + "/datums");
    assert.equal(datums.status, 200);
    assert.equal((await datums.json()).result.station_id, id);
    const unknown = await get("/stations/unknown/timeline");
    assert.deepEqual(await unknown.json(), { ok: true, result: { prediction: null } });
    if (publicRoot) {
        const day = new URLSearchParams({ start: "2026-11-30T00:00:00-08:00", end: "2026-12-01T00:00:00-08:00", datum: "mean_level", units: "meters" });
        for (const id of ["OTC-000cb5d3", "OTC-0120ed93", "OTC-00b6ed94"]) {
            const list = await get(`/tides/stations?query=${id}`);
            assert.equal(list.status, 200, id);
            const stations = await list.json();
            assert.equal(stations.find(station => station.id === id).license.commercial_use, false, id);
            const detail = await get(`/tides/stations/${id}`);
            assert.equal(detail.status, 200, id);
            assert.equal((await detail.json()).license.commercial_use, false, id);
            const response = await get(`/tides/stations/${id}/timeline?${day}`);
            assert.equal(response.status, 200, id);
            const prediction = await response.json();
            assert.equal(prediction.timeline.length, 145, id);
            assert.ok(prediction.otc.sets.some(set => set.noncommercial && set.fallback === "licence_reading"), id);
            assert.equal(prediction.station.license.commercial_use, false, id);
        }
    }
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
    assert.equal(result.station.license.commercial_use, true);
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
    const day = new URLSearchParams({ start: "2026-11-30T00:00:00-08:00", end: "2026-12-01T00:00:00-08:00" });
    for (const id of ["OTC-03684b52", "OTC-0c601a65", "OTC-10ea0872"]) {
        const response = await get(`/currents/stations/${id}/events?${day}`);
        assert.equal(response.status, 451, id);
        const body = await response.json();
        assert.equal(body.otc.code, "provider_restricted", id);
        assert.match(body.otc.restriction, /source provider/, id);
        assert.equal(body.otc.sets, undefined, id);
        assert.equal(body.events, undefined, id);
    }
    const absent = await get(`/currents/stations/OTC-ffffffffffffffff/events?${day}`);
    assert.equal(absent.status, 404);
    assert.equal((await absent.json()).otc.code, "station_not_found");
    const restrictedSet = "OTC-ee4593cd/gesla-fit/san_francisco_ca-551-usa-uhslc_fd";
    const strict = await get("/tides/stations/noaa/9414290/timeline?" + new URLSearchParams({
        datum: "mean_level", set_id: restrictedSet, commercial_only: "true",
    }));
    assert.equal(strict.status, 451);
    const denied = await strict.json();
    assert.equal(denied.otc.code, "licence_restricted");
    assert.equal(denied.otc.sets, undefined);
});

test("native and compatibility station routes follow merged_into by the same rules", async t => {
    const { get } = await surface(t, start, fixture("redirect/OTC_20991231.2.jsonl"));
    // OTC-T-0901 -> 0902 -> 0005 -> OTC-T-0001; OTC-T-0930 has 9 links; OTC-T-0911 and 0912 loop
    const native = await get("/stations/OTC-T-0901");
    assert.equal(native.status, 200);
    assert.equal((await native.json()).result.station.station_id, "OTC-T-0001");
    const compat = await get("/tides/stations/OTC-T-0901");
    assert.equal(compat.status, 200);
    assert.equal((await compat.json()).id, "OTC-T-0001");
    for (const id of ["OTC-T-0930", "OTC-T-0911"]) {
        for (const path of [`/stations/${id}`, `/tides/stations/${id}`]) {
            const response = await get(path);
            assert.equal(response.status, 400, path);
            assert.equal((await response.json()).otc.code, "invalid_release", path);
        }
    }
});
