import {historicalProjection, historicalSha256} from './historical-hash.js';
import type * as prediction from './predict/engine.js';
import {retainedDatum,subordinateOffsetId} from './predict/datum.js';
import type * as C from './canonical-types.js';
import * as X from './errors.js';
import {AstroTable} from './predict/astro.js';
import {DatumInfo,DatumLevel,Ranges} from './predict/results.js';
import type {HeightSeries,ExtremeList,CurrentSeries,CurrentEventList} from './predict/results.js';
import { BATCH_RECORDS, compareDatestamps, foldName } from "./constants.js";
import {
    FileError, InvalidArgumentError, InvalidReleaseError, StationNotFoundError, StationRemovedError,
} from "./errors.js";
import { arr, deepFreeze, en, isObject, num, obj, str, time, val, type Json, type JsonObject } from "./json.js";
import type {
    DatumSources, DatumDeclaration, DatumAlternativePath, DatumPredictionBinding, SourceRecord, Fallback, HistoricalOffsetVintage, HistoricalOffsetProvenance, ConstantSetsOptions, Constituent, Convention, Datum, DroppedConstituent, FileInfo, HeightAdjustedType, Kind,
    BboxOptions, Licence, NearOptions, NearestOptions, Nearby, Other, Provenance, ProvenanceBuild, QcFlag, QcStatus, Quantity,
    RecordSpan, SearchOptions, SourceType, StationFilters, StationStatus, StationType, Stats, SubordinateOffsets,
    TimeBase, TimeBaseEvidence, Tombstone, Validation,
} from "./types.js";

const EARTH_R_KM = 6371.0088;
const QC_STATUSES = ["ok", "flagged", "no_constants"] as const;
/** The qc_status values of a set with constants: only these count as a usable source. */
const WITH_CONSTANTS: ReadonlySet<string> = new Set(["ok", "flagged"]);
const DEG = Math.PI / 180;

const versionDoiNotes = new WeakMap<Release, string | null>();

/** @internal Metadata read for this release may refresh its DOI without changing its frozen data. */
export function noteReleaseVersionDoi(release: Release, doi: string | null): void {
    if (doi !== null) versionDoiNotes.set(release, doi);
}

// ------------------------------------------------------------------------------------------ index

/** @internal One constant set in a stream index entry. */
export interface StoredSet {
    set_id: string | null;
    source: string | null;
    source_type: string | null;
    quantity: string | null;
    qc_status: string | null;
    convention_id: string | null;
    licence_id: string | null;
    constituents: string[];
    fallback: JsonObject | null;
    current_bins: number[];
}

/** @internal One entry of index-v1.json, exactly as gives it (the same in every SDK). */
export interface StoredEntry {
    offset: number;
    length: number;
    station_id: string;
    status: string;
    name: string | null;
    name_folded: string | null;
    country: string | null;
    type: string | null;
    lat: number | null;
    lon: number | null;
    kind: string | null;
    aliases: Record<string, string[]>;
    reference_station_id: string | null;
    offsets_licence_id: string | null;
    recommended_set_id: string | null;
    sets: StoredSet[];
    subordinate_offsets: JsonObject | null;
    subordinate_offset_alternatives?: {offset_id: string; offsets: JsonObject}[];
    prediction_profiles?: JsonObject;
    current_offsets: JsonObject[];
}

const SET_KEYS = ["set_id", "source", "source_type", "quantity", "qc_status", "convention_id", "licence_id"] as const;
const ENTRY_STR = ["name", "name_folded", "country", "type", "kind", "reference_station_id", "offsets_licence_id", "recommended_set_id"] as const;
const PRIVATE_SET_KEYS = ["source_record_id", "source_version", "datum"] as const;
const CURRENT_BASE_KEYS = ["bin", "reference_bin", "reference_station_id", "licence_id"] as const;
const CURRENT_ADJUSTMENTS = ["time_adj_max_flood_min", "time_adj_max_ebb_min", "time_adj_slack_before_flood_min", "time_adj_slack_before_ebb_min", "flood_amp_ratio", "ebb_amp_ratio"] as const;

/** @internal Admitted field presence, independent of the informational writer name. Never serialized. */
export interface IndexPresence {
    own: "full" | "sparse" | "base";
    offsets: "full" | "projected" | "sparse";
    offsetFields: readonly (readonly string[])[];
    privateSets: boolean;
    bins: boolean;
    baseFallback: boolean;
    fallback: readonly boolean[];
    retained?: readonly string[];
}

/** @internal One line (station or tombstone) of a release, as the SDK keeps it in memory: the stored entry plus derived facts. */
export interface IndexEntry {
    stored: StoredEntry;
    /** Legacy discovery entries omit the own-offset payload; never serialized into index-v1.json. */
    legacyOffsets?: boolean;
    indexPresence?: IndexPresence;
    offset: number;
    length: number;
    station_id: string;
    status: string;
    name: string;
    name_folded: string;
    country: string | null;
    type: string | null;
    kind: string | null;
    lat: number | null;
    lon: number | null;
    aliases: Record<string, string[]>;
    reference_station_id: string | null;
    recommended_set_id: string | null;
    recommended_source_type: string | null;
    recommended_licence_id: string | null;
    offsets_licence_id: string | null;
    usable_sources: string[];
    set_sources: string[];
    set_qc_statuses: string[];
    constituent_names: string[];
}

/** @internal The release document without its stations (the `.meta.json` sidecar). */
export interface ReleaseHeader {
    raw: JsonObject;
    format_version: string;
    release: JsonObject;
    conventions: JsonObject[];
    licences: JsonObject[];
}

/** @internal Station documents by index position. */
export interface StationSource {
    doc(entry: IndexEntry, position: number): JsonObject;
    close(): void;
    /** The record offsets the running query reads, in order ([] when it is done): a source that reads records
     * over the network reads up to `window` of them together. Returns the hint, whose window the query narrows as
     * it finds stations. */
    hint?(offsets: readonly number[], window: number): { window: number } | undefined;
}

/**
 * The load rules of the licence fields: commercial_use is a JSON boolean (absent or null is
 * invalid); restriction and terms_url, when present, are strings (a JSON null is not one); a
 * non-commercial licence has both, and an spdx, which the non-commercial notice prints.
 */
function checkLicence(l: JsonObject): void {
    const id = String(l["licence_id"]);
    const cu = l["commercial_use"];
    if (typeof cu !== "boolean") throw new InvalidReleaseError(`licence ${id}: commercial_use must be true or false`);
    for (const k of ["restriction", "terms_url"]) {
        if (Object.hasOwn(l, k) && typeof l[k] !== "string") throw new InvalidReleaseError(`licence ${id}: ${k} must be a string`);
    }
    if (cu) return;
    for (const k of ["restriction", "terms_url", "spdx"]) {
        if (typeof l[k] !== "string") throw new InvalidReleaseError(`licence ${id}: a licence with commercial_use false needs ${k}`);
    }
}

/** @internal Check the release header; throws invalid_release. */
export function parseHeader(doc: unknown): ReleaseHeader {
    if (!isObject(doc)) throw new InvalidReleaseError("the release document is not a JSON object");
    const fv = doc["format_version"];
    const release = doc["release"];
    if (typeof fv !== "string") throw new InvalidReleaseError("format_version is missing");
    if (!isObject(release) || typeof release["datestamp"] !== "string") throw new InvalidReleaseError("release.datestamp is missing");
    const conventions = doc["conventions"];
    const licences = doc["licences"];
    if (!Array.isArray(conventions) || !Array.isArray(licences)) throw new InvalidReleaseError("conventions or licences is missing");
    const created = release["created"];
    if (created !== undefined && created !== null && typeof created !== "string") throw new InvalidReleaseError("release.created is not a string");
    checkedTime(created, "release.created");
    const sv = release["source_versions"];
    if (sv !== undefined && sv !== null && !(isObject(sv) && Object.values(sv).every((x) => typeof x === "string"))) {
        throw new InvalidReleaseError("release.source_versions is not an object of strings");
    }
    if (!conventions.every(isObject) || !licences.every(isObject)) throw new InvalidReleaseError("a convention or licence is not a JSON object");
    const cs = conventions.filter(isObject);
    const ls = licences.filter(isObject);
    if (cs.some((c) => typeof c["convention_id"] !== "string") || ls.some((l) => typeof l["licence_id"] !== "string")) {
        throw new InvalidReleaseError("a convention or licence has no id");
    }
    for (const l of ls) {
        // the attribution text prints both; a null provider is allowed
        const provider = l["provider"];
        if (typeof l["attribution"] !== "string" || !(provider === undefined || provider === null || typeof provider === "string")) {
            throw new InvalidReleaseError(`licence ${String(l["licence_id"])}: attribution must be a string and provider a string or null`);
        }
        checkLicence(l);
    }
    for (const [list, key] of [[cs, "convention_id"], [ls, "licence_id"]] as const) {
        const seen = new Set<string>();
        for (const x of list) {
            const id = String(x[key]);
            if (seen.has(id)) throw new InvalidReleaseError(`${key} ${id} appears twice`);
            seen.add(id);
        }
    }
    return deepFreeze({ raw: doc, format_version: fv, release, conventions: cs, licences: ls });
}

/**
 * The JSON type of each known field that the SDK reads (tolerant is not lax). Absent or
 * null is always allowed here; required fields are checked where they are used. T a string, N a finite number,
 * I a finite number with an integral value, O an object, L a list of objects, S a list of strings, A a list.
 * The same table is in the Python, Ruby and C SDKs.
 */
type FieldType = "B" | "T" | "N" | "I" | "O" | "L" | "S" | "A";
type FieldTypes = Readonly<Record<string, FieldType>>;
const STATION_TYPES: FieldTypes = {
    name: "T", country: "T", timezone: "T", type: "T", recommended_set_id: "T", status: "T",
    recommended_is_fallback: "B", source_records: "L", aliases: "O", constant_sets: "L", validation: "L", subordinate_offsets: "O", current_offsets: "A",
};
const OFFSET_TYPES: FieldTypes = {
    offset_id: "T", source: "T", source_type: "T", source_version: "T", source_record_id: "T",
    qc_status: "T", qc_flags: "L", fallback: "O", vintage: "O", provenance: "O",
    reference_station_id: "T", licence_id: "T", height_adjusted_type: "T",
    time_offset_high_min: "N", time_offset_low_min: "N", height_offset_high: "N", height_offset_low: "N",
};
const VALIDATION_TYPES: FieldTypes = {
    set_id: "T", reference_source: "T", reference_station: "T", window: "T", reference_distance_km: "N",
    time_mae_min: "N", time_p95_min: "N", time_bias_min: "N", height_mae_m: "N", range_error_m: "N",
    missed_events: "I", extra_events: "I", previous_release: "O",
};
const SET_TYPES: FieldTypes = {
    set_id: "T", source: "T", source_type: "T", quantity: "T", source_record_id: "T", source_version: "T",
    convention_id: "T", licence_id: "T", qc_status: "T", constituents: "L", dropped_constituents: "L", qc_flags: "L",
    fallback: "O", record_span: "O", datum: "O", time_base: "O", provenance: "O", current_bins: "A",
};
const SPAN_TYPES: FieldTypes = { good_samples: "I" };
const DATUM_TYPES: FieldTypes = { msl_offset_m: "N", named: "O" };
const CONSTITUENT_TYPES: FieldTypes = {
    name: "T", source_name: "T", doodson: "T", kept_reason: "T", speed_deg_per_hour: "N", amplitude_m: "N",
    phase_deg: "N", amp_uncertainty_m: "N", phase_uncertainty_deg: "N",
};
const QC_FLAG_TYPES: FieldTypes = { flag: "T", reason: "T", values: "O" };
const DROPPED_TYPES: FieldTypes = { name: "T", dropped_reason: "T", detail: "T" };
const TIME_BASE_TYPES: FieldTypes = {
    code: "T", reason: "T", declared: "T", published: "T", decided_in: "T", decided_build_commit: "T",
    correction: "O", months_dropped: "S", evidence: "L",
};
const CORRECTION_TYPES: FieldTypes = { from: "T", to: "T" };
const EVIDENCE_TYPES: FieldTypes = { comparator_kind: "T", comparator_id: "T", detail: "T", distance_km: "N", lag_min: "N" };
const PROVENANCE_TYPES: FieldTypes = {
    adapter_version: "T", carried_from_release: "T", selection_reason: "T", input_sha256: "S", decision: "O",
};

function finite(v: Json | undefined): v is number {
    return typeof v === "number" && Number.isFinite(v);
}

function typeOk(v: Json | undefined, t: FieldType): boolean {
    if (v === undefined || v === null) return true;
    switch (t) {
        case "B": return typeof v === "boolean";
        case "T": return typeof v === "string";
        case "N": return finite(v);
        case "I": return finite(v) && Number.isInteger(v);
        case "O": return isObject(v);
        case "L": return Array.isArray(v) && v.every(isObject);
        case "S": return Array.isArray(v) && v.every((x) => typeof x === "string");
        default: return Array.isArray(v);
    }
}

/** The members of an object, as a list of objects (absent or null: none). Call after its type is checked. */
function objects(o: JsonObject, k: string): JsonObject[] {
    const v = o[k];
    return Array.isArray(v) ? v.filter(isObject) : [];
}

/**
 * A created or record_span time: null when absent, else an RFC 3339 time with real calendar fields
 * in years 1 to 9999 in UTC; anything else is invalid_release, never a rolled-over date or null.
 */
function checkedTime(v: Json | undefined, what: string): Date | null {
    if (v === undefined || v === null) return null;
    const t = time(v);
    if (t === null) throw new InvalidReleaseError(`${what} is not an RFC 3339 time: ${JSON.stringify(v)}`);
    return t;
}

/**
 * Tolerant is not lax: a known field with the wrong JSON type is invalid_release at load, in every path,
 * instead of a field that is silently dropped or a raw TypeError at query time.
 */
/** @internal The original known-field validation, independent of reference resolution. */
export function checkShape(doc: JsonObject, id: string): void {
    const check = (o: JsonObject, table: FieldTypes, what: string) => {
        for (const [k, t] of Object.entries(table)) {
            if (!typeOk(o[k], t)) throw new InvalidReleaseError(`station ${id}: ${what}${k} has the wrong type`);
        }
    };
    const checkQcFlag = (flag: JsonObject, where: string) => {
        check(flag, QC_FLAG_TYPES, `${where}qc_flags.`);
        const values = obj(flag, "values");
        if (values && !Object.values(values).every((value) => value === null || finite(value))) {
            throw new InvalidReleaseError(`station ${id}: ${where}a qc_flags value is not a number or null`);
        }
    };
    check(doc, STATION_TYPES, "");
    checkPredictionProfiles(doc, subordinateOffsetModels(doc));
    const a = doc["aliases"];
    if (isObject(a)) {
        for (const [system, ids] of Object.entries(a)) {
            if (!(typeof ids === "string" || (Array.isArray(ids) && ids.every((x) => typeof x === "string")))) {
                throw new InvalidReleaseError(`station ${id}: aliases.${system} has the wrong type`);
            }
        }
    }
    const off = obj(doc, "subordinate_offsets");
    if (off) checkHistoricalOffsets(off);
    checkSourceRecords(doc);
    if (off) {
        check(off, OFFSET_TYPES, "subordinate_offsets.");
        check(off, {datum: "O"}, "subordinate_offsets.");
        const fallback = obj(off, "fallback");
        if (fallback) check(fallback, {reason: "T", basis: "T", otc_finding: "T", preferred_set_id: "T"}, "subordinate_offsets.fallback.");
        const datum = obj(off, "datum");
        if (datum) {
            check(datum, {...DATUM_TYPES, basis: "O", zero: "T", zero_name: "T", chart_datum: "T"}, "subordinate_offsets.datum.");
            if (!Object.values(obj(datum, "named") ?? {}).every(finite)) throw new InvalidReleaseError(`station ${id}: subordinate_offsets.datum.named has a value that is not a number`);
            for (const basis of Object.values(obj(datum, "basis") ?? {})) {
                if (basis === null) continue;
                if (!isObject(basis)) throw new InvalidReleaseError(`station ${id}: subordinate_offsets.datum.basis has a value that is not an object`);
                check(basis, {kind: "T", method: "T", uncertainty_m: "N", flags: "S"}, "subordinate_offsets.datum.basis.");
            }
        }
        for (const flag of objects(off, "qc_flags")) checkQcFlag(flag, "subordinate_offsets.");
    }
    for (const v of objects(doc, "validation")) check(v, VALIDATION_TYPES, "validation ");
    for (const cs of objects(doc, "constant_sets")) {
        const where = `set ${typeof cs["set_id"] === "string" ? cs["set_id"] : "?"}: `;
        check(cs, SET_TYPES, where);
        const fallback = obj(cs, "fallback");
        if (fallback) check(fallback, { reason: "T", basis: "T", otc_finding: "T", preferred_set_id: "T" }, `${where}fallback.`);
        if (fallback?.["reason"] === "historical_offsets" || objects(cs, "qc_flags").some(f => f["flag"] === "fallback:historical_offsets")) throw new InvalidReleaseError(`${where}historical_offsets belongs only to subordinate_offsets`);
        for (const [k, table] of [["record_span", SPAN_TYPES], ["datum", DATUM_TYPES], ["time_base", TIME_BASE_TYPES],
            ["provenance", PROVENANCE_TYPES]] as const) {
            const o = obj(cs, k);
            if (o) check(o, table, `${where}${k}.`);
        }
        const build = obj(obj(cs, "provenance"), "build");
        if (build) {
            check(build, { build_commit: "T", run_id: "T", tool_versions: "O" }, `${where}provenance.build.`);
            const versions = obj(build, "tool_versions");
            if (versions && !Object.values(versions).every(value => typeof value === "string")) {
                throw new InvalidReleaseError(`station ${id}: ${where}provenance.build.tool_versions has a value that is not a string`);
            }
        }
        const span = obj(cs, "record_span");
        for (const k of ["start", "end"]) checkedTime(span?.[k], `record_span.${k} of set ${typeof cs["set_id"] === "string" ? cs["set_id"] : "?"}`);
        const named = obj(obj(cs, "datum"), "named");
        if (named && !Object.values(named).every(finite)) throw new InvalidReleaseError(`station ${id}: ${where}datum.named has a value that is not a number`);
        const names = new Set<string>();
        for (const c of objects(cs, "constituents")) {
            check(c, CONSTITUENT_TYPES, `${where}constituents.`);
            const name = c["name"];
            if (typeof name !== "string") continue;   // a missing name is reported where the set is indexed
            if (names.has(name)) throw new InvalidReleaseError(`station ${id}: ${where}constituent ${name} appears twice`);
            names.add(name);
        }
        for (const x of objects(cs, "dropped_constituents")) check(x, DROPPED_TYPES, `${where}dropped_constituents.`);
        for (const flag of objects(cs, "qc_flags")) checkQcFlag(flag, where);
        const tb = obj(cs, "time_base");
        const corr = obj(tb, "correction");
        if (corr) check(corr, CORRECTION_TYPES, `${where}time_base.correction.`);
        for (const e of tb ? objects(tb, "evidence") : []) check(e, EVIDENCE_TYPES, `${where}time_base.evidence.`);
    }
}

