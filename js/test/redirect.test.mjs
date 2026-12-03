// Station lookups follow tombstone merged_into links (tests/fixtures/redirect).
import { test } from "node:test";
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { OpenTideConstants, InvalidReleaseError, StationNotFoundError, StationRemovedError } from "../dist/index.js";

const fixture = (name) => fileURLToPath(new URL(`../../tests/fixtures/redirect/${name}`, import.meta.url));
const OPENS = {
    eager: { file: fixture("OTC_20991231.2.json"), mode: "eager" },
    stream: { file: fixture("OTC_20991231.2.jsonl"), mode: "stream" },
};
const AT = [new Date("2099-06-01T00:00:00Z")];

async function eachClient(fn) {
    for (const options of Object.values(OPENS)) {
        const c = await OpenTideConstants.open(options);
        try {
            await fn(c);
        } finally {
            await c.close();
        }
    }
}

function assertRedirected(c, asked, survivor) {
    for (const st of [c.station(asked), c.requireStation(asked)]) {
        assert.deepEqual([st.station_id, st.redirected_from], [survivor, asked]);
    }
}

test("a direct lookup is not redirected", () => eachClient((c) => {
    assert.equal(c.station("OTC-T-0001").redirected_from, null);
    assert.equal(c.requireStation("OTC-T-0001").redirected_from, null);
}));

test("one hop", () => eachClient((c) => {
    assertRedirected(c, "OTC-T-0005", "OTC-T-0001");
    assert.deepEqual(c.station("OTC-T-0005").raw, c.station("OTC-T-0001").raw);
    assert.equal(c.tombstone("OTC-T-0005").merged_into, "OTC-T-0001");
    assert.equal(c.station("OTC-T-0001").redirected_from, null); // the cached survivor is unchanged
}));

test("multi-hop", () => eachClient((c) => {
    assertRedirected(c, "OTC-T-0901", "OTC-T-0001"); // 0901 -> 0902 -> 0005 -> 0001
    assertRedirected(c, "OTC-T-0931", "OTC-T-0001"); // 8 links, the most a lookup follows
}));

test("a loop, or too many links, is invalid_release", () => eachClient((c) => {
    for (const lookup of [(id) => c.station(id), (id) => c.requireStation(id)]) {
        assert.throws(() => lookup("OTC-T-0911"), (e) => e instanceof InvalidReleaseError && e.message.includes("OTC-T-0911 -> OTC-T-0912 -> OTC-T-0911"));
        assert.throws(() => lookup("OTC-T-0930"), (e) => e instanceof InvalidReleaseError && e.message.includes("more than 8 merged_into links"));
    }
}));

test("a removal without merged_into keeps station_removed", () => eachClient((c) => {
    // OTC-T-0921 has no merged_into; 0922 links to it; 0923 links to an id the release does not have
    for (const sid of ["OTC-T-0921", "OTC-T-0922", "OTC-T-0923"]) {
        assert.equal(c.station(sid), null);
        assert.throws(() => c.requireStation(sid), (e) => e instanceof StationRemovedError && e.tombstone.station_id === sid);
    }
    assert.equal(c.tombstone("OTC-T-0921").merged_into, null);
    assert.throws(() => c.requireStation("OTC-T-9999"), StationNotFoundError);
}));

test("predictions by a removed id use the survivor", () => eachClient(async (c) => {
    const via = await c.heightsAt("OTC-T-0901", AT);
    const direct = await c.heightsAt("OTC-T-0001", AT);
    assert.equal(via.station_id, "OTC-T-0001");
    assert.deepEqual(via.items.map((i) => i.height_m), direct.items.map((i) => i.height_m));
    await assert.rejects(c.heightsAt("OTC-T-0921", AT), StationRemovedError);
}));

test("a redirected station is a station of its release", () => eachClient(async (c) => {
    const st = c.station("OTC-T-0005");
    assert.equal(c.attribution([st]), c.attribution([c.station("OTC-T-0001")]));
    assert.deepEqual((await c.heightsAt(st, AT)).items.map((i) => i.height_m),
        (await c.heightsAt("OTC-T-0001", AT)).items.map((i) => i.height_m));
}));
