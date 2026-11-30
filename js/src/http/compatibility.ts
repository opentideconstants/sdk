import { OpenTideConstantsError, type Release, type Station, type StationFilters, type DatumInfo, type HeightWindowOptions,
    type CurrentWindowOptions, type CurrentSeries, type CurrentEventList } from "../index.js";
import { queryPublicStations, resolvePublicStationId, strictPublicPredictionOwner, type PublicStationQuery } from "../release.js";
import { arr, isObject, num, str, type JsonObject } from "../json.js";
import { encodePredictionRights, encodeStationRights, type PublicRights } from "./public-rights.js";

type Family = "tides" | "currents";
type Operation = "timeline" | "extremes" | "events";
type BasePlan = { family: Family; query: URLSearchParams };

export type CompatibilityPlan =
    | (BasePlan & { kind: "compat-openapi" })
    | (BasePlan & { kind: "compat-stations" })
    | (BasePlan & { kind: "compat-station"; segments: string[] })
    | (BasePlan & { kind: "compat-prediction"; operation: Operation; segments: string[]; now: Date });

const DAY_MS = 86_400_000;
const MAX_DAYS = 31;
const INTERVAL_S = 600;
const DATUM_CODES = new Set([
    "CRD_OFFSET", "DHQ", "DLQ", "DTL", "GT", "GUVD04", "HAT", "HWI", "LAT", "LLWLT", "LWI", "MHHW", "MHW",
    "MHWN", "MHWS", "MLLW", "MLW", "MLWN", "MLWS", "MN", "MSL", "MTL", "NAVD88", "NLLW", "NMVD03",
    "NN2000", "PRVD02", "STND", "TLT", "VIVD09",
]);

export class CompatibilityError extends Error {
    constructor(readonly status: number, readonly code: string, message: string, readonly field?: string) {
        super(message);
    }
}

function licenceRestricted(): CompatibilityError {
    return new CompatibilityError(451, "licence_restricted", "The selected prediction or its reference does not support strict commercial use.");
}

export function commercialPredictionError(error: unknown): unknown {
    if (error instanceof OpenTideConstantsError && (error.code === "invalid_argument" || error.code === "reference_unavailable")
        && error.message.startsWith("commercial_only refuses ")) return licenceRestricted();
    return error;
}

function allowsCommercialPrediction(rights: PublicRights): boolean {
    return rights.sets.length > 0 && rights.sets.every(set => !set.noncommercial);
}

export function commercialPredictionRights(rights: PublicRights, strict: boolean): PublicRights {
    if (strict && !allowsCommercialPrediction(rights)) throw licenceRestricted();
    return rights;
}

function invalid(field: string, message: string): never {
    throw new CompatibilityError(400, "invalid_argument", message, field);
}

function tideDatum(value: string | null): string {
    if (value === null) return "chart";
    const code = value.toUpperCase();
    if (code === "CD") return "chart";
    return DATUM_CODES.has(code) ? code.toLowerCase() : value;
}

export function compatibilityPlan(request: Request, now: Date): CompatibilityPlan | null {
    const { pathname, searchParams: query } = new URL(request.url);
    const [family, ...segments] = pathname.slice(1).split("/");
    if (request.method !== "GET" || (family !== "tides" && family !== "currents")) return null;
    if (segments.length === 1 && segments[0] === "openapi.json") return { kind: "compat-openapi", family, query };
    if (segments.length === 1 && segments[0] === "stations") return { kind: "compat-stations", family, query };
    const operations = family === "tides" ? ["timeline", "extremes"] : ["timeline", "events"];
    if (segments.length === 1 && operations.includes(segments[0])) {
        return { kind: "compat-prediction", family, operation: segments[0] as Operation, segments: [], query, now };
    }
    if (segments[0] !== "stations") return null;
    const tail = segments.at(-1) ?? "";
    if ((segments.length === 3 || segments.length === 4) && operations.includes(tail)) {
        return { kind: "compat-prediction", family, operation: tail as Operation, segments: segments.slice(1, -1), query, now };
    }
    return segments.length === 2 || segments.length === 3
        ? { kind: "compat-station", family, segments: segments.slice(1), query } : null;
}

function segment(raw: string, field: string): string {
    let decoded: string;
    try { decoded = decodeURIComponent(raw); }
    catch { return invalid(field, field + " is not valid URL encoding"); }
    if (decoded === "" || /[\s/\\\x00-\x1f\x7f]/.test(decoded)) return invalid(field, field + " is malformed");
    return decoded;
}