/** @internal The original routing handle and validated retained native alternatives. */
export function subordinateOffsetModels(doc: JsonObject): Map<string, JsonObject> {
    const models = new Map<string, JsonObject>(), original = obj(doc, "subordinate_offsets");
    if (original) {
        checkHistoricalOffsets(original);
        const identity = subordinateOffsetId(str(doc, "station_id") ?? "", original);
        if (identity !== null) models.set(identity, original);
    }
    if (!Object.hasOwn(doc, "subordinate_offset_alternatives")) return models;
    const alternatives = doc["subordinate_offset_alternatives"], sid = str(doc, "station_id");
    if (!Array.isArray(alternatives) || alternatives.length === 0) throw new InvalidReleaseError(`${sid}: subordinate_offset_alternatives must be a nonempty array`);
    const setIds = new Set(objects(doc, "constant_sets").map(row => row["set_id"]));
    for (const wrapper of alternatives) {
        if (!isObject(wrapper) || Object.keys(wrapper).length !== 2 || !Object.hasOwn(wrapper, "offset_id") || !Object.hasOwn(wrapper, "offsets")) throw new InvalidReleaseError(`${sid}: offset alternative requires exactly offset_id and offsets`);
        const identity = wrapper["offset_id"], offsets = wrapper["offsets"];
        if (typeof identity !== "string" || identity.length === 0 || models.has(identity) || setIds.has(identity)) throw new InvalidReleaseError(`${sid}: offset alternative identity is empty or duplicated`);
        if (!isObject(offsets) || !str(offsets, "reference_station_id") || !["R", "A"].includes(str(offsets, "height_adjusted_type") ?? "") || Object.keys(offsets).some(key => key !== "datum" && !Object.hasOwn(OFFSET_TYPES, key))) throw new InvalidReleaseError(`${sid}: invalid offset alternative body`);
        checkShape({subordinate_offsets: offsets}, sid ?? "");
        models.set(identity, offsets);
    }
    return models;
}

function checkPredictionProfiles(doc: JsonObject, models: Map<string, JsonObject>): void {
    if (!Object.hasOwn(doc, "prediction_profiles")) return;
    const profiles = doc["prediction_profiles"];
    if (!isObject(profiles) || Object.keys(profiles).length !== 2 || !Object.hasOwn(profiles, "observed-best") || !Object.hasOwn(profiles, "official")) throw new InvalidReleaseError("invalid prediction_profiles");
    const setIds = new Set(objects(doc, "constant_sets").map(row => row["set_id"]));
    for (const [name, binding] of Object.entries(profiles)) {
        if (!isObject(binding) || Object.keys(binding).filter(key => key !== "selection_evidence").length !== 2 || !Object.hasOwn(binding, "selection_status") || Object.hasOwn(binding, "set_id") === Object.hasOwn(binding, "offset_id")) throw new InvalidReleaseError(`${name}: profile requires exactly one set_id or offset_id`);
        const key = Object.hasOwn(binding, "offset_id") ? "offset_id" : "set_id", identity = binding[key];
        if (typeof identity !== "string" || identity.length === 0 || !(key === "offset_id" ? models.has(identity) : setIds.has(identity))) throw new InvalidReleaseError(`${name}: ${key} does not resolve`);
        const status = binding["selection_status"], evidence = binding["selection_evidence"];
        if (status === "measured" ? Object.hasOwn(binding, "selection_evidence") && (typeof evidence !== "string" || evidence.length === 0) : status !== "unmeasured" || (Object.hasOwn(binding, "selection_evidence") && evidence !== null)) throw new InvalidReleaseError(`${name}: invalid selection status or evidence`);
        if (name === "observed-best" && key === "set_id" && identity !== doc["recommended_set_id"]) throw new InvalidReleaseError("observed-best set_id differs from recommended_set_id");
    }
}

function aliasMap(doc: JsonObject): Record<string, string[]> {
    // fromEntries defines own properties, so a system named __proto__ or constructor is kept as data; an assignment
    // out[system] = ... would set the prototype instead
    const a = obj(doc, "aliases");
    if (!a) return {};
    return Object.fromEntries(Object.entries(a).flatMap(([system, ids]): [string, string[]][] => {
        if (typeof ids === "string") return [[system, [ids]]];
        return Array.isArray(ids) ? [[system, ids.filter((x): x is string => typeof x === "string")]] : [];
    }));
}

/**
 * @internal Index one station document and check its references (a reference that does not
 * resolve is invalid_release at load). `kind` of a subordinate with offsets only is resolved later.
 */
export function indexDoc(doc: unknown, header: ReleaseHeader, offset: number, length: number,
    conventions: Set<string>, licences: Set<string>): IndexEntry {
    if (!isObject(doc)) throw new InvalidReleaseError("a station is not a JSON object");
    const id = doc["station_id"];
    // a line with no status (or null) is an active station, as in the stream index
    const status = doc["status"] ?? "active";
    if (typeof id !== "string" || typeof status !== "string") throw new InvalidReleaseError("a station has no station_id, or a status that is not a string");

    checkShape(doc, id);
    const sets = arr(doc, "constant_sets").filter(isObject);
    const recId = str(doc, "recommended_set_id");
    let rec: JsonObject | null = null;
    for (const cs of sets) {
        const conv = str(cs, "convention_id");
        const lic = str(cs, "licence_id");
        if (typeof cs["set_id"] !== "string") throw new InvalidReleaseError(`a constant set of ${id} has no set_id`);
        if (conv === null || !conventions.has(conv)) throw new InvalidReleaseError(`set ${String(cs["set_id"])}: convention_id ${JSON.stringify(conv)} does not resolve`);
        if (lic === null || !licences.has(lic)) throw new InvalidReleaseError(`set ${String(cs["set_id"])}: licence_id ${JSON.stringify(lic)} does not resolve`);
        if (cs["set_id"] === recId) rec = cs;
    }
    if (status === "active") {
        const lat = doc["lat"], lon = doc["lon"];
        if (!finite(lat) || !finite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180) {
            throw new InvalidReleaseError(`station ${id}: lat and lon must be numbers in range`);
        }
        if (recId !== null && rec === null) throw new InvalidReleaseError(`station ${id}: recommended_set_id ${recId} does not resolve`);
    }
    const off = obj(doc, "subordinate_offsets");
    const offLic = off ? str(off, "licence_id") : null;
    if (offLic !== null && !licences.has(offLic)) throw new InvalidReleaseError(`station ${id}: subordinate_offsets.licence_id ${offLic} does not resolve`);
    for (const wrapper of objects(doc, "subordinate_offset_alternatives")) {
        const licence = str(obj(wrapper, "offsets"), "licence_id");
        if (licence !== null && !licences.has(licence)) throw new InvalidReleaseError(`station ${id}: offset alternative licence_id ${licence} does not resolve`);
    }
    for (const source of objects(doc, "source_records")) {
        for (const key of ["licence_id", "upstream_licence_id"]) {
            const lid = str(source, key);
            if (lid !== null && !licences.has(lid)) throw new InvalidReleaseError(`source record of ${id}: ${key} does not resolve`);
        }
    }
    const kind = rec ? kindOfQuantity(str(rec, "quantity")) : null;
    const name = str(doc, "name");
    return entryFromStored({
        offset, length, station_id: id, status,
        name, name_folded: name === null ? null : foldName(name),
        country: str(doc, "country"), type: str(doc, "type"), lat: num(doc, "lat"), lon: num(doc, "lon"), kind,
        aliases: aliasMap(doc),
        reference_station_id: off ? str(off, "reference_station_id") : null,
        offsets_licence_id: offLic,
        subordinate_offsets: off, current_offsets: objects(doc, "current_offsets"),
        ...(Object.hasOwn(doc, "subordinate_offset_alternatives") ? {subordinate_offset_alternatives: objects(doc, "subordinate_offset_alternatives").map(wrapper => ({
            offset_id: str(wrapper, "offset_id") ?? "", offsets: obj(wrapper, "offsets") ?? {},
        }))} : {}),
        ...(Object.hasOwn(doc, "prediction_profiles") ? {prediction_profiles: obj(doc, "prediction_profiles") ?? {}} : {}),
        recommended_set_id: recId,
        sets: sets.map((cs) => ({
            set_id: str(cs, "set_id"), source: str(cs, "source"), source_type: str(cs, "source_type"), quantity: str(cs, "quantity"),
            qc_status: str(cs, "qc_status"), convention_id: str(cs, "convention_id"), licence_id: str(cs, "licence_id"),
            fallback: obj(cs, "fallback"), current_bins: objects(cs, "current_bins").map((b) => num(b, "bin")).filter((v): v is number => v !== null),
            constituents: arr(cs, "constituents").filter(isObject).map((c) => str(c, "name")).filter((x): x is string => x !== null),
        })),
    });
}

/**
 * @internal The keys of an index entry that a line read through the index must give as they are: the
 * represented station fields, the references and the sets.
 */
export function lineView(s: StoredEntry, legacyOffsets = false, presence?: IndexPresence, doc?: JsonObject): string {
    const sets = Array.isArray(s.sets) ? s.sets : [];
    if (presence) {
        const rawSets = doc ? objects(doc, "constant_sets") : [];
        const projectedSets = sets.map((cs, i) => {
            const raw = doc ? rawSets.find(raw => raw["set_id"] === cs.set_id) : cs as unknown as JsonObject;
            return [...SET_KEYS.map(k => cs[k]), cs.constituents,
                ...(presence.baseFallback ? [] : [presence.fallback[i] ? cs.fallback : cs.fallback === null ? null : "missing-fallback-mismatch"]),
                ...(presence.bins ? [cs.current_bins] : []),
                ...(presence.privateSets ? PRIVATE_SET_KEYS.map(k => canonicalJson(raw?.[k] ?? null) ?? "null") : [])];
        });
        const offsetKeys = presence.offsets === "projected" ? CURRENT_BASE_KEYS : [...CURRENT_BASE_KEYS, ...CURRENT_ADJUSTMENTS];
        const offsets = s.current_offsets.map((row, i) => (presence.offsetFields[i] ?? offsetKeys).map(k =>
            offsetKeys.some(known => known === k) ? row[k] ?? null : [Object.hasOwn(row, k), row[k] ?? null]));
        return canonicalJson([s.station_id, s.status, s.name, s.name_folded, s.country, s.type, s.lat, s.lon, s.aliases,
            s.recommended_set_id, s.reference_station_id, s.offsets_licence_id,
            projectedSets, ...(presence.own === "base" ? [] : [presence.own === "sparse" && s.subordinate_offsets !== null
                ? "missing-own-offset-mismatch" : s.subordinate_offsets]), offsets,
            ...(presence.retained ?? []).map(key => (doc ?? s as unknown as JsonObject)[key] ?? null)]) ?? "null";
    }
    return canonicalJson([s.station_id, s.status, s.name, s.name_folded, s.country, s.type, s.lat, s.lon, s.aliases,
        s.recommended_set_id, s.reference_station_id, s.offsets_licence_id,
        sets.map((cs) => [...SET_KEYS.map((k) => cs[k]), cs.constituents, cs.fallback, cs.current_bins]),
        ...(legacyOffsets ? [] : [s.subordinate_offsets]), s.current_offsets, s.subordinate_offset_alternatives ?? null, s.prediction_profiles ?? null]) ?? "null";
}

/** @internal The in-memory entry of a stored index entry. */
export function entryFromStored(s: StoredEntry): IndexEntry {
    const rec = s.recommended_set_id === null ? undefined : s.sets.find((cs) => cs.set_id === s.recommended_set_id);
    const names = new Set<string>();
    for (const cs of s.sets) for (const c of cs.constituents) names.add(c);
    const usable = s.sets.filter((cs) => cs.qc_status !== null && WITH_CONSTANTS.has(cs.qc_status));
    return {
        stored: s, offset: s.offset, length: s.length, station_id: s.station_id, status: s.status,
        name: s.name ?? "", name_folded: s.name_folded ?? "",
        country: s.country, type: s.type, kind: s.kind, lat: s.lat, lon: s.lon,
        aliases: s.aliases,
        reference_station_id: s.type === "subordinate" ? s.reference_station_id : null,
        recommended_set_id: rec ? s.recommended_set_id : null,
        recommended_source_type: rec ? rec.source_type : null,
        recommended_licence_id: rec ? rec.licence_id : null,
        offsets_licence_id: s.offsets_licence_id,
        usable_sources: [...new Set(usable.map((cs) => cs.source).filter((x): x is string => x !== null))],
        set_sources: usable.map((cs) => cs.source).filter((x): x is string => x !== null),
        set_qc_statuses: s.sets.map((cs) => en(cs.qc_status, QC_STATUSES)).filter((x): x is QcStatus | Other => x !== null),
        constituent_names: [...names].sort(cmp),
    };
}

/** @internal The index-v1.json document for these entries (kinds resolved). */
export function storedIndex(entries: IndexEntry[], datestamp: string, jsonlSha256: string, jsonlSize: number, by: string): JsonObject {
    return {
        discovery_index_version: 1, index_version: 1, datestamp, jsonl: `OTC_${datestamp}.jsonl`, jsonl_sha256: jsonlSha256, jsonl_size: jsonlSize, by,
        stations: entries.map((e) => ({ ...e.stored, kind: e.kind,
            current_offsets: e.stored.current_offsets.map(row => Object.fromEntries(CURRENT_BASE_KEYS.map(k => [k, row[k] ?? null]))),
        })) as unknown as Json[],
    };
}

/**
 * @internal The entries of a fresh index-v1.json, or null when it is stale or cannot be used.
 * Fresh: index_version 1, this release's .jsonl by name, SHA-256 and size, every entry well formed, every entry in
 * bounds (length > 0, offset + length <= jsonl_size, no two entries overlapping), and every reference resolving
 * exactly as a pass over the lines would check it (indexDoc). The derived values (name_folded, kind) must be the
 * ones this SDK computes, so an index another writer got wrong is rebuilt, not trusted.
 */
export function usableIndex(v: unknown, datestamp: string, jsonlSha256: string | null, jsonlSize: number | null,
    conventions: Set<string>, licences: Set<string>): IndexEntry[] | null {
    if (!isObject(v) || Object.hasOwn(v, "discovery_index_version") && v["discovery_index_version"] !== 1 || v["index_version"] !== 1 || v["datestamp"] !== datestamp || v["jsonl"] !== `OTC_${datestamp}.jsonl`) return null;
    if (jsonlSha256 === null || v["jsonl_sha256"] !== jsonlSha256 || jsonlSize === null || v["jsonl_size"] !== jsonlSize) return null;
    const stations = v["stations"];
    if (!Array.isArray(stations)) return null;
    // A complete older discovery index lacks this payload everywhere. A partial deletion from an expanded
    // index remains stale, so its full validation cannot be downgraded entry by entry.
    let legacyOffsets = true, privateSets = false, missingPrivateSets = false, bins = false, missingBins = false, baseFallback = true;
    // Inspect one row at a time. The authenticated BGZF index supplies bounded lazy rows, so retaining a
    // flattened second graph of every set would defeat its bounded bootstrap admission.
    for (const entry of stations) {
        if (!isObject(entry) || !Array.isArray(entry['sets'])) return null;
        if (Object.hasOwn(entry, 'subordinate_offsets')) legacyOffsets = false;
        for (const cs of entry['sets']) {
            if (!isObject(cs)) return null;
            if (PRIVATE_SET_KEYS.some(k => Object.hasOwn(cs, k))) privateSets = true;
            if (!PRIVATE_SET_KEYS.every(k => Object.hasOwn(cs, k))) missingPrivateSets = true;
            if (Object.hasOwn(cs, 'current_bins')) bins = true; else missingBins = true;
            if (Object.hasOwn(cs, 'fallback')) baseFallback = false;
        }
    }
    if (privateSets && missingPrivateSets || bins && missingBins) return null;
    let currentProfile: "full" | "projected" | null = null;
    const strOrNull = (x: unknown) => x === null || typeof x === "string";
    const numOrNull = (x: unknown) => x === null || (typeof x === "number" && Number.isFinite(x));
    const isInt = (x: unknown): x is number => typeof x === "number" && Number.isInteger(x) && x >= 0;
    const out: IndexEntry[] = [];
    let start = 0; // the least offset the next entry may have: after the line before it and its line end
    for (const entry of stations) {
        if (!isObject(entry)) return null;
        const e: JsonObject = {
            ...entry,
            subordinate_offsets: Object.hasOwn(entry, "subordinate_offsets") ? entry["subordinate_offsets"] : null,
            current_offsets: Object.hasOwn(entry, "current_offsets") ? entry["current_offsets"] : [],
        };
        if (!isObject(e) || !isInt(e["offset"]) || !isInt(e["length"]) || typeof e["station_id"] !== "string" || typeof e["status"] !== "string") return null;
        const offset = e["offset"];
        const length = e["length"];
        if (length <= 0 || offset + length > jsonlSize || offset < start) return null;
        start = offset + length + 1;
        if (!ENTRY_STR.every((k) => k in e && strOrNull(e[k])) || !("lat" in e) || !("lon" in e) || !numOrNull(e["lat"]) || !numOrNull(e["lon"])) return null;
        const name = e["name"];
        if (e["name_folded"] !== (typeof name === "string" ? foldName(name) : null)) return null;
        const aliases = e["aliases"];
        if (!isObject(aliases) || !Object.values(aliases).every((ids) => Array.isArray(ids) && ids.every((x) => typeof x === "string"))) return null;
        if (!Object.hasOwn(e, "subordinate_offsets") || !(e["subordinate_offsets"] === null || isObject(e["subordinate_offsets"]))) return null;
        if (!Array.isArray(e["current_offsets"]) || !e["current_offsets"].every(isObject)) return null;
        try { if (isObject(e["subordinate_offsets"])) checkShape({ subordinate_offsets: e["subordinate_offsets"] }, e["station_id"]); } catch { return null; }
        for (const off of e["current_offsets"]) {
            if (!CURRENT_BASE_KEYS.every(k => Object.hasOwn(off, k)) || ![off["bin"], off["reference_bin"]].every(n => typeof n === "number" && Number.isSafeInteger(n) && n > 0)
                || typeof off["reference_station_id"] !== "string" || typeof off["licence_id"] !== "string" || !licences.has(off["licence_id"])) return null;
            const adjustments = CURRENT_ADJUSTMENTS.filter(k => Object.hasOwn(off, k));
            if (adjustments.length !== 0 && adjustments.length !== CURRENT_ADJUSTMENTS.length
                || !adjustments.every(k => off[k] === null || typeof off[k] === "number" && Number.isFinite(off[k]))) return null;
            const profile = adjustments.length === 0 ? "projected" : "full";
            if (currentProfile !== null && currentProfile !== profile) return null;
            currentProfile = profile;
        }
        const sets = e["sets"];
        if (!Array.isArray(sets) || !sets.every(isObject)) return null;
        for (const cs of sets) {
            if (!isObject(cs) || !SET_KEYS.every((k) => k in cs && strOrNull(cs[k]))) return null;
            if (Object.hasOwn(cs, "fallback") && !(cs["fallback"] === null || isObject(cs["fallback"]))) return null;
            if (isObject(cs["fallback"])) {
                try { checkShape({ constant_sets: [{ fallback: cs["fallback"] }] }, e["station_id"]); } catch { return null; }
            }
            if (bins && (!Array.isArray(cs["current_bins"]) || !cs["current_bins"].every((v) => typeof v === "number" && Number.isSafeInteger(v) && v > 0))) return null;
            if (privateSets) {
                if (!strOrNull(cs["source_record_id"]) || !strOrNull(cs["source_version"]) || !(cs["datum"] === null || isObject(cs["datum"]))) return null;
                try { checkShape({ constant_sets: [Object.fromEntries(PRIVATE_SET_KEYS.map(k => [k, cs[k]]))] }, e["station_id"]); } catch { return null; }
            }
            const cons = cs["constituents"];
            if (!Array.isArray(cons) || !cons.every((x) => typeof x === "string")) return null;
            // the same checks as indexDoc, for every status
            if (typeof cs["set_id"] !== "string" || !conventions.has(cs["convention_id"] as string) || !licences.has(cs["licence_id"] as string)) return null;
        }
        if (e["offsets_licence_id"] !== null && !licences.has(e["offsets_licence_id"] as string)) return null;
        if (e["status"] === "active") {
            if (e["recommended_set_id"] !== null && !sets.some((cs) => isObject(cs) && cs["set_id"] === e["recommended_set_id"])) return null;
            if (e["lat"] === null || e["lon"] === null) return null;
        }
        const own = isObject(e["subordinate_offsets"]) ? e["subordinate_offsets"] : null;
        try {
            const shape: Record<string, Json> = {station_id: e["station_id"], recommended_set_id: e["recommended_set_id"], subordinate_offsets: own, constant_sets: sets};
            for (const key of ["subordinate_offset_alternatives", "prediction_profiles"]) if (Object.hasOwn(e, key)) shape[key] = e[key];
            checkPredictionProfiles(shape, subordinateOffsetModels(shape));
            for (const wrapper of objects(shape, "subordinate_offset_alternatives")) {
                const licence = str(obj(wrapper, "offsets"), "licence_id");
                if (licence !== null && !licences.has(licence)) return null;
            }
        } catch (error) { if (error instanceof InvalidReleaseError) return null; throw error; }
        if (!legacyOffsets && isObject(entry) && !Object.hasOwn(entry, "subordinate_offsets")
            && (e["reference_station_id"] !== null || e["offsets_licence_id"] !== null)) return null;
        if (!legacyOffsets && (e["reference_station_id"] !== str(own,"reference_station_id") || e["offsets_licence_id"] !== str(own,"licence_id"))) return null;
        const stored = { ...e, sets: sets.map(cs => ({ ...cs as JsonObject,
            fallback: Object.hasOwn(cs, "fallback") ? (cs as JsonObject)["fallback"] : null,
            current_bins: bins ? (cs as JsonObject)["current_bins"] : [],
        })) } as unknown as StoredEntry;
        const rec = stored.recommended_set_id === null ? undefined : stored.sets.find((cs) => cs.set_id === stored.recommended_set_id);
        // kind is derived, not trusted: from the recommended set here, and from the reference station below
        const indexed = entryFromStored({ ...stored, kind: rec ? kindOfQuantity(rec.quantity) : null });
        if (legacyOffsets) indexed.legacyOffsets = true;
        indexed.indexPresence = Object.freeze({ own: legacyOffsets ? "base" : isObject(entry) && Object.hasOwn(entry, "subordinate_offsets") ? "full" : "sparse",
            offsets: isObject(entry) && Object.hasOwn(entry, "current_offsets") ? currentProfile ?? "full" : "sparse",
            offsetFields: Object.freeze(e["current_offsets"].map(row => Object.freeze(Object.keys(row).sort()))),
            privateSets, bins, baseFallback, fallback: Object.freeze(sets.map(cs => Object.hasOwn(cs, "fallback"))),
            retained: Object.freeze(["subordinate_offset_alternatives", "prediction_profiles"].filter(key => Object.hasOwn(entry, key))) });
        out.push(indexed);
    }
    checkLinks(out);
    resolveKinds(out);
    const activeIds = new Set(out.filter(e => e.status === "active").map(e => e.station_id));
    if (out.some(e => e.stored.current_offsets.some(off => !activeIds.has(String(off["reference_station_id"]))))) return null;
    const given = stations as unknown as StoredEntry[];
    if (out.some((x, i) => x.status === "active" && x.kind !== (given[i]?.kind ?? null))) return null;
    return out;
}

