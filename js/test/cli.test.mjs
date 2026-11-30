import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { OpenTideConstants, VERSION } from "../dist/index.js";
import { runPrediction } from "../dist/cli/predictions.js";

const executable = fileURLToPath(new URL("../bin/otc.js", import.meta.url));
const releaseFile = fileURLToPath(new URL("../../tests/fixtures/predict/OTC_20991231.7.jsonl", import.meta.url));
const restrictedFile = fileURLToPath(new URL("../../tests/fixtures/knc/OTC_20991231.2.jsonl", import.meta.url));
const tide = "OTC-P-0001";
const current = "OTC-P-0016";
const from = "2025-08-01T00:00:00-07:00";
const to = "2025-08-02T00:00:00-07:00";

function invoke(args, file = releaseFile) {
    return spawnSync(process.execPath, [
        executable, ...args, "--offline", "--file", file, "--mode", "stream", "--json",
    ], { encoding: "utf8" });
}

function output(args) {
    const result = invoke(args);
    assert.equal(result.status, 0, result.stderr);
    return JSON.parse(result.stdout);
}

function errorCode(args, file) {
    const result = invoke(args, file);
    assert.equal(result.status, 1);
    assert.equal(result.stdout, "");
    return JSON.parse(result.stderr).error.code;
}

test("offline info and datums identify the release and source", () => {
    const info = output(["info", tide, "--licence", " NOAA "]);
    const datum = output(["datums", tide]);
    assert.equal(info.version, VERSION);
    assert.equal(info.release, "20991231.7");
    assert.equal(info.station.station_id, tide);
    assert.deepEqual(info.sets.map((set) => set.set_id), [tide + "/noaa"]);
    assert.deepEqual(info.otc.sets.map((set) => [set.set_id, set.licence_id]), [[tide + "/noaa", "noaa"]]);
    assert.equal(datum.otc.release, info.release);
    assert.equal(datum.datums.set_id, tide + "/noaa");
    assert.equal(datum.datum_sources.station_id, tide);
});

test("nearby stations combine country and licence, then limit", () => {
    const { stations } = output(["stations", "--near", "20.01,-70", "--radius-km", "3", "--country", "US", "--licence", "noaa", "--limit", "1"]);
    assert.equal(stations.length, 1);
    assert.equal(stations[0].country, "USA");
    assert.equal(typeof stations[0].distance_km, "number");
    assert.ok(stations[0].matching_set_ids.length >= 1);
    assert.deepEqual(stations[0].otc.sets.map((set) => set.set_id), stations[0].matching_set_ids);
});

test("strict commercial policy and licence must both allow an info set", () => {
    const result = invoke(["info", "OTC-T-0181", "--commercial-only", "--licence", "nc-test"], restrictedFile);
    assert.equal(result.status, 0, result.stderr);
    const info = JSON.parse(result.stdout);
    assert.equal(info.status, "no_matching_licence");
    assert.equal(info.recommended_set_id, null);
    assert.deepEqual(info.sets, []);
    assert.deepEqual(info.otc.sets, []);
});

test("current station discovery includes usable licensed offsets", () => {
    const args = ["currents", "stations", "Sub Current", "--limit", "1"];
    const baseline = output(args).stations[0];
    const filtered = output([...args, "--licence", "noaa"]).stations[0];
    assert.equal(baseline.station_id, "OTC-P-0050");
    assert.equal(filtered.station_id, baseline.station_id);
    assert.deepEqual(filtered.otc.sets.map((model) => [model.role, model.licence_id]), [["offset", "noaa"]]);
    assert.deepEqual(output(["currents", "stations", "Sub Current No Reference Set", "--licence", "noaa"]).stations, []);
});

test("JSON failures retain SDK error codes on stderr", () => {
    assert.equal(errorCode(["info", "OTC-not-found"]), "station_not_found");
    assert.equal(errorCode(["stations", "--licence", "no-such-licence"]), "invalid_argument");
    assert.equal(errorCode(["info", tide, "--set", tide + "/noaa", "--licence", "gesla-derived"]), "no_constants");
});

test("current slack keeps canonical SDK events separate from threshold samples", () => {
    const window = ["--bin", "2", "--from", from, "--to", to];
    const currentEvents = output(["currents", "events", current, ...window]);
    const events = currentEvents.prediction.items;
    const slack = output(["currents", "slack", current, ...window]);
    assert.ok(events.some((item) => item.type === "max_flood" || item.type === "max_ebb"));
    assert.deepEqual(slack.prediction.items, events.filter((item) => item.type.startsWith("slack_")));
    assert.ok(slack.prediction.items.length > 0);
    assert.equal(slack.threshold_intervals.approximate, true);
    assert.deepEqual(slack.otc, currentEvents.otc);
    assert.equal(slack.threshold_intervals.threshold_knots, 0.5);
});