function stationRef(segments: string[], family: Family): { source?: string; id: string; bin?: number } {
    const raw = segment(segments.at(-1) ?? "", "id");
    const source = segments.length === 2 ? segment(segments[0], "source") : undefined;
    const depth = raw.indexOf("@");
    if (depth < 0) return { source, id: raw };
    const suffix = raw.slice(depth + 1);
    const bin = Number(suffix);
    if (family !== "currents" || depth === 0 || !/^\d+$/.test(suffix) || !Number.isSafeInteger(bin)) {
        return invalid("id", "id has a malformed current bin");
    }
    return { source, id: raw.slice(0, depth), bin };
}

function numeric(query: URLSearchParams, field: string, low: number, high: number, required = false): number | undefined {
    const raw = query.get(field);
    if (raw === null) {
        if (required) return invalid(field, field + " is required");
        return undefined;
    }
    const value = raw.trim() === "" ? NaN : Number(raw);
    if (!Number.isFinite(value) || value < low || value > high) return invalid(field, field + " is out of range");
    return value;
}

function date(query: URLSearchParams, field: string, fallback: Date): Date {
    const value = query.get(field);
    if (value === null) return fallback;
    if (!/^\d{4}-\d{2}-\d{2}(?:T\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2}))?$/i.test(value)) {
        return invalid(field, field + " must be an ISO 8601 date or timestamp with an explicit offset");
    }
    const result = new Date(value);
    const [year, month, day] = value.slice(0, 10).split("-").map(Number);
    const check = new Date(0);
    check.setUTCFullYear(year, month - 1, day);
    if (Number.isNaN(result.getTime()) || check.getUTCFullYear() !== year || check.getUTCMonth() + 1 !== month || check.getUTCDate() !== day) {
        return invalid(field, field + " is not a valid date");
    }
    return result;
}

function position(query: URLSearchParams, required = false): { lat: number; lon: number } | null {
    const lat = numeric(query, "latitude", -90, 90, required || query.has("longitude"));
    const lon = numeric(query, "longitude", -180, 180, required || query.has("latitude"));
    return lat === undefined || lon === undefined ? null : { lat, lon };
}

function bounds(raw: string): { west: number; south: number; east: number; north: number } {
    const values = raw.split(",");
    const [west, south, east, north] = values.map(Number);
    if (values.length !== 4 || values.some(v => v.trim() === "" || !Number.isFinite(Number(v)))
        || Math.abs(west) > 180 || Math.abs(east) > 180 || Math.abs(south) > 90 || Math.abs(north) > 90 || south > north) {
        return invalid("bbox", "bbox requires valid west,south,east,north bounds");
    }
    return { west, south, east, north };
}

export function page(query: URLSearchParams, field: string): { limit: number; offset: number; size: number } {
    const limit = numeric(query, field, 1, 100) ?? 10;
    const offset = numeric(query, "cursor", 0, Number.MAX_SAFE_INTEGER - 101) ?? 0;
    if (!Number.isInteger(limit)) return invalid(field, field + " must be an integer");
    if (!Number.isInteger(offset)) return invalid("cursor", "cursor must be an integer");
    return { limit, offset, size: limit + 1 };
}

export function filters(query: URLSearchParams, family?: Family): StationFilters {
    const type = query.get("type");
    if (type !== null && type !== "reference" && type !== "subordinate") return invalid("type", "type must be reference or subordinate");
    const kind = family === undefined ? query.get("kind") : null;
    if (kind !== null && kind !== "tide" && kind !== "current") return invalid("kind", "kind must be tide or current");
    const bool = (key: string): boolean | undefined => {
        const value = query.get(key);
        if (value === null) return undefined;
        if (value !== "true" && value !== "false") return invalid(key, key + " must be true or false");
        return value === "true";
    };
    return {
        type, kind, country: query.get("country"), source: query.get("source"),
        includeFlagged: bool("include_flagged"), includeFallback: bool("include_fallback"),
    };
}