/** @internal The station kind of a recommended set's quantity. */
export function kindOfQuantity(q: string | null): string | null {
    return q === "water_level" ? "tide" : q === "current" ? "current" : "other";
}

/**
 * @internal The links between stations, checked at load in every path: a station_id appears once
 * across the active stations and the tombstones; a (system, alias id) pair once; a set_id once among the active
 * stations' sets; and an active subordinate's reference_station_id names an active station. Throws invalid_release.
 */
export function checkLinks(entries: readonly IndexEntry[]): void {
    const ids = new Set<string>();
    const active = new Set<string>();
    for (const e of entries) {
        if (ids.has(e.station_id)) throw new InvalidReleaseError(`station_id ${e.station_id} appears twice`);
        ids.add(e.station_id);
        if (e.status === "active") active.add(e.station_id);
    }
    const aliases = new Set<string>();
    const sets = new Set<string>();
    for (const e of entries) {
        if (e.status !== "active") continue;
        for (const [system, list] of Object.entries(e.aliases)) {
            for (const id of list) {
                const k = JSON.stringify([system, id]);
                if (aliases.has(k)) throw new InvalidReleaseError(`the ${system} alias ${id} appears twice (at ${e.station_id})`);
                aliases.add(k);
            }
        }
        for (const cs of e.stored.sets) {
            const id = cs.set_id ?? "";
            if (sets.has(id)) throw new InvalidReleaseError(`set_id ${id} appears twice`);
            sets.add(id);
        }
        const ref = e.stored.reference_station_id;
        if (ref !== null && !active.has(ref)) throw new InvalidReleaseError(`station ${e.station_id}: reference_station_id ${ref} does not resolve`);
        for (const wrapper of e.stored.subordinate_offset_alternatives ?? []) {
            const reference = str(wrapper.offsets, "reference_station_id");
            if (reference !== null && !active.has(reference)) throw new InvalidReleaseError(`station ${e.station_id}: reference_station_id ${reference} does not resolve`);
        }
    }
}

/** @internal Resolve the kind of subordinate stations with offsets only (from their reference station). */
export function resolveKinds(entries: IndexEntry[]): void {
    const byId = new Map(entries.filter((e) => e.status === "active").map((e) => [e.station_id, e]));
    const kindOf = (e: IndexEntry, seen: Set<string>): string | null => {
        if (e.kind !== null) return e.kind;
        if (e.type === "subordinate" && e.reference_station_id && !seen.has(e.station_id)) {
            const ref = byId.get(e.reference_station_id);
            if (ref) {
                seen.add(e.station_id);
                return kindOf(ref, seen);
            }
        }
        return null;
    };
    for (const e of entries) if (e.status === "active" && e.kind === null) e.kind = kindOf(e, new Set());
}

// ------------------------------------------------------------------------------------------ objects

/** @internal */
export function constituentOf(c: JsonObject): Constituent {
    return Object.freeze({
        name: str(c, "name") ?? "", source_name: str(c, "source_name"), doodson: str(c, "doodson"),
        speed_deg_per_hour: num(c, "speed_deg_per_hour"), amplitude_m: num(c, "amplitude_m"), phase_deg: num(c, "phase_deg"),
        amp_uncertainty_m: num(c, "amp_uncertainty_m"), phase_uncertainty_deg: num(c, "phase_uncertainty_deg"),
        kept_reason: str(c, "kept_reason"), raw: c,
    });
}

/** @internal */
export function timeBaseOf(t: JsonObject): TimeBase {
    const corr = obj(t, "correction");
    return Object.freeze({
        code: en(t["code"], ["verified", "corrected", "unverified", "disputed"] as const),
        reason: str(t, "reason"), declared: str(t, "declared"), published: str(t, "published"),
        correction: corr === null ? null : Object.freeze({ from: str(corr, "from"), to: str(corr, "to") }),
        months_dropped: Object.freeze(arr(t, "months_dropped").filter((m): m is string => typeof m === "string")),
        decided_in: str(t, "decided_in"), decided_build_commit: str(t, "decided_build_commit"),
        evidence: Object.freeze(arr(t, "evidence").filter(isObject).map((e): TimeBaseEvidence => Object.freeze({
            comparator_kind: str(e, "comparator_kind"), comparator_id: str(e, "comparator_id"),
            distance_km: num(e, "distance_km"), lag_min: num(e, "lag_min"), detail: str(e, "detail"),
        }))),
    });
}

/** @internal */
export function buildOf(b: JsonObject): ProvenanceBuild {
    const tv = obj(b, "tool_versions");
    return Object.freeze({
        build_commit: str(b, "build_commit"), built_at: time(b["built_at"]), fetched_at: time(b["fetched_at"]),
        run_id: str(b, "run_id"), tool_versions: tv,
    });
}

function qcValues(v: Json | undefined): Readonly<Record<string, number | null>> | null {
    if (!isObject(v)) return null;
    return Object.freeze(Object.fromEntries(Object.entries(v)
        .filter((e): e is [string, number | null] => e[1] === null || typeof e[1] === "number")));
}

/** @internal */
export function validationOf(v: JsonObject): Validation {
    const p = obj(v, "previous_release");
    return Object.freeze({
        set_id: str(v, "set_id"), reference_source: str(v, "reference_source"), reference_station: str(v, "reference_station"),
        reference_distance_km: num(v, "reference_distance_km"), window: str(v, "window"),
        time_mae_min: num(v, "time_mae_min"), time_p95_min: num(v, "time_p95_min"), time_bias_min: num(v, "time_bias_min"),
        height_mae_m: num(v, "height_mae_m"), range_error_m: num(v, "range_error_m"),
        missed_events: num(v, "missed_events"), extra_events: num(v, "extra_events"),
        previous_release: p === null ? null : Object.freeze({
            time_mae_min: num(p, "time_mae_min"), time_p95_min: num(p, "time_p95_min"), time_bias_min: num(p, "time_bias_min"),
            height_mae_m: num(p, "height_mae_m"), range_error_m: num(p, "range_error_m"),
            missed_events: num(p, "missed_events"), extra_events: num(p, "extra_events"),
        }),
    });
}

/** The constants from one source record. */
export class ConstantSet {
    readonly set_id: string;
    readonly source: string;
    readonly source_type: SourceType | Other | null;
    readonly quantity: Quantity | Other | null;
    readonly source_record_id: string | null;
    readonly source_version: string | null;
    readonly record_span: RecordSpan | null;
    readonly datum: Datum | null;
    readonly fallback: Fallback | null;
    readonly qc_status: QcStatus | Other | null;
    readonly qc_flags: readonly QcFlag[];
    readonly dropped_constituents: readonly DroppedConstituent[];
    /** The time-base annotation of the record, or null. */
    readonly time_base: TimeBase | null;
    readonly raw: JsonObject;
    readonly #recommended: boolean;
    readonly #convention: Convention;
    readonly #licence: Licence;
    readonly #validation: readonly Validation[];
    #constituents: readonly Constituent[] | null = null;
    #provenance: Provenance | null = null;

    /** @internal */
    constructor(raw: JsonObject, recommended: boolean, convention: Convention, licence: Licence, validation: readonly Validation[]) {
        this.raw = raw;
        this.set_id = str(raw, "set_id") ?? "";
        this.source = str(raw, "source") ?? "";
        this.source_type = en(raw["source_type"], ["official", "gauge", "model"] as const);
        this.quantity = en(raw["quantity"], ["water_level", "current"] as const);
        this.source_record_id = str(raw, "source_record_id");
        this.source_version = str(raw, "source_version");
        const span = obj(raw, "record_span");
        this.record_span = span === null ? null : recordSpanOf(span, this.set_id);
        const datum = obj(raw, "datum");
        this.datum = datum === null ? null : datumOf(datum);
        this.fallback = fallbackOf(obj(raw, "fallback"));
        this.qc_status = en(raw["qc_status"], QC_STATUSES);
        this.qc_flags = Object.freeze(arr(raw, "qc_flags").filter(isObject).map((f): QcFlag => Object.freeze({
            flag: en(f["flag"], ["time_base", "broken_record", "microtidal", "non_tidal_signal", "short_record",
                "sibling_disagreement", "carried_over", "fallback:time_base_disputed", "fallback:time_base_unresolved", "fallback:refused_fit", "fallback:short_record_uncalibrated", "fallback:short_record_long_period", "fallback:published_full_list", "fallback:reliability_withheld", "fallback:licence_reading", "fallback:datum_gate_failed", "fallback:not_in_otc_input", "fallback:historical_offsets"] as const),
            reason: str(f, "reason"), values: qcValues(f["values"]),
        })));
        this.dropped_constituents = Object.freeze(arr(raw, "dropped_constituents").filter(isObject).map(droppedConstituentOf));
        const tb = obj(raw, "time_base");
        this.time_base = tb === null ? null : timeBaseOf(tb);
        this.#recommended = recommended;
        this.#convention = convention;
        this.#licence = licence;
        this.#validation = validation;
        Object.freeze(this);
    }

    /** True for the station's recommended set. */
    get isRecommended(): boolean {
        return this.#recommended;
    }

    get convention(): Convention {
        return this.#convention;
    }

    get licence(): Licence {
        return this.#licence;
    }

    get provenance(): Provenance {
        if (this.#provenance === null) {
            const p = obj(this.raw, "provenance") ?? Object.freeze({});
            this.#provenance = provenanceOf(p);
        }
        return this.#provenance;
    }

    /** The station's validation rows for this set, ordered by window. */
    get validation(): readonly Validation[] {
        return this.#validation;
    }

    /** The constituents that the fit kept, in file order. */
    get constituents(): readonly Constituent[] {
        if (this.#constituents === null) {
            this.#constituents = Object.freeze(arr(this.raw, "constituents").filter(isObject).map(constituentOf));
        }
        return this.#constituents;
    }

    /** One constituent by its OTC canonical name (case-sensitive), or null. */
    constituent(name: string): Constituent | null {
        return this.constituents.find((c) => c.name === name) ?? null;
    }
}

const releaseOrigins = new WeakMap<Release, symbol>();
const stationPredictionRecommendations = new WeakMap<Station, ConstantSet | null>();

function originOf(release: Release): symbol {
    let token = releaseOrigins.get(release);
    if (!token) { token = Symbol('producing Release'); releaseOrigins.set(release, token); }
    return token;
}

/** An active station. */
export class Station {
    readonly source_records: readonly SourceRecord[];
    readonly recommended_is_fallback: boolean | null;
    readonly station_id: string;
    readonly name: string;
    readonly country: string | null;
    readonly lat: number;
    readonly lon: number;
    readonly type: StationType | Other | null;
    readonly kind: Kind | Other | null;
    readonly timezone: string | null;
    /** `{system: [ids]}`; single ids in the file become one-item lists. */
    readonly aliases: Readonly<Record<string, readonly string[]>>;
    readonly status: StationStatus | Other;
    readonly raw: JsonObject;
    readonly #sets: readonly ConstantSet[];
    readonly #recommended: ConstantSet | null;
    readonly #validation: readonly Validation[];
    readonly #offsets: SubordinateOffsets | null;
    readonly subordinateOffsetAlternatives: readonly SubordinateOffsets[];
    /**
     * The id that was asked for when a lookup followed tombstone `merged_into` links to this station;
     * null for a direct lookup.
     */
    readonly redirected_from: string | null;
    readonly #origin: symbol;

    /** @internal */
    constructor(raw: JsonObject, entry: IndexEntry, release: Release, redirectedFrom: string | null = null) {
        this.raw = raw;
        this.redirected_from = redirectedFrom;
        this.#origin = originOf(release);
        this.recommended_is_fallback = typeof raw["recommended_is_fallback"] === "boolean" ? raw["recommended_is_fallback"] : null;
        this.source_records = Object.freeze(objects(raw, "source_records").map((r) => sourceRecordOf(r, release)));
        this.station_id = entry.station_id;
        this.name = str(raw, "name") ?? "";
        this.country = str(raw, "country");
        this.lat = entry.lat ?? NaN;
        this.lon = entry.lon ?? NaN;
        this.type = en(raw["type"], ["reference", "subordinate"] as const);
        this.kind = entry.kind === null ? null : en(entry.kind, ["tide", "current"] as const);
        this.timezone = str(raw, "timezone");
        this.aliases = Object.freeze(Object.fromEntries(Object.entries(entry.aliases).map(([k, v]) => [k, Object.freeze([...v])])));
        this.status = en(entry.status, ["active", "removed"] as const) ?? "other";   // "active" for a line with no status
        this.#validation = Object.freeze(arr(raw, "validation").filter(isObject).map(validationOf));
        const recId = release._recommendedId(entry, true);
        const predictionRecId = release._recommendedId(entry);
        this.#sets = Object.freeze(arr(raw, "constant_sets").filter(isObject).map((cs) => {
            const setId = str(cs, "set_id");
            const rows = this.#validation.filter((v) => v.set_id === setId)
                .map((v, i) => [v, i] as const)
                .sort((a, b) => cmp(a[0].window ?? "", b[0].window ?? "") || a[1] - b[1]).map((x) => x[0]);
            const conv = release.convention(str(cs, "convention_id") ?? "");
            const lic = release.licence(str(cs, "licence_id") ?? "");
            // load checked both links (indexDoc); a miss here is a broken release, not a null to hide
            if (!conv || !lic) throw new InvalidReleaseError(`set ${String(setId)} of ${entry.station_id}: a convention or licence does not resolve`);
            return new ConstantSet(cs, recId !== null && setId === recId, conv, lic, Object.freeze(rows));
        }));
        this.#recommended = this.#sets.find((s) => s.isRecommended) ?? null;
        if (predictionRecId !== recId) {
            stationPredictionRecommendations.set(this, predictionRecId === null ? null : this.constantSet(predictionRecId));
        }
        const off = obj(raw, "subordinate_offsets");
        this.#offsets = off === null ? null : subordinateOffsetsOf(off, entry.station_id);
        this.subordinateOffsetAlternatives = Object.freeze(objects(raw, "subordinate_offset_alternatives").map(wrapper =>
            Object.freeze({...subordinateOffsetsOf(obj(wrapper, "offsets") ?? {}), offset_id: str(wrapper, "offset_id")})));
        Object.freeze(this);
    }

    /** @internal True if this station was read from release `r`. */
    _from(r: Release): boolean {
        return this.#origin === originOf(r);
    }

    get isReference(): boolean {
        return this.type === "reference";
    }

    get isSubordinate(): boolean {
        return this.type === "subordinate";
    }

    get isTide(): boolean {
        return this.kind === "tide";
    }

    get isCurrent(): boolean {
        return this.kind === "current";
    }

    /** The recommended constant set, or null (a subordinate station with offsets only). */
    get recommendedSet(): ConstantSet | null {
        return this.#recommended;
    }

    /**
     * The recommended set first, then the others by set_id. Sets with qc_status no_constants (no fitted
     * constants) are left out unless includeNoConstants is true.
     */
    constantSets(options: ConstantSetsOptions = {}): readonly ConstantSet[] {
        const inc = validateConstantSetsOptions(options);
        const sets = this.#sets.filter((s) => inc || s.qc_status !== "no_constants");
        const rec = sets.filter((s) => s.isRecommended);
        const rest = sets.filter((s) => !s.isRecommended).sort((a, b) => cmp(a.set_id, b.set_id));
        return Object.freeze([...rec, ...rest]);
    }

    /** One constant set by its id, or null. */
    constantSet(setId: string): ConstantSet | null {
        return this.#sets.find((s) => s.set_id === setId) ?? null;
    }

    /** The offsets of a subordinate station, or null. */
    get subordinateOffsets(): SubordinateOffsets | null {
        return this.#offsets;
    }

    /** Every validation row of the station, in file order. */
    get validation(): readonly Validation[] {
        return this.#validation;
    }
}