test("default windows match direct SDK results at a fixed clock", async () => {
    const client = await OpenTideConstants.open({ file: releaseFile, mode: "stream" });
    const start = new Date(from);
    const clock = () => start;
    try {
        const station = client.requireStation(tide);
        const timeline = JSON.parse(await runPrediction(client, "timeline", station, { json: true }, undefined, clock));
        const extremes = JSON.parse(await runPrediction(client, "extremes", station, { json: true }, undefined, clock));
        const directTimeline = await client.heights(station, { start, stop: new Date(start.getTime() + 24 * 3600000), stepS: 3600 });
        const directExtremes = await client.extremes(station, { start, stop: new Date(start.getTime() + 72 * 3600000) });
        assert.deepEqual(timeline.prediction.items.map((item) => item.height_m), directTimeline.items.map((item) => item.height_m));
        assert.deepEqual(extremes.prediction.items.map((item) => item.height_m), directExtremes.items.map((item) => item.height_m));
    } finally {
        await client.close();
    }
});

test("licence filtering selects a matching model and strict commercial mode checks references", () => {
    const { prediction: picked, otc } = output(["timeline", tide, "--licence", "gesla-derived", "--from", from, "--to", to]);
    assert.deepEqual(otc.sets.map((set) => [set.role, set.licence_id]), [["selected", "gesla-derived"]]);
    assert.equal(picked.set_id, tide + "/gesla-fit");
    assert.equal(errorCode([
        "extremes", "OTC-T-0187", "--commercial-only", "--from", "2099-01-01T00:00:00-08:00",
        "--to", "2099-01-02T00:00:00-08:00",
    ], restrictedFile), "reference_unavailable");
});

test("strict licensed CLI predictions and datums prefer the effective model", (t) => {
    const directory = mkdtempSync(join(tmpdir(), "otc-cli-licence-"));
    t.after(() => rmSync(directory, { recursive: true, force: true }));
    const file = join(directory, "OTC_20991231.7.json");
    const release = JSON.parse(readFileSync(new URL("../../tests/fixtures/predict/OTC_20991231.7.json", import.meta.url), "utf8"));
    const station = release.stations.find((row) => row.station_id === tide);
    const published = station.constant_sets.find((set) => set.set_id === tide + "/noaa");
    published.fallback = { reason: "licence_reading", basis: "Synthetic policy control" };
    const preferredId = tide + "/gesla-fit";
    const alternate = structuredClone(station.constant_sets.find((set) => set.set_id === preferredId));
    alternate.set_id = tide + "/a-other";
    alternate.constituents.find((item) => item.name === "M2").amplitude_m *= 2;
    station.constant_sets.push(alternate);
    writeFileSync(file, JSON.stringify(release));

    const run = (command, args = []) => {
        const result = spawnSync(process.execPath, [
            executable, command, tide, "--file", file, "--mode", "eager", "--commercial-only", ...args, "--json",
        ], { encoding: "utf8" });
        assert.equal(result.status, 0, result.stderr);
        return JSON.parse(result.stdout);
    };
    const licence = ["--licence", "gesla-derived"];
    const window = ["--from", "2010-02-28T16:00:00-08:00", "--to", "2010-03-01T02:00:00-08:00", "--step", "600"];
    const preferred = run("timeline", window).prediction;
    assert.equal(preferred.set_id, preferredId);
    assert.equal(preferred.items.length, 60);
    const prediction = run("timeline", [...window, ...licence]).prediction;
    assert.equal(prediction.set_id, preferredId);
    assert.deepEqual(prediction.items, preferred.items);
    const explicit = run("timeline", [...window, ...licence, "--set", alternate.set_id]).prediction;
    assert.equal(explicit.set_id, alternate.set_id);
    assert.notEqual(explicit.items[0].height_m, preferred.items[0].height_m);

    const datums = run("datums", licence);
    assert.equal(datums.datums.set_id, preferredId);
    assert.deepEqual(datums.otc.sets.map((set) => set.set_id), [preferredId]);
    assert.equal(run("datums", [...licence, "--set", alternate.set_id]).datums.set_id, alternate.set_id);
    assert.deepEqual(run("info", licence).sets.map((set) => set.set_id), [alternate.set_id, preferredId]);
});