function currentBins(station: Station): number[] {
    const numbers = new Set<number>();
    const add = (rows: readonly unknown[]): void => {
        for (const row of rows) {
            if (!isObject(row)) continue;
            const n = num(row, "bin");
            if (n !== null) numbers.add(n);
        }
    };
    for (const set of station.constantSets()) {
        if (set.quantity === "current" && (set.qc_status === "ok" || set.qc_status === "flagged")) add(arr(set.raw, "current_bins"));
    }
    add(arr(station.raw, "current_offsets"));
    return [...numbers].sort((a, b) => a - b);
}

function servesFamily(station: Station, family: Family): boolean {
    if (family === "currents") return station.isCurrent || currentBins(station).length > 0 || providerRestricted(station);
    return station.isTide || station.subordinateOffsets !== null;
}

function providerRestricted(station: Station): boolean {
    return station.source_records.some(record => record.disposition === "licence_restricted"
        && (record.source === "chs-iwls" || record.source === "chs-current-metadata"));
}

function unavailable(station: Station): string {
    return providerRestricted(station) ? "Predictions require the source provider; this release contains station metadata only."
        : "This release has no usable prediction model for this station.";
}

function optional<K extends string, V extends string | number>(key: K, value: V | null): { [P in K]?: V } {
    return value === null ? {} : { [key]: value } as { [P in K]?: V };
}

function stationBody(release: Release, station: Station, family: Family, detail: boolean, depth?: number, distance?: number,
    evaluated?: { rights: PublicRights; current: JsonObject | null }) {
    const set = station.recommendedSet;
    const otc = encodeStationRights(release, station);
    const inventoryRight = set === null ? otc.sets[0] : otc.sets.find(row => row.role === "available" && row.set_id === set.set_id);
    const licence = evaluated === undefined
        ? set?.licence ?? (otc.sets[0] ? release.licence(otc.sets[0].licence_id) : null)
        : evaluated.rights.sets[0] ? release.licence(evaluated.rights.sets[0].licence_id) : null;
    const source = evaluated === undefined ? set?.source : evaluated.rights.sets[0]?.source;
    const bins = family === "currents" ? currentBins(station) : [];
    const primary = num(station.raw, "default_current_bin") ?? bins[0];
    const predictions = family === "currents" ? bins.length > 0
        : (set !== null && (set.qc_status === "ok" || set.qc_status === "flagged")) || station.subordinateOffsets !== null;
    const requestedSetId = evaluated?.rights.selection?.requested_set_id ?? undefined;
    const datumSetId = evaluated?.rights.sets.find(row => row.role === "selected" && row.set_id === requestedSetId)?.set_id;
    const info = detail && family === "tides" ? release.datums(station, { setId: datumSetId }) : null;
    const datum: DatumInfo | null = info !== null && "levels" in info ? info : null;
    const currentRow = evaluated === undefined
        ? [...arr(set?.raw, "current_bins"), ...arr(station.raw, "current_offsets")]
            .filter(isObject).find(row => num(row, "bin") === (depth ?? primary))
        : evaluated.current;
    const id = depth === undefined || depth === primary ? station.station_id : station.station_id + "@" + depth;
    return {
        id, name: station.name, latitude: station.lat, longitude: station.lon, country: station.country,
        ...optional("region", str(station.raw, "region")), ...optional("continent", str(station.raw, "continent")),
        timezone: station.timezone, type: station.type,
        ...(licence && { license: { type: licence.spdx ?? licence.licence_id,
            commercial_use: evaluated === undefined ? inventoryRight?.noncommercial === false : allowsCommercialPrediction(evaluated.rights),
            ...optional("url", licence.url), ...optional("notes", licence.restriction) }, attribution: licence.attribution ?? licence.citation }),
        predictions, ...(!predictions && { unavailable: unavailable(station) }),
        ...(family === "currents" && { bins: [...bins].sort((a, b) => Number(b === primary) - Number(a === primary) || a - b)
            .map(n => n === primary ? { id: station.station_id } : { id: station.station_id + "@" + n, bin: n }) }),
        ...(distance !== undefined && { distance }),
        ...(detail && source && { source: { id: source, name: licence?.provider ?? source, ...optional("url", licence?.url ?? null) } }),
        ...(datum && { ...optional("defaultDatum", datum.chart_datum), datums: Object.fromEntries(datum.levels.map(row => [row.key, row.value_m])) }),
        ...(detail && family === "currents" && { kind: "current", current: {
            ...optional("flood_direction", num(currentRow, "mean_flood_dir_deg")),
            ...optional("ebb_direction", num(currentRow, "mean_ebb_dir_deg")),
        } }),
        otc,
    };
}