/** Order by Unicode code point (as Python, Ruby and C compare), not by UTF-16 code unit. */
function cmp(a: string, b: string): number {
    if (a === b) return 0;
    const n = Math.min(a.length, b.length);
    for (let i = 0; i < n; i++) {
        const x = a.codePointAt(i) as number;
        const y = b.codePointAt(i) as number;
        if (x !== y) return x < y ? -1 : 1;
        if (x > 0xffff) i++;
    }
    return a.length < b.length ? -1 : a.length > b.length ? 1 : 0;
}

/** @internal */
export { cmp as compareCodePoints };

function haversine(lat1: number, lon1: number, lat2: number, lon2: number): number {
    const p1 = lat1 * DEG;
    const p2 = lat2 * DEG;
    const dp = p2 - p1;
    const dl = (lon2 - lon1) * DEG;
    const a = Math.sin(dp / 2) ** 2 + Math.cos(p1) * Math.cos(p2) * Math.sin(dl / 2) ** 2;
    return 2 * EARTH_R_KM * Math.asin(Math.min(1, Math.sqrt(a)));
}

/** @internal */
export function checkNumber(v: unknown, what: string, lo: number, hi: number): number {
    if (typeof v !== "number" || !Number.isFinite(v) || v < lo || v > hi) {
        throw new InvalidArgumentError(`${what} must be a number from ${lo} to ${hi}; got ${JSON.stringify(v)}`);
    }
    return v;
}

/** `limit` is an integer of 1 or more, or absent / null for no limit. */
/** @internal */
export function checkLimit(v: unknown): number | null {
    if (v === undefined || v === null) return null;
    if (typeof v !== "number" || !Number.isInteger(v) || v < 1) throw new InvalidArgumentError(`limit must be an integer of 1 or more, or null; got ${JSON.stringify(v)}`);
    return v;
}

interface CheckedFilters {
    country: string | null;
    type: string | null;
    kind: string | null;
    source: string | null;
    sourceType: string | null;
    includeFlagged: boolean;
    includeFallback: boolean;
}

/** @internal */
export function checkFilters(f: StationFilters | undefined | null): CheckedFilters {
    if (f !== undefined && f !== null && typeof f !== "object") throw new InvalidArgumentError("filters must be an object");
    const out: CheckedFilters = { country: null, type: null, kind: null, source: null, sourceType: null, includeFlagged: false, includeFallback: false };
    for (const k of ["country", "type", "kind", "source", "sourceType"] as const) {
        const v: unknown = f ? f[k] : undefined;
        if (v === undefined || v === null) continue;
        if (typeof v !== "string") throw new InvalidArgumentError(`filter ${k} must be a string; got ${JSON.stringify(v)}`);
        out[k] = v;
    }
    for (const k of ["includeFlagged", "includeFallback"] as const) {
        const v = f?.[k];
        if (v !== undefined && typeof v !== "boolean") throw new InvalidArgumentError(`${k} must be a boolean`);
        out[k] = v ?? false;
    }
    return out;
}

const STATION_TYPE_VALUES = ["reference", "subordinate"] as const;
const KINDS = ["tide", "current"] as const;
const SOURCE_TYPES = ["official", "gauge", "model"] as const;
const QUANTITIES = ["water_level", "current"] as const;

function occurrences(text: string, sub: string): number[] {
    const out: number[] = [];
    let i = text.indexOf(sub);
    while (i !== -1) {
        out.push(i);
        i = text.indexOf(sub, i + 1);
    }
    return out;
}

function countBy(values: Iterable<string | null>): Record<string, number> {
    // a Map: a value such as constructor or __proto__ is counted like any other, never read from Object.prototype
    const out = new Map<string, number>();
    for (const v of values) if (v !== null) out.set(v, (out.get(v) ?? 0) + 1);
    return Object.freeze(Object.fromEntries([...out].sort((a, b) => cmp(a[0], b[0]))));
}

/** The source of every subordinate_offsets in format 1.0. */
const OFFSETS_SOURCE = "noaa";

const LRU_SIZE = 256;
/** The most tombstone merged_into links a station lookup follows; a longer chain is invalid_release. */
const MAX_REDIRECT_HOPS = 8;
// The reference links a walk follows.
const MAX_LINKS = 16;

const PREPARED_RELEASE = Symbol('private prepared Release fields');
const OWNER_ARGUMENTS = Symbol('private authentic ownership prerequisites');
const PUBLIC_STATION_ID = Symbol('private indexed public station identity');
const PUBLIC_STATION_QUERY = Symbol('private indexed public station pagination');
const PUBLIC_PREDICTION_OWNER = Symbol('private HTTP prediction owner');
const PUBLIC_PREDICTION_ATTRIBUTION = Symbol('private HTTP prediction attribution');

/** @internal Apply the existing strict SDK policy within an HTTP prediction request. */
export function strictPublicPredictionOwner(release: Release): Release {
    return release[PUBLIC_PREDICTION_OWNER]();
}

/** @internal Format attribution for the evaluated prediction licences. */
export function publicPredictionAttribution(release: Release, licenceIds: readonly string[]): string {
    return release[PUBLIC_PREDICTION_ATTRIBUTION](licenceIds);
}

/** @internal An indexed HTTP identity lookup, with ambiguity distinct from absence. */
export type PublicStationId =
    | { kind: "found"; stationId: string; superseded?: string }
    | { kind: "ambiguous" }
    | { kind: "missing" };

/** @internal Resolve exact IDs and aliases without materializing active stations. */
export function resolvePublicStationId(release: Release, id: string, system?: string): PublicStationId {
    return release[PUBLIC_STATION_ID](id, system);
}

/** @internal The hosted API's page selection over the ordinary SDK query options. */
export type PublicStationQuery = (
    | { kind: "list"; options?: StationFilters }
    | { kind: "search"; options: SearchOptions }
    | { kind: "near"; options: NearOptions }
    | { kind: "bbox"; options: BboxOptions }
) & { family?: "tide" | "current" };

/** @internal A page of materialized stations with distances on proximity queries. */
export interface PublicStationHit {
    readonly station: Station;
    readonly distance_km?: number;
}

/** @internal Rank, filter and skip before decoding the rows returned on the page. */
export function queryPublicStations(release: Release, query: PublicStationQuery, offset: number, limit: number): readonly PublicStationHit[] {
    return release[PUBLIC_STATION_QUERY](query, offset, limit);
}
type OwnerArguments = Extract<C.SelectedArguments, { member_id: 'Release.reference_station' | 'Release.subordinates_of' | 'Release.attribution' }>;
/** @internal Authentic ordered native ownership outcomes prepared outside validate_operation_arguments. */
export interface PreparedOwnerArguments {
    readonly [OWNER_ARGUMENTS]: true;
    readonly receiver: Release;
    readonly request: OwnerArguments;
    readonly outcomes: ReadonlyArray<{ readonly entry: IndexEntry | null; readonly error: Error | null }>;
    readonly error: Error | null;
}
/** @internal Original array branch; owner/byId phases are distinct native prerequisites. */
export function validateAttributionList(stations: unknown): void {
    if (stations !== null && stations !== undefined && !Array.isArray(stations)) throw new InvalidArgumentError('stations must be a list of Station objects');
}
/** @internal Prepare source ownership without an attribution or reference query. */
export function prepareOwnerArguments(receiver: Release, request: OwnerArguments): PreparedOwnerArguments {
    return Release[OWNER_ARGUMENTS](receiver, request);
}
/** @internal Complete independently owned graph produced before native materialization. */
export interface PreparedReleaseFields {
    readonly authenticHeader: ReleaseHeader;
    readonly entries: IndexEntry[];
    readonly eager: boolean;
    readonly header: JsonObject;
    readonly commercialOnly: boolean;
    readonly commercialBasis: "strict" | "as_published_upstream";
    readonly historicalPolicy: "fallback" | "exclude";
    readonly source: StationSource;
    readonly lru: number;
    readonly datestamp: string;
    readonly created: Date | null;
    readonly format_version: string;
    readonly concept_doi: string | null;
    readonly zenodo_version_doi: string | null;
    readonly source_versions: Readonly<Record<string, string>>;
    readonly build_commit: string | null;
    readonly changelog_url: string | null;
    readonly files: readonly FileInfo[];
    readonly pos: Map<IndexEntry, number>;
    readonly active: IndexEntry[];
    readonly byId: Map<string, IndexEntry>;
    readonly tombById: Map<string, IndexEntry>;
    readonly alias: Map<string, Map<string, IndexEntry>>;
    readonly tombAlias: Map<string, Map<string, IndexEntry[]>>;
    readonly subs: Map<string, IndexEntry[]>;
    readonly conventions: readonly Convention[];
    readonly licences: readonly Licence[];
    readonly effective: Map<string, StoredSet | null> | null;
    readonly policy: Map<IndexEntry, StoredEntry>;
    readonly cache: Map<string, Station | Tombstone>;
}
type PreparedReleaseHeader = ReleaseHeader & { readonly [PREPARED_RELEASE]: PreparedReleaseFields };
function preparedHeader(header: ReleaseHeader): header is PreparedReleaseHeader { return PREPARED_RELEASE in header; }
/**
 * @internal The station documents the running query has read (Release.#hinting), so that its filters and the
 * stations it builds parse each record once. The query drops a document its filters reject; past `cap` documents
 * the oldest goes, so a large query keeps a bounded number.
 */
export class QueryDocs {
    readonly #docs = new Map<Pick<IndexEntry, 'station_id'>, JsonObject>();
    constructor(readonly cap: number) {}
    get size(): number { return this.#docs.size; }
    get(e: Pick<IndexEntry, 'station_id'>): JsonObject | undefined { return this.#docs.get(e); }
    set(e: Pick<IndexEntry, 'station_id'>, doc: JsonObject): void {
        this.#docs.delete(e);
        this.#docs.set(e, doc);
        for (const oldest of this.#docs.keys()) { if (this.#docs.size <= this.cap) break; this.#docs.delete(oldest); }
    }
    drop(e: Pick<IndexEntry, 'station_id'>): void { this.#docs.delete(e); }
}

/** memo: the running query's documents, see QueryDocs. */
type ReleaseSourceContext = Pick<PreparedReleaseFields, 'header' | 'source' | 'pos' | 'datestamp' | 'licences'> & { memo?: QueryDocs | null };
type ReleasePolicyContext = ReleaseSourceContext & Pick<PreparedReleaseFields, 'policy'>;

/** @internal Install private brands after graph preparation. */
export function releaseFromPrepared(fields: PreparedReleaseFields): Release {
    const header: PreparedReleaseHeader = { ...fields.authenticHeader, [PREPARED_RELEASE]: fields };
    return new Release(header, fields.entries, fields.source, fields.files, fields.eager, fields.zenodo_version_doi);
}

/** @internal Exact existing constructor preparation, including checked lazy policy reads. */
export function prepareReleaseFields(header: ReleaseHeader, entries: IndexEntry[], source: StationSource, files: readonly FileInfo[], eager: boolean,
        zenodoVersionDoi: string | null, warn: (message: string) => void = () => undefined, commercialOnly = false, commercialBasis: "strict" | "as_published_upstream" = "strict", historicalPolicy: "fallback" | "exclude" = "fallback"): PreparedReleaseFields {
    const cache = new Map<string, Station | Tombstone>();
    const prepared_header = header.raw;
    const prepared_commercialOnly = commercialOnly; const prepared_commercialBasis = commercialBasis; const prepared_historicalPolicy = historicalPolicy;
    const prepared_source = source;
    const prepared_lru = eager ? Infinity : LRU_SIZE;
    const r = header.release;
    const prepared_datestamp = str(r, "datestamp") ?? "";
    const prepared_created = checkedTime(r["created"], "release.created");
    const prepared_format_version = header.format_version;
    const prepared_concept_doi = str(r, "concept_doi");
    const prepared_zenodo_version_doi = zenodoVersionDoi;
    const prepared_source_versions = Object.freeze(Object.fromEntries(Object.entries(obj(r, "source_versions") ?? {})
        .filter((e): e is [string, string] => typeof e[1] === "string")));
    const prepared_build_commit = str(r, "build_commit");
    const prepared_changelog_url = str(r, "changelog_url");
    const prepared_files = Object.freeze(files.map((f) => Object.freeze({ ...f })));
    const prepared_pos = new Map(entries.map((e, i) => [e, i]));
    const prepared_active = entries.filter((e) => e.status === "active").sort((a, b) => cmp(a.station_id, b.station_id));
    const prepared_byId = new Map(prepared_active.map((e) => [e.station_id, e]));
    const prepared_tombById = new Map(entries.filter((e) => e.status === "removed").map((e) => [e.station_id, e]));
    for (const e of entries) {
        // a status this SDK does not know (a newer minor's value): not a station, not a tombstone, in no query and no
        // count; said once, at load
        if (e.status !== "active" && e.status !== "removed") {
            warn(`station ${e.station_id} has the status ${JSON.stringify(e.status)}, which this SDK does not know: it is left out of every query`);
        }
    }
    const prepared_alias = new Map<string, Map<string, IndexEntry>>();
    for (const e of prepared_active) {
        for (const [system, ids] of Object.entries(e.aliases)) {
            let m = prepared_alias.get(system);
            if (!m) prepared_alias.set(system, (m = new Map()));
            for (const id of ids) if (!m.has(id)) m.set(id, e);
        }
    }
    const prepared_tombAlias = new Map<string, Map<string, IndexEntry[]>>();
    for (const e of prepared_tombById.values()) {
        for (const [system, ids] of Object.entries(e.aliases)) {
            let aliases = prepared_tombAlias.get(system);
            if (!aliases) prepared_tombAlias.set(system, (aliases = new Map()));
            for (const id of ids) {
                const matches = aliases.get(id);
                if (matches === undefined) aliases.set(id, [e]);
                else matches.push(e);
            }
        }
    }
    const prepared_subs = new Map<string, IndexEntry[]>();
    for (const e of prepared_active) {
        if (e.type === "subordinate" && e.reference_station_id) {
            const l = prepared_subs.get(e.reference_station_id) ?? [];
            l.push(e);
            prepared_subs.set(e.reference_station_id, l);
        }
    }
    const prepared_conventions = Object.freeze(header.conventions.map(conventionOf));
    const prepared_licences = Object.freeze(header.licences.map(licenceOf));
    const policy = new Map<IndexEntry, StoredEntry>();
    // commercial_only: an empty memo, filled per station on first use (#effectiveSet). Resolving every station here
    // reads each station record whose policy the index omits, one range request per station, before open returns.
    const prepared_effective = commercialOnly ? new Map<string, StoredSet | null>() : null;

    return { authenticHeader: header, entries, eager, cache, policy, header: prepared_header, commercialOnly: prepared_commercialOnly, commercialBasis: prepared_commercialBasis, historicalPolicy: prepared_historicalPolicy, source: prepared_source, lru: prepared_lru, datestamp: prepared_datestamp, created: prepared_created, format_version: prepared_format_version, concept_doi: prepared_concept_doi, zenodo_version_doi: prepared_zenodo_version_doi, source_versions: prepared_source_versions, build_commit: prepared_build_commit, changelog_url: prepared_changelog_url, files: prepared_files, pos: prepared_pos, active: prepared_active, byId: prepared_byId, tombById: prepared_tombById, alias: prepared_alias, tombAlias: prepared_tombAlias, subs: prepared_subs, conventions: prepared_conventions, licences: prepared_licences, effective: prepared_effective };
}

function releaseDoc(context: ReleaseSourceContext, e: IndexEntry): JsonObject {
    const i = context.pos.get(e);
    if (i === undefined) throw new InvalidReleaseError(`station ${e.station_id} is not an entry of release ${context.datestamp}`);
    const hit = context.memo?.get(e);
    if (hit) return hit;
    const doc = context.source.doc(e, i);
    context.memo?.set(e, doc);
    return doc;
}

function releasePolicyEntry(context: ReleasePolicyContext, e: IndexEntry): StoredEntry {
    const presence = e.indexPresence;
    if (!presence || presence.own !== "base" && presence.bins && presence.fallback.every(Boolean) && presence.retained?.length === 2) return e.stored;
    const cached = context.policy.get(e);
    if (cached !== undefined) return cached;
    const header = parseHeader(context.header);
    const doc = releaseDoc(context, e);
    const actual = indexDoc(doc, header, e.offset, e.length,
        new Set(header.conventions.map(c => String(c["convention_id"]))),
        new Set(header.licences.map(l => String(l["licence_id"]))));
    const result = { ...e.stored, subordinate_offsets: presence.own === "base" ? actual.stored.subordinate_offsets : e.stored.subordinate_offsets,
        ...(!presence.retained?.includes("subordinate_offset_alternatives") && actual.stored.subordinate_offset_alternatives ? {subordinate_offset_alternatives: actual.stored.subordinate_offset_alternatives} : {}),
        ...(!presence.retained?.includes("prediction_profiles") && actual.stored.prediction_profiles ? {prediction_profiles: actual.stored.prediction_profiles} : {}),
        sets: e.stored.sets.map((cs, i) => ({ ...cs,
            fallback: presence.fallback[i] ? cs.fallback : actual.stored.sets[i]?.fallback ?? null,
            current_bins: presence.bins ? cs.current_bins : actual.stored.sets[i]?.current_bins ?? [],
        })) };
    context.policy.set(e, result);
    return result;
}

function releaseCommercial(licences: readonly Licence[], licenceId: string | null): boolean {
    return licenceId !== null && licences.find((l) => l.licence_id === licenceId)?.commercial_use === true;
}

function releaseEffectiveSet(context: ReleasePolicyContext, e: IndexEntry, commercialBasis: "strict" | "as_published_upstream"): StoredSet | null {
    const sets = releasePolicyEntry(context, e).sets;
    const rec = e.recommended_set_id === null ? undefined : sets.find((cs) => cs.set_id === e.recommended_set_id);
    if (!rec) return null;
    const eligible = (cs: StoredSet) => releaseCommercial(context.licences, cs.licence_id) && (commercialBasis !== 'strict' || cs.fallback?.['reason'] !== 'licence_reading');
    if (eligible(rec)) return rec;
    const q = en(rec.quantity, QUANTITIES);
    if (q === null) return null;
    for (const status of ["ok", "flagged"]) {
        const hit = sets.find((cs) => cs.qc_status === status && en(cs.quantity, QUANTITIES) === q && eligible(cs));
        if (hit) return hit;
    }
    return null;
}

interface SourceReceiver {
    open(): void;
    own(station: Station): Station;
    row(stationId: string): JsonObject;
}
const sourceReceivers = new WeakMap<Release, SourceReceiver>();

interface AttributionCollector {
    add(station: Station | null): void;
    text(): string;
}
const attributionCollectors = new WeakMap<Release, () => AttributionCollector>();

/** @internal Accumulate the owner's exact attribution scope without retaining Station models. */
export function collectAttribution(owner: Release): AttributionCollector {
    const create = attributionCollectors.get(owner);
    if (!create) throw new InvalidArgumentError('a native Release owner is required');
    return create();
}

/** @internal Borrow the native owner without materializing a public query. */
export function releaseSourceReceiver(owner: Release): SourceReceiver {
    const receiver = sourceReceivers.get(owner);
    if (!receiver) throw new InvalidArgumentError('a native Release owner is required');
    return receiver;
}

/** One loaded release. It is immutable and has every query method. */
export class Release {
    /** @internal Module-private exact ownership preparation bridge; never called inside validate_operation_arguments. */
    static [OWNER_ARGUMENTS](receiver: Release, request: OwnerArguments): PreparedOwnerArguments {
        const outcomes: Array<{ entry: IndexEntry | null; error: Error | null }> = [];
        try {
            receiver.#open();
            if (request.member_id === 'Release.attribution') {
                validateAttributionList(request.arguments.stations);
                for (const station of request.arguments.stations ?? []) {
                    try { outcomes.push({ entry: receiver.#attributionEntry(station), error: null }); }
                    catch (error) {
                        if (!(error instanceof Error)) throw error;
                        outcomes.push({ entry: null, error });
                        break;
                    }
                }
            } else {
                outcomes.push({ entry: receiver.#ownEntry(request.arguments.station, request.member_id === 'Release.reference_station' ? 'referenceStation' : 'subordinatesOf'), error: null });
            }
            return { [OWNER_ARGUMENTS]: true, receiver, request, outcomes, error: null };
        } catch (error) {
            if (!(error instanceof Error)) throw error;
            return { [OWNER_ARGUMENTS]: true, receiver, request, outcomes, error };
        }
    }
    readonly datestamp: string;
    readonly created: Date | null;
    readonly format_version: string;
    /** The all-versions (concept) DOI, from the release document, or null. */
    readonly concept_doi: string | null;
    /**
     * The DOI of this release's own Zenodo version, from the pointer or index entry the SDK read for it, or null
     * (always null for a file).
     */
    readonly zenodo_version_doi!: string | null;
    readonly source_versions: Readonly<Record<string, string>>;
    readonly build_commit: string | null;
    readonly changelog_url: string | null;
    /** The release's files. */
    readonly files: readonly FileInfo[];
    readonly #header: JsonObject;
    readonly #fields: PreparedReleaseFields;
    readonly #commercialOnly: boolean;
    readonly #commercialBasis: "strict" | "as_published_upstream";
    readonly #historicalPolicy: "fallback" | "exclude";
    readonly #source: StationSource;
    readonly #active: IndexEntry[];
    readonly #pos: Map<IndexEntry, number>;
    readonly #byId: Map<string, IndexEntry>;
    readonly #tombById: Map<string, IndexEntry>;
    readonly #alias: Map<string, Map<string, IndexEntry>>;
    readonly #tombAlias: Map<string, Map<string, IndexEntry[]>>;
    readonly #subs: Map<string, IndexEntry[]>;
    readonly #conventions: readonly Convention[];
    readonly #licences: readonly Licence[];
    /** commercial_only: station_id -> its effective recommended set (or null); null without it. */
    readonly #effective: Map<string, StoredSet | null> | null;
    readonly #policy: Map<IndexEntry, StoredEntry>;
    readonly #cache: Map<string, Station | Tombstone>;
    readonly #lru: number;
    /** The station documents the running query has read; null outside a query. */
    #queryDocs: QueryDocs | null = null;
    #closed = false;

    /** @internal */
    constructor(header: ReleaseHeader, entries: IndexEntry[], source: StationSource, files: readonly FileInfo[], eager: boolean,
        zenodoVersionDoi: string | null, warn: (message: string) => void = () => undefined, commercialOnly = false, commercialBasis: "strict" | "as_published_upstream" = "strict", historicalPolicy: "fallback" | "exclude" = "fallback") {
        const fields = preparedHeader(header) ? header[PREPARED_RELEASE] : prepareReleaseFields(header, entries, source, files, eager, zenodoVersionDoi, warn, commercialOnly, commercialBasis, historicalPolicy);
        this.#fields = fields;
        this.#header = fields.header;
        this.#commercialOnly = fields.commercialOnly;
        this.#commercialBasis = fields.commercialBasis;
        this.#historicalPolicy = fields.historicalPolicy;
        this.#source = fields.source;
        this.#lru = fields.lru;
        this.datestamp = fields.datestamp;
        this.created = fields.created;
        this.format_version = fields.format_version;
        this.concept_doi = fields.concept_doi;
        versionDoiNotes.set(this, fields.zenodo_version_doi);
        Object.defineProperty(this, "zenodo_version_doi", {
            enumerable: true, get: () => versionDoiNotes.get(this) ?? null,
        });
        this.source_versions = fields.source_versions;
        this.build_commit = fields.build_commit;
        this.changelog_url = fields.changelog_url;
        this.files = fields.files;
        this.#pos = fields.pos;
        this.#active = fields.active;
        this.#byId = fields.byId;
        this.#tombById = fields.tombById;
        this.#alias = fields.alias;
        this.#tombAlias = fields.tombAlias;
        this.#subs = fields.subs;
        this.#conventions = fields.conventions;
        this.#licences = fields.licences;
        this.#effective = fields.effective;
        this.#policy = fields.policy;
        this.#cache = fields.cache;
        sourceReceivers.set(this, {
            open: () => this.#open(),
            own: station => { this.#ownEntry(station, 'check_station_origin'); return station; },
            row: stationId => {
                this.#open();
                const entry = this.#byId.get(stationId);
                if (!entry) throw new StationNotFoundError(stationId);
                return this.#station(entry).raw;
            },
        });
        attributionCollectors.set(this, () => {
            this.#open();
            const ids = new Set<string>();
            let count = 0;
            return {
                add: station => {
                    this.#open();
                    this.#addAttribution(ids, station);
                    count++;
                },
                text: () => {
                    this.#open();
                    return count === 0 ? this.attribution([]) : this.#formatAttribution(ids);
                },
            };
        });
        Object.freeze(this);
    }

    /** @internal */
    [PUBLIC_PREDICTION_OWNER](): Release {
        this.#open();
        if (this.#commercialOnly && this.#commercialBasis === 'strict') return this;
        // The request borrows the pinned source and owns its Station wrappers.
        // Resolve strict recommendations only when a prediction consults them.
        return releaseFromPrepared({ ...this.#fields, commercialOnly: true, commercialBasis: 'strict',
            effective: new Map(), cache: new Map() });
    }

    /** @internal */
    [PUBLIC_PREDICTION_ATTRIBUTION](licenceIds: readonly string[]): string {
        this.#open();
        return this.#formatAttribution(new Set(licenceIds));
    }

    /** @internal The untouched release metadata and astronomical resources for the native predictor. */
    get _header(): JsonObject { this.#open(); return this.#header; }

/** @internal */
get _commercialOnly(): boolean { this.#open(); return this.#commercialOnly; }
/** @internal */
get _commercialBasis(): "strict" | "as_published_upstream" { this.#open(); return this.#commercialBasis; }
/** @internal */
_betterHistoricalPath(station: Station): boolean {
    this.#open(); const e=this.#byId.get(station.station_id);
    if(!e)return false;
    const rid=this._recommendedId(e);
    return this.#stored(e).sets.some(cs=>cs.set_id===rid&&cs.qc_status!==null&&WITH_CONSTANTS.has(cs.qc_status))
        ||this.#ordinaryPaths(e,{country:null,type:null,kind:null,source:null,sourceType:null,includeFlagged:false,includeFallback:false}).length>0;
}
async heights(station: Station|string, options: prediction.HeightWindowOptions): Promise<HeightSeries> { this.#open(); return (await import('./predict/engine.js')).heights(this,station,options); }
async heightsAt(station: Station|string, times: readonly Date[], options: prediction.HeightOptions = {}): Promise<HeightSeries> { this.#open(); return (await import('./predict/engine.js')).heightsAt(this,station,times,options); }
async extremes(station: Station|string, options: Omit<prediction.HeightWindowOptions,'stepS'>): Promise<ExtremeList> { this.#open(); return (await import('./predict/engine.js')).extremes(this,station,options); }
async currents(station: Station|string, options: prediction.CurrentWindowOptions): Promise<CurrentSeries> { this.#open(); return (await import('./predict/engine.js')).currents(this,station,options); }
async currentEvents(station: Station|string, options: Omit<prediction.CurrentWindowOptions,'stepS'>): Promise<CurrentEventList> { this.#open(); return (await import('./predict/engine.js')).currentEvents(this,station,options); }
datums(station: Station|string, options: prediction.DatumOptions = {}): DatumInfo|readonly DatumInfo[]|null { this.#open(); return predictionDatums(this,station,options); }
/** Original datum declarations and paths, separately from prediction binding. */
datumSources(station: Station|string, options: Pick<prediction.DatumOptions,'setId'> = {}): DatumSources { this.#open(); return predictionDatumSources(this,station,options); }
ranges(station: Station|string, options: prediction.RangeOptions = {}): Ranges { this.#open(); return predictionRanges(this,station,options); }
async astroTable(id: string|null = null): Promise<AstroTable|null> { this.#open(); return (await import('./predict/engine.js')).astroTable(this,id); }
get historicalOffsetsPolicy()
: "fallback" | "exclude" { this.#open(); return this.#historicalPolicy; }

    #setEligible(cs: StoredSet, f: CheckedFilters, offsetsLicence: string | null = null): boolean {
        if (cs.qc_status === null || !WITH_CONSTANTS.has(cs.qc_status)) return false;
        if (cs.fallback !== null ? !f.includeFallback : cs.qc_status !== 'ok' && !f.includeFlagged) return false;
        if (this.#commercialOnly) {
            if (this.#commercialBasis === 'strict' && cs.fallback?.['reason'] === 'licence_reading') return false;
            if (cs.licence_id !== null && !this.#commercial(cs.licence_id) || offsetsLicence !== null && !this.#commercial(offsetsLicence)) return false;
        }
        return true;
    }
    #currentPath(offset: JsonObject, f: CheckedFilters): StoredSet | undefined {
        const bin = num(offset, 'bin'), referenceBin = num(offset, 'reference_bin');
        if (bin === null || referenceBin === null || !Number.isSafeInteger(bin) || !Number.isSafeInteger(referenceBin)
            || bin < 1 || referenceBin < 1) return undefined;
        const reference = this.#byId.get(str(offset, 'reference_station_id') ?? '');
        if (reference === undefined) return undefined;
        const presence = reference.indexPresence;
        const available = presence && !presence.bins ? this.#stored(reference).sets : reference.stored.sets;
        const index = available.findIndex(cs => cs.quantity === 'current' && cs.qc_status !== null
            && WITH_CONSTANTS.has(cs.qc_status) && cs.current_bins.includes(referenceBin));
        if (index === -1) return undefined;
        const cs = presence && !presence.fallback[index] ? this.#stored(reference).sets[index] : available[index];
        return this.#setEligible(cs, f, str(offset, 'licence_id')) ? cs : undefined;
    }

    #historicalEligible(e: IndexEntry, paths: readonly StoredSet[]): boolean {
        const stored = this.#stored(e);
        const own = stored.subordinate_offsets;
        if (!own?.['offset_id'] || this.#historicalPolicy === 'exclude') return false;
        const rid = this._recommendedId(e);
        if (stored.sets.some(cs => cs.set_id === rid && cs.qc_status !== null && WITH_CONSTANTS.has(cs.qc_status)) || paths.length > 0) return false;
        const reference = this.#byId.get(str(own,'reference_station_id') ?? '');
        if (!reference) return false;
        const cs = this.#stored(reference).sets.find(cs => cs.source === 'noaa' && cs.quantity === 'water_level' && cs.qc_status !== null && WITH_CONSTANTS.has(cs.qc_status));
        if (!cs || cs.qc_status !== 'ok' || cs.fallback !== null || !cs.set_id?.startsWith(`${reference.station_id}/`)) return false;
        const raw = objects(this.#doc(reference),'constant_sets').find(r => r['set_id'] === cs.set_id);
        const binding = obj(obj(own,'provenance'),'reference_binding');
        if (!raw || raw['source_record_id'] !== binding?.['noaa_id']) return false;
        if (this.#commercialOnly && (!this.#commercial(str(own,'licence_id')) || !this.#commercial(cs.licence_id))) return false;
        const convention = this.convention(cs.convention_id ?? '');
        if (!convention || convention.v0_model !== 'schureman_tcd' || convention.nodal_handling !== 'f_u_at_prediction') return false;
        const datum = obj(raw,'datum');
        if (datum?.['chart_datum'] !== 'mllw' || num(datum,'msl_offset_m') === null || obj(datum,'named')?.['mllw'] !== 0 || obj(obj(datum,'basis'),'mllw')?.['kind'] !== 'published') return false;
        try {
            const table=predictionAstroTable(this,str(convention.raw,'astro_table_id') ?? '');
            if(!table)return false;
            requireHistoricalTableCompatibility(table,convention);
            for(const constituent of objects(raw,'constituents'))table._row(str(constituent,'name') ?? '');
            return true;
        } catch(error) {if(error instanceof X.OpenTideConstantsError)return false;throw error;}
    }
    #ordinaryPaths(e: IndexEntry, f: CheckedFilters): StoredSet[] {
        const stored = this.#stored(e);
        const paths = stored.sets.filter(cs => this.#setEligible(cs,f));
        if (!stored.subordinate_offsets?.['offset_id']) {
            const reference = this.#byId.get(e.reference_station_id ?? '');
            const cs = reference && this.#stored(reference).sets.find(cs => cs.source === 'noaa' && cs.quantity === 'water_level' && cs.qc_status !== null && WITH_CONSTANTS.has(cs.qc_status));
            if (cs && this.#setEligible(cs,f,e.offsets_licence_id)) paths.push(cs);
        }
        for (const wrapper of stored.subordinate_offset_alternatives ?? []) {
            const off = wrapper.offsets, licence = str(off, 'licence_id');
            const policy: StoredSet = {set_id: null, source: str(off, 'source'), source_type: str(off, 'source_type'),
                quantity: 'water_level', qc_status: Object.hasOwn(off, 'qc_status') ? str(off, 'qc_status') : 'ok',
                convention_id: null, licence_id: licence, constituents: [], fallback: obj(off, 'fallback'), current_bins: []};
            if (!this.#setEligible(policy, f)) continue;
            const reference = this.#byId.get(str(off, 'reference_station_id') ?? '');
            const cs = reference && this.#retainedReferenceSet(reference);
            if (cs && this.#setEligible(cs, f, licence)) paths.push({...cs, source: str(off, 'source') || cs.source, source_type: str(off, 'source_type') || cs.source_type});
        }
        for (const off of stored.current_offsets) {
            const cs = this.#currentPath(off, f);
            if (cs) paths.push(cs);
        }
        return paths;
    }
    /** The filters that the index alone decides: false means #matches is false without reading a record. */
    #indexMatches(e: IndexEntry, f: CheckedFilters, family?: PublicStationQuery["family"]): boolean {
        if (f.country !== null && e.country !== f.country || f.type !== null && en(e.type,STATION_TYPE_VALUES) !== f.type || f.kind !== null && en(e.kind,KINDS) !== f.kind) return false;
        return family === undefined || e.kind === family || family === "current" && e.kind === null;
    }

    #matches(e: IndexEntry, f: CheckedFilters, family?: PublicStationQuery["family"]): boolean {
        if (f.country !== null && e.country !== f.country || f.type !== null && en(e.type,STATION_TYPE_VALUES) !== f.type || f.kind !== null && en(e.kind,KINDS) !== f.kind) return false;
        const sourceMatches = (cs: StoredSet | JsonObject) => (f.source === null || cs.source === f.source)
            && (f.sourceType === null || en(cs.source_type, SOURCE_TYPES) === f.sourceType);
        const presence = e.indexPresence;
        if (family !== undefined && e.kind !== family) {
            if (family !== "current" || e.kind !== null) return false;
            const offsets = presence?.offsets === "sparse" ? objects(this.#doc(e), "current_offsets") : e.stored.current_offsets;
            return offsets.some(offset => {
                const cs = this.#currentPath(offset, f);
                return cs !== undefined && sourceMatches(cs);
            });
        }
        // An admitted ordinary set proves membership alone. Omitted fallback policy is never treated as absence.
        if (e.stored.sets.some((cs, i) => (!presence || presence.fallback[i])
            && this.#setEligible(cs, f) && sourceMatches(cs))) return true;
        const paths: (StoredSet | JsonObject)[] = this.#ordinaryPaths(e,f);
        const defaultPaths = this.#ordinaryPaths(e,{...f,includeFlagged:false,includeFallback:false});
        if (this.#historicalEligible(e,defaultPaths)) {
            const offsets = this.#stored(e).subordinate_offsets;
            if (offsets) paths.push(offsets);
        }
        return paths.some(sourceMatches);
    }

    #commercial(licenceId: string | null): boolean {
        return releaseCommercial(this.#licences, licenceId);
    }

    /**
     * The effective recommended set under commercial_only, from the entry's sets in file order:
     * the release's recommended set when its licence allows commercial use; otherwise the first set of the same typed
     * quantity, qc_status ok, with a commercial licence; then the same with flagged; otherwise null. A set with no
     * quantity never matches.
     */
    /** @internal The prediction recommendation, or the licence-only catalogue recommendation. */
    _recommendedId(e: IndexEntry, catalogue = false): string | null {
        if (this.#effective === null) return e.recommended_set_id;
        if (catalogue && this.#commercialBasis === 'strict') {
            return releaseEffectiveSet({ ...this.#fields, memo: this.#queryDocs }, e, 'as_published_upstream')?.set_id ?? null;
        }
        return this.#effectiveSet(e)?.set_id ?? null;
    }

    #effectiveSet(e: IndexEntry): StoredSet | null {
        if (this.#effective === null) return null;
        if (!this.#effective.has(e.station_id)) {
            this.#effective.set(e.station_id, releaseEffectiveSet({ ...this.#fields, memo: this.#queryDocs }, e, this.#commercialBasis));
        }
        return this.#effective.get(e.station_id) ?? null;
    }

    /** Match prediction's constantSets ordering without materializing Station models during discovery. */
    #retainedReferenceSet(reference: IndexEntry): StoredSet | undefined {
        const recommended = this._recommendedId(reference);
        return this.#stored(reference).sets
            .filter(cs => cs.source === OFFSETS_SOURCE && cs.quantity === 'water_level' && cs.qc_status !== null && WITH_CONSTANTS.has(cs.qc_status))
            .sort((a, b) => Number(b.set_id === recommended) - Number(a.set_id === recommended) || cmp(a.set_id ?? '', b.set_id ?? ''))[0];
    }



    /**
     * The licences of a station's tide source under commercial_only: its effective recommended
     * set; else the one-link offsets path (the reference station's first set in file order from the offsets' source,
     * water_level, ok or flagged), usable only when the offsets' licence and that set's licence allow commercial use;
     * else none (no usable tides). Retained alternatives follow prediction's recommended-first, then set_id order.
     */
    #tideSourceLicences(e: IndexEntry, offsets: JsonObject | null = null): string[] {
        const eff = offsets === null ? this.#effectiveSet(e) : null;
        if (eff !== null) return eff.licence_id === null ? [] : [eff.licence_id];
        const refId = offsets === null ? e.reference_station_id : str(offsets, 'reference_station_id');
        const licence = offsets === null ? e.offsets_licence_id : str(offsets, 'licence_id');
        if (refId === null && licence === null) return [];
        const ref = refId === null ? undefined : this.#byId.get(refId);
        if (!ref) return [];
        const refSets = this.#stored(ref).sets;
        const strict = this.#commercialOnly && this.#commercialBasis === 'strict';
        const recommended = this._recommendedId(ref);
        const refSet = strict ? refSets
            .filter(cs => cs.source === OFFSETS_SOURCE && cs.quantity === 'water_level' && cs.qc_status !== null && WITH_CONSTANTS.has(cs.qc_status)
                && cs.fallback?.['reason'] !== 'licence_reading' && this.#commercial(cs.licence_id))
            .sort((a, b) => Number(b.set_id === recommended) - Number(a.set_id === recommended) || cmp(a.set_id ?? '', b.set_id ?? ''))[0]
            : offsets !== null ? this.#retainedReferenceSet(ref) : refSets.find((cs) => cs.source === OFFSETS_SOURCE && en(cs.quantity, QUANTITIES) === "water_level"
                && cs.qc_status !== null && WITH_CONSTANTS.has(cs.qc_status));
        if (!refSet || refSet.licence_id === null) return [];
        const out = [refSet.licence_id, ...(licence ? [licence] : [])];
        return !this.#commercialOnly || out.every((id) => this.#commercial(id)) ? out : [];
    }

    /** @internal Release the file handle (stream mode). After it every query fails with io. */
    _close(): void {
        if (!this.#closed) {
            this.#closed = true;
            this.#source.close();
        }
    }

    /** @internal A function that releases the file handle without holding this Release (for a FinalizationRegistry). */
    _closer(): () => void {
        const source = this.#source;
        return () => source.close();
    }

    /** Every query on a closed release fails with io, the same in eager and stream mode. */
    #open(): void {
        if (this.#closed) throw new FileError("the release is closed", { path: `release ${this.datestamp}` });
    }

    /** The station LRU (stream mode): a hit becomes the newest entry; past the size, the oldest goes. */
    #cached(key: string): Station | Tombstone | undefined {
        const hit = this.#cache.get(key);
        if (hit !== undefined) {
            this.#cache.delete(key);
            this.#cache.set(key, hit);
        }
        return hit;
    }

    #remember(key: string, v: Station | Tombstone): void {
        this.#cache.set(key, v);
        while (this.#cache.size > this.#lru) {
            const first = this.#cache.keys().next().value;
            if (first === undefined) break;
            this.#cache.delete(first);
        }
    }

    #doc(e: IndexEntry): JsonObject {
        return releaseDoc({ header: this.#header, source: this.#source, pos: this.#pos, datestamp: this.datestamp, licences: this.#licences, memo: this.#queryDocs }, e);
    }

    /** Fill only uncached policy summaries through the existing checked lazy read; no full station is retained. */
    #stored(e: IndexEntry): StoredEntry {
        return releasePolicyEntry({ header: this.#header, source: this.#source, pos: this.#pos, datestamp: this.datestamp,
            licences: this.#licences, policy: this.#policy, memo: this.#queryDocs }, e);
    }

    #station(e: IndexEntry): Station {
        const hit = this.#cached(e.station_id);
        if (hit instanceof Station) return hit;
        const s = new Station(this.#doc(e), e, this);
        this.#remember(e.station_id, s);
        return s;
    }

    get conventions(): readonly Convention[] {
        this.#open();
        return this.#conventions;
    }

    convention(conventionId: string): Convention | null {
        this.#open();
        return this.#conventions.find((c) => c.convention_id === conventionId) ?? null;
    }

    get licences(): readonly Licence[] {
        this.#open();
        return this.#licences;
    }

    licence(licenceId: string): Licence | null {
        this.#open();
        return this.#licences.find((l) => l.licence_id === licenceId) ?? null;
    }

    /** The constituent names used by any set, sorted. */
    get constituentNames(): readonly string[] {
        this.#open();
        const names = new Set<string>();
        for (const e of this.#active) for (const n of e.constituent_names) names.add(n);
        return Object.freeze([...names].sort(cmp));
    }

    get stats(): Stats {
        this.#open();
        const a = this.#active;
        // the typed values, as the Station reports them
        return statsOf(countBy(a.map((e) => en(e.type, STATION_TYPE_VALUES))), countBy(a.map((e) => en(e.kind, KINDS))),
            countBy(a.map((e) => e.country)), countBy(a.flatMap((e) => e.set_sources)), countBy(a.flatMap((e) => e.set_qc_statuses)));
    }

    /** The number of active stations. */
    get stationCount(): number {
        this.#open();
        return this.#active.length;
    }

    get tombstoneCount(): number {
        this.#open();
        return this.#tombById.size;
    }

    /**
     * The dataset citation: the year is the first four digits of the datestamp, the link is the concept
     * DOI (or the release URL when there is none), and the version DOI follows when the release has one.
     */
    get citation(): string {
        const year = this.datestamp.slice(0, 4);
        const link = this.concept_doi ? `https://doi.org/${this.concept_doi}` : `https://data.opentideconstants.org/OTC_${this.datestamp}.json`;
        const version = this.zenodo_version_doi ? ` (version DOI: https://doi.org/${this.zenodo_version_doi})` : "";
        return `OpenTideConstants contributors (${year}). OpenTideConstants, release ${this.datestamp} [Data set]. ${link}${version}`;
    }

    /**
     * An active station by its OTC id, or null. A removed id whose tombstone names a `merged_into` station gives
     * that station, with `redirected_from` set to the id asked for.
     */
    station(stationId: string): Station | null {
        return this.#lookup(stationId).station;
    }

    /** An active station by its OTC id (following `merged_into` as station does); station_not_found or station_removed otherwise. */
    requireStation(stationId: string): Station {
        const { station: s, tombstone: t } = this.#lookup(stationId);
        if (s) return s;
        // the message names the reason as the file gives it, not the enum value ("other" for an unknown one)
        if (t) throw new StationRemovedError(stationId, t, str(t.raw, "removed_reason"));
        throw new StationNotFoundError(stationId);
    }

    /** @internal The active station with this id, or null; never follows `merged_into` (internal links and checks). */
    _activeStation(stationId: string): Station | null {
        this.#open();
        const e = this.#byId.get(stationId);
        return e ? this.#station(e) : null;
    }

    /**
     * The station for an active id, or for a removed id whose `merged_into` links reach an active station; else the
     * tombstone of the id asked for (links that end without a station), or neither (an unknown id). A loop, or more
     * than MAX_REDIRECT_HOPS links, is invalid_release.
     */
    #lookup(stationId: string): { station: Station | null; tombstone: Tombstone | null } {
        this.#open();
        const e = this.#byId.get(stationId);
        if (e) return { station: this.#station(e), tombstone: null };
        const first = this.tombstone(stationId);
        if (!first) return { station: null, tombstone: null };
        const target = this.#follow(stationId);
        return target ? { station: new Station(this.#doc(target), target, this, stationId), tombstone: null } : { station: null, tombstone: first };
    }

    /**
     * The active station that a removed id's `merged_into` links reach, or null when they end without one (a tombstone
     * with no `merged_into`, or an id that is neither active nor removed). A loop, or more than MAX_REDIRECT_HOPS links,
     * is invalid_release. The SDK lookups and the HTTP routes share these rules.
     */
    #follow(stationId: string): IndexEntry | null {
        const chain = [stationId];
        for (let t = this.tombstone(stationId); t !== null; t = this.tombstone(chain[chain.length - 1]!)) {
            const into = t.merged_into;
            if (typeof into !== "string" || into === "") return null;
            if (chain.includes(into)) throw new InvalidReleaseError(`station ${stationId}: merged_into links loop: ${[...chain, into].join(" -> ")}`);
            if (chain.length > MAX_REDIRECT_HOPS) throw new InvalidReleaseError(`station ${stationId}: more than ${MAX_REDIRECT_HOPS} merged_into links`);
            chain.push(into);
            const target = this.#byId.get(into);
            if (target) return target;
        }
        return null;
    }

    /** The tombstone of a removed station, or null. */
    tombstone(stationId: string): Tombstone | null {
        this.#open();
        const e = this.#tombById.get(stationId);
        if (!e) return null;
        const hit = this.#cached(`tomb:${stationId}`);
        if (hit && !(hit instanceof Station)) return hit;
        const raw = this.#doc(e);
        const t: Tombstone = tombstoneOf(raw, e);
        this.#remember(`tomb:${stationId}`, t);
        return t;
    }

    /** A station by an id in another system (noaa, gesla, ticon, xtide, kartverket, slackwater, webcaltides, ...). */
    stationByAlias(system: string, aliasId: string): Station | null {
        this.#open();
        const e = this.#alias.get(system)?.get(aliasId);
        return e ? this.#station(e) : null;
    }

    #successor(id: string): string | null {
        return this.#byId.has(id) ? id : this.#follow(id)?.station_id ?? null;
    }

    /** @internal */
    [PUBLIC_STATION_ID](id: string, system?: string): PublicStationId {
        this.#open();
        if (system === undefined || system === "otc") {
            if (this.#byId.has(id)) return { kind: "found", stationId: id };
            if (this.#tombById.has(id)) {
                const successor = this.#successor(id);
                return successor === null ? { kind: "missing" } : { kind: "found", stationId: successor, superseded: id };
            }
            if (system === "otc") return { kind: "missing" };
        }

        const sources = system === undefined ? new Set([...this.#alias.keys(), ...this.#tombAlias.keys()]) : [system];
        const matches = new Set<string>();
        let direct = false;
        for (const source of sources) {
            const active = this.#alias.get(source)?.get(id);
            if (active === undefined) continue;
            matches.add(active.station_id);
            direct = true;
            if (matches.size > 1) return { kind: "ambiguous" };
        }
        for (const source of sources) {
            for (const retired of this.#tombAlias.get(source)?.get(id) ?? []) {
                const successor = this.#successor(retired.station_id);
                if (successor !== null) matches.add(successor);
                if (matches.size > 1) return { kind: "ambiguous" };
            }
        }
        const stationId = matches.values().next().value;
        if (stationId === undefined) return { kind: "missing" };
        return direct ? { kind: "found", stationId } : { kind: "found", stationId, superseded: id };
    }

    /** Active stations ordered by station_id. */
    stations(filters: StationFilters = {}): readonly Station[] {
        this.#open();
        return Object.freeze([...this.iterStations(filters)]);
    }

    /**
     * Iterate active stations ordered by station_id. Bad filters fail here, not at the first next(). Each step checks
     * that the release is not closed, also for an iterator made before close.
     */
    iterStations(filters: StationFilters = {}): Generator<Station, void, undefined> {
        this.#open();
        const f = checkFilters(filters);
        const active = this.#active;
        const open = () => this.#open();
        const station = (e: IndexEntry) => this.#station(e);
        const thisMatches = (e: IndexEntry, f: CheckedFilters) => this.#matches(e, f);
        const indexMatches = (e: IndexEntry) => this.#indexMatches(e, f);
        const hint = this.#source.hint?.bind(this.#source);
        const step = <R>(query: () => R) => this.#hinting(query);
        const recordOffsets = (entries: Iterable<IndexEntry>) => this.#recordOffsets(entries);
        return (function* () {
            // The hint lasts for one step at a time: other queries may run between steps. Its window grows with the
            // stations taken, so a caller that stops early has not read many records it does not use.
            let offsets: number[] | undefined, taken = 0;
            for (const e of active) {
                open();
                const found = step(() => {
                    if (hint && indexMatches(e)) {
                        offsets ??= recordOffsets(active.filter(indexMatches));
                        hint(offsets, Math.min(BATCH_RECORDS, Math.max(64, taken)));
                    }
                    return thisMatches(e, f) ? station(e) : null;
                });
                if (found) { taken++; yield found; }
            }
            open();
        })();
    }

    /** The record offsets that building these stations reads, in order: each station's record, then its reference
     * station's. */
    #recordOffsets(entries: Iterable<IndexEntry>): number[] {
        const offsets: number[] = [];
        for (const e of entries) {
            offsets.push(e.offset);
            const reference = e.reference_station_id === null ? undefined : this.#byId.get(e.reference_station_id);
            if (reference) offsets.push(reference.offset);
        }
        return offsets;
    }

    /** Run a query; the hint that #eligiblePage gives the source, and the documents the query reads, last until its
     * stations are built. */
    #hinting<R>(query: () => R): R {
        const outer = this.#queryDocs !== null;
        if (!outer) this.#queryDocs = new QueryDocs(BATCH_RECORDS);
        try { return query(); }
        finally {
            if (!outer) { this.#queryDocs = null; this.#source.hint?.([], 0); }
        }
    }

    #eligiblePage<T>(ordered: Iterable<T>, entry: (item: T) => IndexEntry, f: CheckedFilters,
        offset: number, limit: number | null, family?: PublicStationQuery["family"]): T[] {
        const page: T[] = [];
        // A batch is at most what the page can still use: the stations it skips and the stations it takes.
        const window = () => limit === null ? BATCH_RECORDS : Math.max(1, Math.min(BATCH_RECORDS, offset + limit - page.length));
        let hint: { window: number } | undefined;
        if (this.#source.hint) {
            // the records of the candidates that pass the index-only filters, each subordinate's reference station
            // after it, so they come in few requests
            const items = [...ordered];
            const offsets = this.#recordOffsets(items.map(entry).filter(e => this.#indexMatches(e, f, family)));
            hint = this.#source.hint(offsets, window());
            ordered = items;
        }
        for (const item of ordered) {
            // a candidate the page does not take keeps no document
            if (!this.#matches(entry(item), f, family)) { this.#queryDocs?.drop(entry(item)); continue; }
            if (offset > 0) {
                this.#queryDocs?.drop(entry(item));
                offset--;
                if (hint) hint.window = window();
                continue;
            }
            page.push(item);
            if (hint) hint.window = window();
            if (page.length === limit) break;
        }
        return page;
    }

    /** Name search, accent-insensitive and ranked. */
    search(options: SearchOptions): readonly Station[] {
        this.#open();
        return this.#hinting(() => Object.freeze(this.#searchPage(options).map(entry => this.#station(entry))));
    }

    #searchPage(options: SearchOptions, offset = 0, family?: PublicStationQuery["family"]): IndexEntry[] {
        const { f, limit, match, q } = validateSearchOptions(options);
        const ranked: [number, string, IndexEntry][] = [];
        for (const e of this.#active) {
            const n = e.name_folded;
            let r: number;
            if (n === q) r = 0;
            else if (match === "exact") continue;
            else if (n.startsWith(q)) r = 1;
            else if (occurrences(n, q).some((i) => i > 0 && n[i - 1] === " ")) r = 2;
            else if (n.includes(q)) r = 3;
            else continue;
            ranked.push([r, n, e]);
        }
        ranked.sort((a, b) => a[0] - b[0] || cmp(a[1], b[1]) || cmp(a[2].station_id, b[2].station_id));
        return this.#eligiblePage(ranked, item => item[2], f, offset, limit, family).map(item => item[2]);
    }

    /** Stations inside inclusive bounds, ordered by station_id. West > east crosses the date line. */
    bbox(options: BboxOptions): readonly Station[] {
        this.#open();
        return this.#hinting(() => Object.freeze(this.#bboxPage(options).map(entry => this.#station(entry))));
    }

    #bboxPage(options: BboxOptions, offset = 0, family?: PublicStationQuery["family"]): IndexEntry[] {
        const { south, west, north, east, limit, f } = validateBboxOptions(options);
        function* inBounds(entries: IndexEntry[]) {
            for (const e of entries) {
                if (e.lat === null || e.lon === null || e.lat < south || e.lat > north) continue;
                if (west <= east ? e.lon < west || e.lon > east : e.lon < west && e.lon > east) continue;
                yield e;
            }
        }
        return this.#eligiblePage(inBounds(this.#active), entry => entry, f, offset, limit, family);
    }

    #distances(lat: number, lon: number, maxKm: number | null, f: CheckedFilters, limit: number | null,
        offset = 0, family?: PublicStationQuery["family"]): [number, IndexEntry][] {
        const band = maxKm === null ? Infinity : maxKm / (EARTH_R_KM * DEG) + 1e-9;
        const hits: [number, IndexEntry][] = [];
        for (const e of this.#active) {
            if (e.lat === null || e.lon === null || Math.abs(e.lat - lat) > band) continue;
            const d = haversine(lat, lon, e.lat, e.lon);
            if (maxKm === null || d <= maxKm) hits.push([d, e]);
        }
        hits.sort((a, b) => a[0] - b[0] || cmp(a[1].station_id, b[1].station_id));
        return this.#eligiblePage(hits, hit => hit[1], f, offset, limit, family);
    }

    /** Stations within radiusKm (great-circle), nearest first. */
    near(options: NearOptions): readonly Nearby<Station>[] {
        this.#open();
        const { lat, lon, radius, limit, f } = validateNearOptions(options);
        return this.#hinting(() => {
            const hits = this.#distances(lat, lon, radius, f, limit);
            return Object.freeze(hits.map(([d, e]) => nearbyOf(this.#station(e), d)));
        });
    }

    /** The nearest station, within maxKm if given, or null. */
    nearest(options: NearestOptions): Nearby<Station> | null {
        this.#open();
        const { lat, lon, max, f } = validateNearestOptions(options);
        return this.#hinting(() => {
            const h = this.#distances(lat, lon, max, f, 1)[0];
            return h ? nearbyOf(this.#station(h[1]), h[0]) : null;
        });
    }

    /** @internal */
    [PUBLIC_STATION_QUERY](query: PublicStationQuery, offset: number, limit: number): readonly PublicStationHit[] {
        this.#open();
        if (!Number.isSafeInteger(offset) || offset < 0 || !Number.isSafeInteger(limit) || limit <= 0) {
            throw new InvalidArgumentError("a station page needs a nonnegative offset and a positive limit");
        }
        const { family } = query;
        return this.#hinting(() => {
            if (query.kind === "near") {
                const { lat, lon, radius, f } = validateNearOptions({ ...query.options, limit });
                const hits = this.#distances(lat, lon, radius, f, limit, offset, family);
                return Object.freeze(hits.map(([d, entry]) => nearbyOf(this.#station(entry), d)));
            }
            const entries = query.kind === "search" ? this.#searchPage({ ...query.options, limit }, offset, family)
                : query.kind === "bbox" ? this.#bboxPage({ ...query.options, limit }, offset, family)
                    : this.#eligiblePage(this.#active, entry => entry, checkFilters(query.options ?? {}), offset, limit, family);
            return Object.freeze(entries.map(entry => ({ station: this.#station(entry) })));
        });
    }

    /** The entry of an active Station of this release; null, an unknown station or another release's Station is
     * invalid_argument, as for attribution. */
    #ownEntry(station: unknown, what: string): IndexEntry {
        const e = station instanceof Station && station._from(this) ? this.#byId.get(station.station_id) : undefined;
        if (!e) {
            throw new InvalidArgumentError(`${what} needs a Station of release ${this.datestamp}; got ${station instanceof Station ? `${station.station_id}, which is not one` : JSON.stringify(station)}`);
        }
        return e;
    }

    #attributionEntry(s: unknown): IndexEntry {
        if (!(s instanceof Station) || !s._from(this)) {
            throw new InvalidArgumentError(`attribution needs Stations of release ${this.datestamp}; got ${s instanceof Station ? `${s.station_id} from another release` : JSON.stringify(s)}`);
        }
        const e = this.#byId.get(s.station_id);
        if (!e) throw new InvalidArgumentError(`station ${s.station_id} is not an active station of release ${this.datestamp}`);
        return e;
    }

    /** The reference station of a subordinate station, or null. */
    referenceStation(station: Station): Station | null {
        this.#open();
        const e = this.#ownEntry(station, "referenceStation");
        if (!e.reference_station_id) return null;
        return this._activeStation(e.reference_station_id);
    }

    /** The subordinate stations of a reference station, ordered by station_id. */
    subordinatesOf(station: Station): readonly Station[] {
        this.#open();
        const l = [...this.#subs.get(this.#ownEntry(station, "subordinatesOf").station_id) ?? []].sort((a, b) => cmp(a.station_id, b.station_id));
        return this.#hinting(() => {
            this.#source.hint?.(this.#recordOffsets(l), BATCH_RECORDS);
            return Object.freeze(l.map((e) => this.#station(e)));
        });
    }

    /**
     * The licences of a station's reference chain. The walk follows reference_station_id through
     * at most 16 links (the kind rule). It takes the offsets licence of each station on the path, and the
     * licence of the first recommended set it reaches, where it stops. A loop or a missing station ends the walk:
     * the load has checked the links.
     */
    #chainLicences(start: IndexEntry): string[] {
        const out: string[] = [];
        const seen = new Set<string>([start.station_id]);
        let e = start;
        let links = 0;
        while (e.type === "subordinate" && (e.reference_station_id !== null || e.offsets_licence_id !== null)) {
            if (e.offsets_licence_id) out.push(e.offsets_licence_id);
            if (links === MAX_LINKS) break;
            const ref = e.reference_station_id === null ? undefined : this.#byId.get(e.reference_station_id);
            if (!ref || seen.has(ref.station_id)) break;
            links++;
            seen.add(ref.station_id);
            if (ref.recommended_licence_id) {
                out.push(ref.recommended_licence_id);
                break;
            }
            e = ref;
        }
        return out;
    }

    /**
     * The attribution text for the given stations, or for the whole release: "Tidal constants: OpenTideConstants
     * {D}, {ident}.", then the per-set licences (Sources) and the non-commercial notice. The header states no licence
     * for the data. An empty list is the whole release. A station that is not an active Station of this release
     * (null, unknown, removed, from another release) is invalid_argument, never skipped.
     */
    attribution(stations?: readonly (Station | null)[] | null): string {
        this.#open();
        let ids: Set<string>;
        const co = this.#effective !== null;
        if (stations === undefined || stations === null || (Array.isArray(stations) && stations.length === 0)) {
            // with commercial_only, only the commercial licences
            ids = new Set(this.#licences.filter((l) => !co || l.commercial_use).map((l) => l.licence_id));
        } else {
            validateAttributionList(stations);
            ids = new Set();
            for (const s of stations) this.#addAttribution(ids, s);
        }
        return this.#formatAttribution(ids);
    }

    #addAttribution(ids: Set<string>, station: Station | null): void {
        const e = this.#attributionEntry(station);
        for (const wrapper of this.#stored(e).subordinate_offset_alternatives ?? []) {
            for (const id of this.#tideSourceLicences(e, wrapper.offsets)) ids.add(id);
        }
        if (this.#effective !== null) {
            // the licences of the station's tide source
            for (const id of this.#tideSourceLicences(e)) ids.add(id);
            return;
        }
        if (e.recommended_licence_id) ids.add(e.recommended_licence_id);
        for (const id of this.#chainLicences(e)) ids.add(id);
    }

    #formatAttribution(ids: ReadonlySet<string>): string {
        const parts: string[] = [];
        const seen = new Set<string>();
        for (const id of [...ids].sort(cmp)) {
            const l = this.licence(id);
            // the load checks every licence reference; a licence missing here is never dropped from the attribution text
            if (!l) throw new InvalidReleaseError(`licence ${id} does not resolve`);
            if (l.provider === null) {
                // no provider: the attribution alone, never merged with another entry
                parts.push(l.attribution ?? "");
                continue;
            }
            if (seen.has(l.provider)) continue;
            seen.add(l.provider);
            parts.push(`${l.provider}: ${l.attribution ?? ""}`);
        }
        const ident = this.concept_doi ? `doi:${this.concept_doi}` : `https://data.opentideconstants.org/OTC_${this.datestamp}.json`;
        const head = `Tidal constants: OpenTideConstants ${this.datestamp}, ${ident}.`;
        // an empty scope: the dataset header alone
        if (ids.size === 0) return head;
        let text = `${head} Sources: ${parts.join("; ")}`;
        // the non-commercial notice: once, then one entry per non-commercial licence in scope,
        // by licence_id; a null provider gives the licence_id
        const nc = [...ids].sort(cmp).map((id) => this.licence(id)).filter((l): l is Licence => l !== null && !l.commercial_use);
        if (nc.length > 0) {
            text += `. Non-commercial use only: ${nc.map((l) => `${l.provider ?? l.licence_id} (${l.spdx ?? ""}, ${l.terms_url ?? ""})`).join("; ")}`;
        }
        return text;
    }
}

/** @internal Build the index of an eager document's stations. */
export function indexStations(header: ReleaseHeader, docs: readonly Json[]): IndexEntry[] {
    const convs = new Set(header.conventions.map((c) => str(c, "convention_id") ?? ""));
    const lics = new Set(header.licences.map((l) => str(l, "licence_id") ?? ""));
    const entries = docs.map((d, i) => indexDoc(d, header, i, 0, convs, lics));
    checkLinks(entries);
    resolveKinds(entries);
    return entries;
}

/** @internal Sort datestamps newest first. */
export function newestFirst(ds: Iterable<string>): string[] {
    return [...ds].sort((a, b) => compareDatestamps(b, a));
}

const FALLBACK_REASONS = ["time_base_disputed","time_base_unresolved","refused_fit","short_record_uncalibrated","short_record_long_period","published_full_list","reliability_withheld","licence_reading","datum_gate_failed","not_in_otc_input","historical_offsets"] as const;

const QC_FLAGS = ["time_base","broken_record","microtidal","non_tidal_signal","short_record","sibling_disagreement","carried_over","fallback:time_base_disputed","fallback:time_base_unresolved","fallback:refused_fit","fallback:short_record_uncalibrated","fallback:short_record_long_period","fallback:published_full_list","fallback:reliability_withheld","fallback:licence_reading","fallback:datum_gate_failed","fallback:not_in_otc_input","fallback:historical_offsets"] as const;

const SOURCE_ROLES = ["gauge_station","published_harmonic_record","model","reference"] as const;

const SOURCE_DISPOSITIONS = ["metadata_only","not_fitted","licence_restricted","unavailable","retained"] as const;

const HISTORICAL_PROFILES: Readonly<Record<string, string>> = {
    'noaa-2020-atlantic-table2-2513': 'b1e50c3627bc23655796779d408e5e6a64118ad067c8a1b7aaf3bac4aadcd160',
    'noaa-2020-pacific-table2-517': 'd852f7cc264fd813be51c05fabf7d1981b2db4965a3648da94c0a2dedc5ec185',
};
/** @internal */
export function fallbackOf(d: JsonObject | null): Fallback | null {
    if (!d) return null;
    return Object.freeze({ reason: en(d['reason'], FALLBACK_REASONS) ?? 'other', basis: str(d, 'basis') ?? '',
        otc_finding: str(d, 'otc_finding') ?? '', preferred_set_id: str(d, 'preferred_set_id'), raw: d });
}
/** @internal */
export function qcFlagOf(d: JsonObject): QcFlag {
    return Object.freeze({flag: en(d['flag'], QC_FLAGS), reason: str(d, 'reason'), values: qcValues(d['values'])});
}
/** @internal */
export function sourceRecordOf(d: JsonObject, release: Release): SourceRecord {
    return Object.freeze({source: str(d,'source') ?? '', source_version: str(d,'source_version') ?? '',
        source_record_id: str(d,'source_record_id') ?? '', role: en(d['role'],SOURCE_ROLES) ?? 'other',
        disposition: en(d['disposition'],SOURCE_DISPOSITIONS) ?? 'other', detail: str(d,'detail') ?? '',
        licence_id: str(d,'licence_id'), upstream_licence_id: str(d,'upstream_licence_id'),
        published_set_ids: Object.freeze(arr(d,'published_set_ids').filter((v): v is string => typeof v === 'string')),
        provenance: obj(d,'provenance') ?? Object.freeze({}), original_metadata: obj(d,'original_metadata') ?? Object.freeze({}),
        original_harmonics: obj(d,'original_harmonics'), licence: release.licence(str(d,'licence_id') ?? ''),
        upstreamLicence: release.licence(str(d,'upstream_licence_id') ?? ''), raw: d });
}
function checkSourceRecords(doc: JsonObject): void {
    const records = doc['source_records'];
    const fail = (field: string): never => { throw new InvalidReleaseError(`station ${String(doc['station_id'])}: invalid source record ${field}`); };
    if (records !== undefined && (!Array.isArray(records) || records.length === 0)) fail('source_records');
    for (const d of objects(doc,'source_records')) {
        for (const k of ['source','source_version','source_record_id','role','disposition']) {
            if (typeof d[k] !== 'string' || !d[k]) fail(k);
        }
        if (Object.hasOwn(d,'detail') && (typeof d['detail'] !== 'string' || !d['detail'])) fail('detail');
        for (const k of ['licence_id','upstream_licence_id']) if (d[k] !== undefined && d[k] !== null && typeof d[k] !== 'string') fail(k);
        if (!Object.hasOwn(d,'licence_id') || !Array.isArray(d['published_set_ids']) || !d['published_set_ids'].every(v => typeof v === 'string')) fail('required fields');
        const p = obj(d,'provenance');
        if (!p || !Array.isArray(p['input_sha256']) || !p['input_sha256'].every(v => typeof v === 'string') || typeof p['inventory_sha256'] !== 'string') fail('provenance');
        if (Object.hasOwn(d,'original_metadata') && !isObject(d['original_metadata'])) fail('original_metadata');
        const h = d['original_harmonics'];
        if (h !== undefined && h !== null) {
            if (!isObject(h)) fail('original_harmonics');
            if (isObject(h)) {
                for (const k of ['format','amplitude_unit','amplitude_unit_basis','phase_unit','phase_convention','amplitude_uncertainty_unit','amplitude_uncertainty_unit_basis']) {
                    if (h[k] !== undefined && h[k] !== null && typeof h[k] !== 'string') fail(k);
                }
                if (h['columns'] !== undefined && h['columns'] !== null && (!Array.isArray(h['columns']) || !h['columns'].every(v => typeof v === 'string'))) fail('columns');
                if (h['rows'] !== undefined && (!Array.isArray(h['rows']) || !h['rows'].every(r => Array.isArray(r) && r.every(c => typeof c === 'string')))) fail('rows');
                for (const annotation of objects(h,'annotations')) {
                    if (annotation['row'] !== undefined && annotation['row'] !== null && !(typeof annotation['row'] === 'number' && Number.isFinite(annotation['row']) && Number.isInteger(annotation['row']))) fail('annotation.row');
                    for (const k of ['reason','detail']) if (annotation[k] !== undefined && annotation[k] !== null && typeof annotation[k] !== 'string') fail(`annotation.${k}`);
                }
                if (h['annotations'] !== undefined && h['annotations'] !== null && (!Array.isArray(h['annotations']) || !h['annotations'].every(isObject))) fail('annotations');
            }
        }
    }
}
/** Source-bound profiles, not a general licence to admit arbitrary historical offsets. */
function checkHistoricalOffsets(d: JsonObject): void {
    const flag = objects(d,'qc_flags').some(f => f['flag'] === 'fallback:historical_offsets');
    if (!Object.hasOwn(d,'offset_id') && obj(d,'fallback')?.['reason'] !== 'historical_offsets' && !flag) return;
    const fail = (key: string): never => { throw new InvalidReleaseError(`invalid historical subordinate_offsets.${key}`); };
    const id = str(d,'offset_id');
    const expected = id === null ? undefined : HISTORICAL_PROFILES[id];
    if (!expected) fail('offset_id');
    const text = (v: Json | undefined) => typeof v === 'string' && v.trim().length > 0;
    const digest = (v: Json | undefined) => typeof v === 'string' && /^[a-f0-9]{64}$/.test(v);
    const hashes = (v: Json | undefined) => Array.isArray(v) && v.length > 0 && v.every(digest) && new Set(v).size === v.length;
    try { if (historicalSha256(historicalProjection(d)) !== expected) fail('profile'); } catch { fail('profile'); }
    if (!text(d['licence_id'])) fail('licence_id');
    const flags = objects(d,'qc_flags');
    if (flags.length !== 1 || flags[0]?.['flag'] !== 'fallback:historical_offsets' || (Object.hasOwn(flags[0] ?? {},'reason') && !text(flags[0]?.['reason']))) fail('qc_flags');
    const f = obj(d,'fallback');
    if (!f || f['reason'] !== 'historical_offsets' || (Object.hasOwn(f,'basis') && !text(f['basis'])) || (Object.hasOwn(f,'otc_finding') && !text(f['otc_finding'])) || Object.hasOwn(f,'preferred_set_id')) fail('fallback');
    const v = obj(d,'vintage');
    if (!v) fail('vintage');
    const equivalence = v?.['reference_2020_equivalence'];
    if (!['not_checked','matched_at_publisher_precision','disagrees'].includes(String(equivalence))) fail('reference_2020_equivalence');
    if (equivalence === 'not_checked' ? Object.hasOwn(v ?? {},'reference_2020_equivalence_sha256') : !digest(v?.['reference_2020_equivalence_sha256'])) fail('reference_2020_equivalence_sha256');
    const p = obj(d,'provenance');
    if (!p) fail('provenance');
    if (!hashes(p?.['input_sha256']) || (Object.hasOwn(p ?? {},'acceptance_report_sha256') && !digest(p?.['acceptance_report_sha256']))) fail('provenance evidence');
    for (const key of ['id_crosswalk','reference_binding']) {
        const actual = obj(p,key);
        if (!actual || !hashes(actual['evidence_sha256'])) fail(`provenance.${key}`);
    }
    try { if (!text(p?.['raw_values_json']) || !isObject(JSON.parse(String(p?.['raw_values_json'])))) fail('raw_values_json'); }
    catch { fail('raw_values_json'); }
}

function canonicalJson(v: Json | undefined): string | undefined {
    if (isObject(v)) return JSON.stringify(Object.fromEntries(Object.keys(v).sort().map(k => [k, JSON.parse(canonicalJson(v[k]) ?? "null")])));
    if (Array.isArray(v)) return JSON.stringify(v.map(x => JSON.parse(canonicalJson(x) ?? "null")));
    return JSON.stringify(v);
}

const predictionTables=new WeakMap<Release,Map<string,AstroTable>>();
/** @internal Shared historical reference compatibility, after table validation. */
export function requireHistoricalTableCompatibility(table:AstroTable,convention:Convention):void {
    if(str(table._raw,'v0_model')!==convention.v0_model||(convention.tables_sha256!==null&&str(table._raw,'tables_sha256')!==convention.tables_sha256))
        throw new X.UnsupportedConventionError(`astro table ${str(table._raw,'astro_table_id')} is incompatible with convention ${convention.convention_id}`);
}
/** @internal Shared astronomical metadata lookup; no computational engine dependency. */
export function predictionAstroTable(release:Release,id:string|null=null):AstroTable|null {
    const metadata=release._header;
    if(id!==null&&typeof id!=='string')throw new X.InvalidArgumentError('astro table id must be a string');
    if(id===null)id=release.conventions.map(c=>str(c.raw,'astro_table_id')).find(v=>v!==null)??null;
    if(id===null)return null;
    let cache=predictionTables.get(release);if(!cache){cache=new Map();predictionTables.set(release,cache);}
    const hit=cache.get(id);if(hit)return hit;
    const raw=objects(metadata,'astro_tables').find(t=>t['astro_table_id']===id);if(!raw)return null;
    const table=new AstroTable(raw);cache.set(id,table);return table;
}
/** @internal Shared station validation for metadata and native prediction. */
export function predictionStation(release:Release,station:Station|string):Station {
    void release._header;
    if(typeof station==='string')return release.requireStation(station);
    if(!(station instanceof Station))throw new X.InvalidArgumentError('station must be a Station or station id');
    const actual=release._activeStation(station.station_id);
    if(!actual||JSON.stringify(actual.raw)!==JSON.stringify(station.raw))throw new X.InvalidArgumentError('station is not from this release');
    return actual;
}
/** @internal Shared option validation for metadata and native prediction. */
export function predictionOptions(setId:string|null|undefined,datum:string|null|undefined=null,binNumber:number|null|undefined=null):void {
    if(setId!==null&&setId!==undefined&&typeof setId!=='string')throw new X.InvalidArgumentError('setId must be a string');
    if(datum!==null&&datum!==undefined&&typeof datum!=='string')throw new X.InvalidArgumentError('datum must be a string');
    if(binNumber!==null&&binNumber!==undefined&&(typeof binNumber!=='number'||!Number.isInteger(binNumber)||binNumber<1||binNumber>Number.MAX_SAFE_INTEGER))throw new X.InvalidArgumentError('binNumber must be an integer from 1 to 2^53 - 1');
}
function datumInfo(setId:string|null,d:JsonObject|null):DatumInfo {
    const named=obj(d,'named')??{},basis=obj(d,'basis'),chartId=str(d,'chart_datum'),chart=chartId===null?null:num(named,chartId),levels:DatumLevel[]=[];
    for(const key of Object.keys(named).sort()){const b=obj(basis,key),control=obj(b,'control'),value=num(named,key) as number,epoch=str(b,'epoch');levels.push(new DatumLevel({key,value_m:value,above_chart_m:chart===null?null:value-chart,kind:str(b,'kind'),method:str(b,'method') as string,source_name:str(b,'source_name'),epoch:epoch?{name:epoch}:obj(b,'epoch'),data_span:obj(b,'data_span'),control_station_id:str(control,'station_id'),control_set_id:str(control,'set_id'),control_source_id:str(control,'source_id'),uncertainty_m:num(b,'uncertainty_m'),uncertainty_basis:str(b,'uncertainty_basis'),flags:arr(b,'flags').filter((v):v is string=>typeof v==='string'),fallback:obj(b,'fallback')}));}
    return new DatumInfo({set_id:setId,zero:str(d,'zero'),zero_name:str(d,'zero_name'),chart_datum:chartId,msl_offset_m:num(d,'msl_offset_m'),levels});
}
function predictionDatums(release:Release,input:Station|string,opts:prediction.DatumOptions={}):DatumInfo|readonly DatumInfo[]|null {
    const station=predictionStation(release,input);predictionOptions(opts.setId);const all=validateAllSets(opts.allSets);
    const off=obj(station.raw,'subordinate_offsets');
    if(all){const infos=station.constantSets({includeNoConstants:true}).map(s=>datumInfo(s.set_id,retainedDatum(release,station,s)));
        if(off){const effective=retainedDatum(release,station,null,off);if(Object.values(obj(effective,'basis')??{}).some(b=>isObject(b)&&b['_retained']))infos.push(datumInfo(null,effective));}
        return Object.freeze(infos);}
    const constants=predictionChosen(release,station,opts.setId);if(constants)return datumInfo(constants.set_id,retainedDatum(release,station,constants));return off?datumInfo(null,retainedDatum(release,station,null,off)):null;
}

function predictionDatumSources(release:Release,input:Station|string,opts:Pick<prediction.DatumOptions,'setId'>):DatumSources {
    const station=predictionStation(release,input);predictionOptions(opts.setId);
    const selected=predictionChosen(release,station,opts.setId),sets=objects(station.raw,'constant_sets'),sources=objects(station.raw,'source_records');
    const declarations:DatumDeclaration[]=[],alternative_paths:DatumAlternativePath[]=[];
    const owner=(model:JsonObject)=>{
        const matches=sources.filter(source=>{
            const name=str(source,'source'),predictionSource=name==='gesla'?'gesla-fit':name==='ticon'?'ticon-4':name;
            return predictionSource===model['source']&&['source_record_id','source_version','source_model'].every(key=>model[key]===source[key])&&arr(source,'published_set_ids').includes(model['set_id']??null);
        });
        return matches.length===1?matches[0]??null:null;
    };
    const keyPath=(base:string,key:string)=>`${base}[${JSON.stringify(key)}]`;
    const declare=(scope:DatumDeclaration['scope'],setId:string|null,raw:JsonObject,field_path:string,candidate:Json,sourceOwner:JsonObject|null=null):void=>{
        if(opts.setId!=null&&(scope==='offset'||scope==='set'&&setId!==opts.setId))return;
        const attribution=scope==='set'?sourceOwner:raw;
        declarations.push({scope,set_id:setId,source:str(raw,'source'),source_record_id:str(raw,'source_record_id'),source_version:str(raw,'source_version'),disposition:str(attribution,'disposition'),licence_id:str(raw,'licence_id'),upstream_licence_id:str(raw,'upstream_licence_id'),published_set_ids:arr(attribution,'published_set_ids').filter((value):value is string=>typeof value==='string'),field_path,candidate,provenance:obj(raw,'provenance')??obj(sourceOwner,'provenance')});
    };
    for(const [index,source] of sources.entries()){
        const prefix=`$["source_records"][${index}]`;
        for(const [candidateIndex,candidate] of arr(source,'retained_datums').entries()){
            if(!isObject(candidate))continue;
            const id=str(candidate,'set_id'),model=id===null?null:sets.find(set=>set['set_id']===id);
            const binding=obj(candidate,'input_binding');
            const bound=id!==null&&id.length>0&&model!==undefined&&model!==null&&owner(model)===source&&(!Object.hasOwn(candidate,'source_record_id')||candidate['source_record_id']===source['source_record_id'])&&(!binding||!Object.hasOwn(binding,'set_id')||binding['set_id']===id);
            declare(bound?'set':'station',bound?id:null,source,`${prefix}["retained_datums"][${candidateIndex}]`,candidate,bound?source:null);
        }
        const metadata=obj(source,'original_metadata'),metadataPath=`${prefix}["original_metadata"]`;
        const emit=(raw:JsonObject|null,path:string,segments:readonly string[]):void=>{
            let value:Json=raw??null;
            for(const key of segments){value=isObject(value)?value[key]??null:null;path=keyPath(path,key);}
            if(value!==null)declare('station',null,source,path,value);
        };
        const decode=(key:string):Json=>{const value=metadata?.[key];if(typeof value!=='string')return null;try{return JSON.parse(value) as Json;}catch{return null;}};
        emit(metadata,metadataPath,['DATUM INFORMATION']);
        emit(metadata,metadataPath,['source_header','DATUM INFORMATION']);
        const originalRow=decode('original_row_json');
        if(isObject(originalRow))emit(originalRow,`${metadataPath}["original_row_json"]::json`,['DATUM INFORMATION']);
        for(const key of ['datum_elevation_cm','msl_above_datum_cm','msl_elevation_cm'])emit(metadata,metadataPath,['source_parsed_harmonics','station',key]);
        const models=decode('harmonic_models_json');
        if(Array.isArray(models))for(const segments of [['datum'],['source_observations','declared_input','measurement','datum']])
            for(const [modelIndex,model] of models.entries())if(isObject(model))emit(model,`${metadataPath}["harmonic_models_json"]::json[${modelIndex}]`,segments);
    }
    const qualifications=(model:JsonObject,path:string):{field_path:string;value:Json}[]=>{
        const values:{field_path:string;value:Json}[]=[],seen=new Set<string>();
        const add=(field_path:string,value:Json|undefined):void=>{
            if(value==null||Array.isArray(value)&&value.length===0||isObject(value)&&Object.keys(value).length===0||value==='')return;
            const identity=field_path+'\n'+JSON.stringify(value);if(seen.has(identity))return;seen.add(identity);values.push({field_path,value});
        };
        if(model['qc_status']!=='ok')add(keyPath(path,'qc_status'),model['qc_status']);
        for(const key of ['qc_flags','fallback','vintage'])add(keyPath(path,key),model[key]);
        const datum=obj(model,'datum'),datumPath=keyPath(path,'datum');
        for(const key of ['flags','limitations','reliability','fallback'])add(keyPath(datumPath,key),datum?.[key]);
        const basis=obj(datum,'basis');
        for(const key of Object.keys(basis??{}).sort(cmp)){
            const row=obj(basis,key),base=keyPath(keyPath(datumPath,'basis'),key);
            if(row?.['kind']!=='published')add(keyPath(base,'kind'),row?.['kind']);
            for(const field of ['flags','limitations','reliability','fallback'])add(keyPath(base,field),row?.[field]);
        }
        const source=owner(model);
        if(source&&source['disposition']!=='retained')add(`$["source_records"][${sources.indexOf(source)}]["disposition"]`,source['disposition']);
        const licences=arr(release._header,'licences');
        for(const key of ['licence_id','upstream_licence_id']){
            const index=licences.findIndex(row=>isObject(row)&&typeof model[key]==='string'&&row['licence_id']===model[key]),licence=licences[index];
            if(isObject(licence)&&licence['commercial_use']!==true)add(`$release["licences"][${index}]["commercial_use"]`,licence['commercial_use']);
        }
        return values;
    };
    for(const [index,model] of sets.entries()){
        const id=str(model,'set_id'),datum=obj(model,'datum'),path=`$["constant_sets"][${index}]`;
        if(datum)declare('set',id,model,`${path}["datum"]`,datum,owner(model));
        alternative_paths.push({kind:'set',set_id:id,offset_id:null,reference_station_id:null,chart_datum:str(datum,'chart_datum'),datum,qualifications:qualifications(model,path)});
    }
    const offsets=obj(station.raw,'subordinate_offsets');
    const appendOffsets=(route:JsonObject,path:string,offset_id:string|null):void=>{
        const datum=obj(route,'datum');
        if(datum)declare('offset',null,route,`${path}["datum"]`,datum);
        alternative_paths.push({kind:'offset',set_id:null,offset_id,reference_station_id:str(route,'reference_station_id'),chart_datum:str(datum,'chart_datum'),datum,qualifications:qualifications(route,path)});
    };
    if(offsets){
        const reference=str(offsets,'reference_station_id');
        appendOffsets(offsets,'$["subordinate_offsets"]',str(offsets,'offset_id')??(reference===null?null:`${station.station_id}/subordinate-offsets/${reference}`));
    }
    for(const [index,wrapper] of arr(station.raw,'subordinate_offset_alternatives').entries())if(isObject(wrapper)){
        const route=obj(wrapper,'offsets');
        if(route)appendOffsets(route,`$["subordinate_offset_alternatives"][${index}]["offsets"]`,str(wrapper,'offset_id'));
    }
    const raw=obj(selected?.raw??offsets,'datum'),chart=str(raw,'chart_datum'),basis=chart===null?null:obj(obj(raw,'basis'),chart),limitations:string[]=[];
    const addLimit=(value:Json|undefined):void=>{if(typeof value==='string'&&value.length>0&&!limitations.includes(value))limitations.push(value);};
    const addLimits=(datum:JsonObject|null):void=>{
        for(const key of ['flags','limitations'])for(const value of arr(datum,key))addLimit(value);
        for(const value of arr(obj(datum,'reliability'),'limitations'))addLimit(value);
        addLimit(obj(datum,'fallback')?.['reason']);
    };
    addLimits(raw);if(basis?.['kind']!=='published')addLimit(basis?.['kind']);addLimits(basis);
    const bound=chart!==null&&chart.length>0&&(selected?num(obj(raw,'named'),chart)!==null&&(num(raw,'msl_offset_m')!==null||str(raw,'zero')==='harmonic_mean'):offsets!==null&&str(raw,'zero')==='chart_datum');
    let prediction_binding:DatumPredictionBinding;
    if(!bound){
        if(selected?.source==='fes2022'&&selected.source_type==='model')addLimit('model_zero_not_bound_to_chart_datum');
        prediction_binding={chart_datum:null,status:'unbound',limitations};
    }
    else prediction_binding={chart_datum:chart,status:limitations.length?'qualified':'bound',limitations};
    return deepFreeze({station_id:station.station_id,selected_set_id:selected?.set_id??null,prediction_binding,declarations,alternative_paths});
}
/** @internal Original default/boolean phase, after station and prediction options. */
export function validateAllSets(value:boolean|undefined):boolean {
    const all=value===undefined?false:value;if(typeof all!=='boolean')throw new X.InvalidArgumentError('allSets must be a boolean');return all;
}
const PREDICTION_ARGUMENTS = Symbol('private authentic prediction prerequisites');
type PredictionArguments = Extract<C.SelectedArguments, { member_id: 'Release.heights' | 'Release.heights_at' | 'Release.extremes' | 'Release.currents' | 'Release.current_events' | 'Release.datums' | 'Release.ranges' }>;
/** @internal Authentic native station prerequisite prepared outside primitive validate_operation_arguments. */
export interface PreparedPredictionArguments {
    readonly [PREDICTION_ARGUMENTS]: true;
    readonly receiver: Release;
    readonly request: PredictionArguments;
    readonly station: Station | null;
    readonly error: X.OpenTideConstantsError | null;
}
/** @internal Original native station resolution; no prediction/options/evaluation. */
export function preparePredictionArguments(receiver:Release,request:PredictionArguments):PreparedPredictionArguments {
    try {
        const station=predictionStation(receiver,request.arguments.station);
        return { [PREDICTION_ARGUMENTS]:true,receiver,request,station,error:null };
    } catch(error) {
        if(!(error instanceof X.OpenTideConstantsError))throw error;
        return { [PREDICTION_ARGUMENTS]:true,receiver,request,station:null,error };
    }
}
function predictionRanges(release:Release,input:Station|string,opts:prediction.RangeOptions={}):Ranges {
    const info=predictionDatums(release,input,opts),levels=info instanceof DatumInfo?info.levels:[];
    const difference=(a:string,b:string)=>{const high=levels.find(l=>l.key===a),low=levels.find(l=>l.key===b);if(!high||!low||high.value_m==null||low.value_m==null||high.kind===null||high.kind!==low.kind||JSON.stringify(high.epoch)!==JSON.stringify(low.epoch))return null;return high.value_m-low.value_m;};return new Ranges({mn:difference('mhw','mlw'),gt:difference('mhhw','mllw'),dhq:difference('mhhw','mhw'),dlq:difference('mlw','mllw')});
}
/** @internal Shared set selection for metadata and prediction. */
export function predictionChosen(release:Release,station:Station,setId:string|null|undefined):ConstantSet|null {
    if(setId===null||setId===undefined){
        const effective=stationPredictionRecommendations.get(station);
        return effective===undefined?station.recommendedSet:effective;
    }
    const constants=station.constantSet(setId);if(!constants)throw new X.InvalidArgumentError(`setId ${setId} is not a set of ${station.station_id}`);
    if(release._commercialOnly&&(!constants.licence.commercial_use||release._commercialBasis==='strict'&&constants.fallback?.reason==='licence_reading'))throw new X.InvalidArgumentError(`commercial_only refuses set_id ${setId}`);return constants;
}

/** @internal Exact existing validation-only phase. */
export function validateConstantSetsOptions(options: ConstantSetsOptions = {}) {
    if (options === null || typeof options !== "object") throw new InvalidArgumentError("options must be an object");
    const inc = options.includeNoConstants ?? false;
    if (typeof inc !== "boolean") throw new InvalidArgumentError("includeNoConstants must be a boolean");
    return inc;
}

/** @internal Exact existing validation-only phase. */
export function validateSearchOptions(options: SearchOptions) {
    if (options === null || typeof options !== "object") throw new InvalidArgumentError("search needs an options object with name");
    const f = checkFilters(options);
    const limit = checkLimit(options.limit);
    const match = options.match ?? null;
    if (match !== null && match !== "exact") throw new InvalidArgumentError(`match must be "exact"; got ${JSON.stringify(match)}`);
    if (typeof options.name !== "string") throw new InvalidArgumentError("name must be a string");
    const q = foldName(options.name);
    if (q === "") throw new InvalidArgumentError("the query is empty");
    return { f, limit, match, q };
}

/** @internal Exact existing validation-only phase. */
export function validateBboxOptions(options: BboxOptions) {
    if (options === null || typeof options !== "object") throw new InvalidArgumentError("bbox needs an options object");
    const south = checkNumber(options.south, "south", -90, 90);
    const west = checkNumber(options.west, "west", -180, 180);
    const north = checkNumber(options.north, "north", -90, 90);
    const east = checkNumber(options.east, "east", -180, 180);
    if (south > north) throw new InvalidArgumentError("south must not exceed north");
    return { south, west, north, east, limit: checkLimit(options.limit), f: checkFilters(options) };
}

/** @internal Exact existing validation-only phase. */
export function validateNearOptions(options: NearOptions) {
    if (options === null || typeof options !== "object") throw new InvalidArgumentError("near needs an options object");
    const lat = checkNumber(options.lat, "lat", -90, 90);
    const lon = checkNumber(options.lon, "lon", -180, 180);
    const radius = checkNumber(options.radiusKm, "radiusKm", 0, Infinity);
    const limit = checkLimit(options.limit);
    const f = checkFilters(options);
    return { lat, lon, radius, limit, f };
}

/** @internal Exact existing validation-only phase. */
export function validateNearestOptions(options: NearestOptions) {
    if (options === null || typeof options !== "object") throw new InvalidArgumentError("nearest needs an options object");
    const lat = checkNumber(options.lat, "lat", -90, 90);
    const lon = checkNumber(options.lon, "lon", -180, 180);
    const max = options.maxKm === undefined || options.maxKm === null ? null : checkNumber(options.maxKm, "maxKm", 0, Infinity);
    return { lat, lon, max, f: checkFilters(options) };
}

/** @internal Exact existing RecordSpan field phase. */
export function recordSpanOf(span: JsonObject, setId: string): RecordSpan {
    return Object.freeze({
        start: checkedTime(span["start"], `record_span.start of set ${setId}`),
        end: checkedTime(span["end"], `record_span.end of set ${setId}`), good_samples: num(span, "good_samples"),
    });
}

/** @internal Exact existing Nearby fields; query and owner resolution remain with the caller. */
export function nearbyOf(station: Station, distance_km: number): Nearby<Station> {
    return Object.freeze({ station, distance_km });
}

/** @internal Exact existing Stats fields; counts remain with the caller. */
export function statsOf(type: Stats['type'], kind: Stats['kind'], country: Stats['country'], source: Stats['source'], qc_status: Stats['qc_status']): Stats {
    return Object.freeze({ type, kind, country, source, qc_status });
}

/** @internal Exact existing Datum field phase. */
export function datumOf(datum: JsonObject): Datum {
    return Object.freeze({
        msl_offset_m: num(datum, "msl_offset_m"),
        named: Object.freeze(Object.fromEntries(Object.entries(obj(datum, "named") ?? {}).filter((e): e is [string, number] => typeof e[1] === "number"))),
    });
}

/** @internal Exact existing SubordinateOffsets field phase. */
export function subordinateOffsetsOf(off: JsonObject, stationId?: string): SubordinateOffsets {
    return Object.freeze({
        offset_id: stationId === undefined ? str(off, "offset_id") : subordinateOffsetId(stationId,off), source: str(off, "source"), source_type: en(off["source_type"], SOURCE_TYPES),
        source_version: str(off, "source_version"), source_record_id: str(off, "source_record_id"), qc_status: en(off["qc_status"], QC_STATUSES),
        qc_flags: Object.freeze(objects(off, "qc_flags").map(qcFlagOf)), fallback: fallbackOf(obj(off, "fallback")),
        vintage: historicalVintageOf(off),
        provenance: historicalProvenanceOf(off),
        reference_station_id: str(off, "reference_station_id"),
        time_offset_high_min: num(off, "time_offset_high_min"), time_offset_low_min: num(off, "time_offset_low_min"),
        height_offset_high: num(off, "height_offset_high"), height_offset_low: num(off, "height_offset_low"),
        height_adjusted_type: en(off["height_adjusted_type"], ["R", "A"] as const) as HeightAdjustedType | Other | null,
        licence_id: str(off, "licence_id"),
    });
}

/** @internal Existing retained historical alias; admission belongs to the original caller. */
export function historicalVintageOf(off: JsonObject): HistoricalOffsetVintage | null {
    if (!Object.hasOwn(off, "offset_id")) return null;
    const vintage = obj(off, "vintage");
    if (vintage === null) return null;
    return Object.freeze({ ...vintage, reference_2020_equivalence_sha256: str(vintage, "reference_2020_equivalence_sha256") }) as unknown as HistoricalOffsetVintage;
}

/** @internal Existing retained historical alias; admission belongs to the original caller. */
export function historicalProvenanceOf(off: JsonObject): HistoricalOffsetProvenance | null {
    if (!Object.hasOwn(off, "offset_id")) return null;
    return obj(off, "provenance") as unknown as HistoricalOffsetProvenance | null;
}

/** @internal Exact existing DroppedConstituent field phase. */
export function droppedConstituentOf(d: JsonObject): DroppedConstituent {
    return Object.freeze({
        name: str(d, "name"),
        dropped_reason: en(d["dropped_reason"], ["rayleigh", "noise", "long_period_rule", "non_tidal_rule", "convention", "other"] as const),
        detail: val(d, "detail"),
    });
}

/** @internal Exact existing Provenance field phase; cache remains with the owner. */
export function provenanceOf(p: JsonObject): Provenance {
    const b = obj(p, "build");
    return Object.freeze({
        build: b === null ? null : buildOf(b), adapter_version: str(p, "adapter_version"),
        input_sha256: val(p, "input_sha256"), selection_reason: str(p, "selection_reason"),
        decision: val(p, "decision"), carried_from_release: str(p, "carried_from_release"), raw: p,
    });
}

/** @internal Exact existing Convention field phase. */
export function conventionOf(c: JsonObject): Convention {
    return Object.freeze({
        convention_id: str(c, "convention_id") ?? "",
        phase_reference: en(c["phase_reference"], ["greenwich_utc", "local"] as const),
        utc_offset_hours: num(c, "utc_offset_hours"), v0_model: str(c, "v0_model"),
        nodal_handling: en(c["nodal_handling"], ["f_u_at_prediction", "none"] as const),
        nodal_formula_ids: val(c, "nodal_formula_ids"), constituent_table_version: str(c, "constituent_table_version"),
        tables_sha256: str(c, "tables_sha256"), canary: val(c, Object.hasOwn(c, "canary") ? "canary" : "validation"), raw: c,
    });
}

/** @internal Exact existing Licence field phase. */
export function licenceOf(l: JsonObject): Licence {
    return Object.freeze({
        licence_id: str(l, "licence_id") ?? "", spdx: str(l, "spdx"), provider: str(l, "provider"),
        citation: str(l, "citation"), attribution: str(l, "attribution"), url: str(l, "url"),
        commercial_use: l["commercial_use"] === true, restriction: str(l, "restriction"), terms_url: str(l, "terms_url"), raw: l,
    });
}

/** @internal Exact existing Tombstone field phase; lookup/cache remain with the owner. */
export function tombstoneOf(raw: JsonObject, e: IndexEntry): Tombstone {
    return Object.freeze({
        station_id: e.station_id, name: str(raw, "name"),
        status: en(raw["status"], ["active", "removed"] as const) ?? "other",
        removed_in: str(raw, "removed_in"),
        removed_reason: en(raw["removed_reason"], ["merged", "duplicate"] as const),
        merged_into: str(raw, "merged_into"), detail: str(raw, "detail"), raw,
    });
}