export interface CompatibilityReply {
    body: unknown;
    stations: Station[];
    prediction?: PublicRights;
    next?: number;
    superseded?: string;
}

function currentPredictionRow(station: Station, result: CurrentSeries | CurrentEventList): JsonObject | null {
    if (result.reference_station_id !== null) {
        return arr(station.raw, "current_offsets").filter(isObject).find(row => num(row, "bin") === result.bin_number
            && str(row, "reference_station_id") === result.reference_station_id && num(row, "reference_bin") === result.reference_bin) ?? null;
    }
    const set = result.set_id === null ? null : station.constantSet(result.set_id);
    return arr(set?.raw, "current_bins").filter(isObject).find(row => num(row, "bin") === result.bin_number) ?? null;
}

function discover(release: Release, family: Family, query: URLSearchParams, f: StationFilters): CompatibilityReply {
    const paging = page(query, "maxResults");
    const point = position(query);
    const radius = numeric(query, "maxDistance", 0, 20_100);
    const name = query.get("query");
    const bbox = query.get("bbox");
    const mode = family === "currents" ? "current" : "tide";
    let request: PublicStationQuery;
    if (name !== null && name.trim() !== "") {
        const exact = resolvePublicStationId(release, name);
        const unfiltered = [f.country, f.type, f.source].every(value => value === null)
            && f.includeFlagged === undefined && f.includeFallback === undefined;
        const station = exact.kind === "found" && unfiltered ? release.station(exact.stationId) : null;
        if (station && servesFamily(station, family)) {
            return paging.offset === 0 ? { body: [stationBody(release, station, family, false)], stations: [station] } : { body: [], stations: [] };
        }
        request = { kind: "search", options: { ...f, name }, family: mode };
    } else if (bbox !== null) request = { kind: "bbox", options: { ...f, ...bounds(bbox) }, family: mode };
    else if (point !== null) request = { kind: "near", options: { ...f, ...point, radiusKm: radius ?? 20_100 }, family: mode };
    else request = { kind: "list", options: f, family: mode };
    const hits = queryPublicStations(release, request, paging.offset, paging.size);
    const rows = hits.slice(0, paging.limit);
    return { body: rows.map(hit => stationBody(release, hit.station, family, false, undefined, hit.distance_km)),
        stations: rows.map(hit => hit.station), next: hits.length > paging.limit ? paging.offset + paging.limit : undefined };
}

export async function executeCompatibility(plan: CompatibilityPlan, release: Release): Promise<CompatibilityReply> {
    const { family, query } = plan;
    const f = filters(query, family);
    if (plan.kind === "compat-stations") return discover(release, family, query, f);
    if (plan.kind === "compat-openapi") throw new Error("OpenAPI routing does not need a release cursor");
    const commercial = query.get("commercial_only");
    const strict = plan.kind === "compat-prediction" && commercial === "true";
    if (strict) release = strictPublicPredictionOwner(release);
    let depth: number | undefined, superseded: string | undefined, selected: Station | null, distance: number | undefined;
    if (plan.segments.length > 0) {
        const ref = stationRef(plan.segments, family);
        const resolved = resolvePublicStationId(release, ref.id, ref.source);
        if (resolved.kind === "ambiguous") throw new CompatibilityError(400, "ambiguous_station_id", "Specify a source or canonical OTC station ID.", "id");
        selected = resolved.kind === "found" ? release.station(resolved.stationId) : null;
        if (resolved.kind === "found") superseded = resolved.superseded;
        depth = ref.bin;
        if (selected !== null && (!servesFamily(selected, family) || (depth !== undefined && !currentBins(selected).includes(depth)))) selected = null;
    } else {
        const point = position(query, true);
        const near = point === null ? undefined : queryPublicStations(release, { kind: "near",
            family: family === "currents" ? "current" : "tide",
            options: { ...f, ...point, radiusKm: numeric(query, "maxDistance", 0, 20_100) ?? 20_100 } }, 0, 1)[0];
        selected = near?.station ?? null;
        distance = near?.distance_km;
    }
    if (selected === null) throw new CompatibilityError(404, "station_not_found", "No admitted station matches the request.");
    const station = selected;
    if (plan.kind === "compat-station") return { body: stationBody(release, station, family, true, depth, distance), stations: [station], superseded };
    if (providerRestricted(station) && !stationBody(release, station, family, true, depth, distance).predictions) {
        throw new CompatibilityError(451, "provider_restricted", unavailable(station));
    }

    const start = date(query, "start", plan.now);
    const end = date(query, "end", new Date(start.getTime() + 7 * DAY_MS));
    if (end.getTime() <= start.getTime() || end.getTime() - start.getTime() > MAX_DAYS * DAY_MS) {
        return invalid("end", "end must follow start by at most " + MAX_DAYS + " days");
    }
    // The native stop is exclusive. Extend one second to include an aligned end,
    // then clip any sub-second rounding admitted by the native time axis.
    const stop = new Date(end.getTime() + 1_000);
    const setId = query.get("set_id") ?? undefined;
    const offsetId = query.get("offset_id") ?? undefined;
    const profile = query.get("profile") ?? undefined;
    if (profile !== undefined && profile !== "observed-best" && profile !== "official") return invalid("profile", "profile must be observed-best or official");
    if (commercial !== null && commercial !== "true" && commercial !== "false") return invalid("commercial_only", "commercial_only must be true or false");
    const common = { ...(distance === undefined ? {} : { distance }),
        ...(superseded === undefined ? {} : { superseded_station_id: superseded }) };
    const reply = (result: Parameters<typeof encodePredictionRights>[2], options: Parameters<typeof encodePredictionRights>[3],
        fields: Record<string, unknown>): CompatibilityReply => {
        const otc = commercialPredictionRights(encodePredictionRights(release, station, result, options), strict);
        const current = "bin_number" in result ? currentPredictionRow(station, result) : null;
        return { stations: [station], prediction: otc, body: {
            station: stationBody(release, station, family, true, depth, distance, { rights: otc, current }), ...common, ...fields,
            ...optional("floodDirection", num(current, "mean_flood_dir_deg")),
            ...optional("ebbDirection", num(current, "mean_ebb_dir_deg")), otc,
        } };
    };
    const unitsValue = query.get("units");
    if (family === "tides") {
        if (unitsValue !== null && unitsValue !== "meters" && unitsValue !== "feet") return invalid("units", "units must be meters or feet");
        const units = unitsValue ?? "meters";
        const datum = tideDatum(query.get("datum"));
        const opts: Omit<HeightWindowOptions, "stepS"> = { start, stop, setId, offsetId, profile, datum, units };
        if (plan.operation === "timeline") {
            const result = await release.heights(station, { ...opts, stepS: INTERVAL_S });
            return reply(result, opts, { datum: result.datum_name, units,
                timeline: result.items.filter(row => row.time <= end).map(row => ({
                    time: row.time.toISOString(), hour: (row.time.getTime() - (result.items[0]?.time.getTime() ?? start.getTime())) / 3_600_000, level: row.height,
                })) });
        }
        const result = await release.extremes(station, opts);
        return reply(result, opts, { datum: result.datum_name, units,
            extremes: result.items.filter(row => row.time <= end).map(row => ({
                time: row.time.toISOString(), level: row.height, high: row.type === "high", low: row.type === "low",
                label: row.type === "high" ? "High" : "Low",
            })) });
    }
    if (unitsValue !== null && unitsValue !== "knots" && unitsValue !== "m/s") return invalid("units", "units must be knots or m/s");
    const units = unitsValue ?? "knots";
    const opts: Omit<CurrentWindowOptions, "stepS"> = { start, stop, setId, profile, units, binNumber: depth };
    if (plan.operation === "timeline") {
        const result = await release.currents(station, { ...opts, stepS: INTERVAL_S });
        return reply(result, opts, { units,
            timeline: result.items.filter(row => row.time <= end).map(row => ({ time: row.time.toISOString(),
                hour: (row.time.getTime() - (result.items[0]?.time.getTime() ?? start.getTime())) / 3_600_000, speed: row.velocity_major,
                magnitude: row.speed, ...optional("direction", row.direction_deg) })) });
    }
    const result = await release.currentEvents(station, opts);
    return reply(result, opts, { units,
        events: result.items.filter(row => row.time <= end).map(row => ({ time: row.time.toISOString(),
            kind: row.type === "max_flood" ? "maxFlood" : row.type === "max_ebb" ? "maxEbb" : "slack", type: row.type,
            speed: row.velocity, ...optional("direction", row.direction_deg) })) });
}
