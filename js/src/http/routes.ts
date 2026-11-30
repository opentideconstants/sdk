import {
    InvalidArgumentError, OpenTideConstantsError,
    type OpenTideConstants, type Release, type Station,
    type HeightSeries, type ExtremeList, type CurrentSeries, type CurrentEventList,
} from "../index.js";
import document from "./openapi.json" with { type: "json" };
import { publicPredictionAttribution, queryPublicStations, strictPublicPredictionOwner, type PublicStationQuery } from "../release.js";
import { commercialPredictionError, commercialPredictionRights, compatibilityPlan, CompatibilityError, executeCompatibility, filters, page, type CompatibilityPlan } from "./compatibility.js";
import { encodePredictionRights, encodeStationRights, type PublicRights } from "./public-rights.js";
export { encodePredictionRights, encodeStationRights, type PublicRights } from "./public-rights.js";
import { planNativeRoute, planPrediction, planStations, type NativeRoutePlan, type PredictionOperation } from "./plan.js";

export interface RouteContext {
    getClient(): Promise<OpenTideConstants>;
    now?(): Date;
}

/** @internal Choose a pinned owner for the plan; the Worker may suspend for a station row. */
export interface PlannedRouteContext {
    getRelease(): Promise<Release>;
    defer?(error: unknown): boolean;
}

/** @internal Shared route planning entry used by both execution environments. */
export function planRoute(request: Request, now = new Date()): RoutePlan | null {
    const { pathname, searchParams } = new URL(request.url);
    if (request.method === "OPTIONS") {
        return planRoute(new Request(request.url), now) === null ? null : { kind: "preflight" };
    }
    const compat = compatibilityPlan(request, now);
    if (compat !== null) return compat;
    if (request.method !== "GET") return null;
    if (pathname === "/release" || pathname === "/licences") return { kind: "native-release" };
    const match = /^\/stations\/([^/]+)\/datums$/.exec(pathname);
    try {
        if (match) return { kind: "native-datums", id: decodeURIComponent(match[1]), setId: searchParams.get("set_id") ?? undefined };
        if (pathname === "/stations") return nativeDiscovery(searchParams);
        const native = planNativeRoute(request);
        return native?.kind === "prediction" ? { ...native, commercial: searchParams.get("commercial_only") } : native;
    } catch (error) {
        if (error instanceof URIError) return { kind: "native-invalid" };
        throw error;
    }
}

type RoutePlan = (NativeRoutePlan & { commercial?: string | null }) | CompatibilityPlan | { kind: "preflight" | "native-invalid" | "native-release" }
    | { kind: "native-datums"; id: string; setId: string | undefined }
    | { kind: "native-discovery"; query: URLSearchParams; route: ReturnType<typeof planStations> };

function nativeDiscovery(query: URLSearchParams): RoutePlan {
    return { kind: "native-discovery", query, route: planStations(query) };
}

/** Apply the same public header contract to transport- and router-produced responses. */
export function applyCors(response: Response): Response {
    const headers = new Headers(response.headers);
    headers.set("Access-Control-Allow-Origin", "*");
    headers.set("Access-Control-Allow-Methods", "GET, OPTIONS");
    headers.set("Access-Control-Allow-Headers", "Accept, Content-Type, User-Agent");
    headers.set("Access-Control-Expose-Headers", "OTC-Release, Link, Retry-After, Attribution, DATESTAMP");
    const stamp = headers.get("DATESTAMP");
    if (stamp !== null && !headers.has("OTC-Release")) headers.set("OTC-Release", stamp);
    return new Response(response.body, { status: response.status, statusText: response.statusText, headers });
}

type Prediction = HeightSeries | ExtremeList | CurrentSeries | CurrentEventList;

// The encodings below expose the public SDK result fields.
// Preserve native SDK fields and attach HTTP-only metadata at the route boundary.
function encStation(station: Station) {
    return {
        station_id: station.station_id, name: station.name, country: station.country,
        lat: station.lat, lon: station.lon, type: station.type, kind: station.kind,
        timezone: station.timezone, aliases: station.aliases, status: station.status,
        is_reference: station.isReference, is_subordinate: station.isSubordinate,
        is_tide: station.isTide, is_current: station.isCurrent,
        recommended_set_id: station.recommendedSet?.set_id ?? null,
        ...(station.recommended_is_fallback === null ? {} : {
            recommended_is_fallback: station.recommended_is_fallback,
        }),
    };
}

function encPrediction(result: Prediction, units: boolean) {
    const names = [
        "station_id", "timezone", "method", "set_id", "convention_id", "astro_table_id",
        "requested_profile", "resolved_profile", "selection_status", "selection_evidence", "source",
        "reference_station_id", "reference_bin", "datum", "datum_name", "datum_kind",
        "datum_uncertainty_m", "bin_number", "omitted_event_types", "tz", "tz_version",
        "release", "algorithm",
    ];
    const fields = Object.fromEntries(Object.entries(result));
    return {
        ...Object.fromEntries(names.map(key => [key, fields[key] === undefined ? null : fields[key]])),
        ...(units ? { units: result.units } : {}),
        items: result.items.map(item => ({
            ...Object.fromEntries(Object.entries(item).filter(([key]) => key !== "units").map(([key, value]) => [
                key, key === "time" ? item.time.toISOString().replace(/\.\d{3}Z$/, "Z") : value,
            ])),
            ...(units ? {
                units: item.units,
                ...("height" in item ? { height: item.height } :
                    "velocity" in item ? { velocity: item.velocity } : {
                        velocity_major: item.velocity_major,
                        velocity_minor: item.velocity_minor,
                        speed: item.speed,
                    }),
            } : {}),
        })),
    };
}

function finite(value: unknown): unknown {
    if (typeof value === "number") {
        if (Number.isNaN(value)) return null;
        if (!Number.isFinite(value)) throw new RangeError(`the SDK returned ${value}, which JSON cannot carry`);
        return value;
    }
    if (typeof value === "bigint" || typeof value === "symbol" || typeof value === "function") {
        throw new TypeError(`the runner cannot encode a ${typeof value} as JSON`);
    }
    if (value === undefined) throw new TypeError("the SDK gave no value (undefined)");
    if (Array.isArray(value)) return Array.from(value, finite);
    if (value !== null && typeof value === "object") {
        if (![Object.prototype, null].includes(Object.getPrototypeOf(value))) {
            throw new TypeError(`the runner cannot encode a ${value.constructor?.name ?? "object"} as JSON`);
        }
        return Object.fromEntries(Object.entries(value).map(([key, entry]) => [key, finite(entry)]));
    }
    return value;
}

function encError(error: unknown) {
    if (!(error instanceof OpenTideConstantsError)) {
        const name = error instanceof Error ? error.constructor.name : typeof error;
        return { ok: false, error: {
            code: `uncaught:${name}`,
            message: "The request could not be completed.",
        } };
    }
    const fields = Object.fromEntries(Object.entries(error).filter(([key, value]) =>
        ["url", "status", "file", "expected", "actual", "path", "removed", "constituent",
            "first_year", "last_year", "missing", "zone", "reference_station_id"].includes(key)
        && value !== null && value !== undefined));
    if ("tombstone" in error && error.tombstone !== null) {
        const tombstone = error.tombstone;
        if (typeof tombstone !== "object") throw new TypeError("the SDK gave no tombstone");
        const values = Object.fromEntries(Object.entries(tombstone));
        fields.tombstone = Object.fromEntries(
            ["station_id", "name", "status", "removed_in", "removed_reason", "merged_into", "detail"]
                .map(key => [key, values[key]]),
        );
    }
    return { ok: false, error: { code: error.code, message: error.message, fields: finite(fields) } };
}

function metadata(release: Release | undefined, stations?: readonly (Station | null)[], rights?: PublicRights): HeadersInit {
    if (release === undefined) return {};
    const attribution = rights === undefined ? release.attribution(stations)
        : publicPredictionAttribution(release, rights.sets.map(set => set.licence_id));
    return {
        Attribution: encodeURIComponent(attribution),
        DATESTAMP: release.datestamp, "OTC-Release": release.datestamp,
    };
}

interface ReplyMetadata {
    stations: (Station | null)[];
    rights?: PublicRights;
}

async function reply(context: PlannedRouteContext, strict: boolean,
    run: (release: Release, selected: ReplyMetadata) => Promise<unknown> | unknown): Promise<Response> {
    let release: Release | undefined;
    const selected: ReplyMetadata = { stations: [] };
    try {
        release = await context.getRelease();
        const result = finite(await run(release, selected));
        return Response.json({ ok: true, result }, { headers: metadata(release, selected.stations, selected.rights) });
    } catch (cause) {
        if (context.defer?.(cause)) throw cause;
        const error = strict ? commercialPredictionError(cause) : cause;
        const known = error instanceof OpenTideConstantsError || error instanceof CompatibilityError;
        const code = known ? error.code : "internal_error";
        const status = error instanceof CompatibilityError ? error.status : known ? 400 : 500;
        const body = error instanceof CompatibilityError ? { ok: false, error: { code, message: error.message, fields: {} } } : encError(error);
        return Response.json({ ...body, otc: { code, release: release?.datestamp ?? null,
            ...(status === 451 && error instanceof Error ? { restriction: error.message } : {}) } },
            { status, headers: metadata(release, []) });
    }
}

function plannedContext(context: RouteContext): PlannedRouteContext {
    return { getRelease: async () => (await context.getClient()).release };
}

function requestQuery(request: Request): URLSearchParams {
    return new URL(request.url).searchParams;
}

/** @internal The installed server and bounded Worker run the same parsed plan. */
export async function executeRoute(plan: RoutePlan, context: PlannedRouteContext): Promise<Response> {
    return applyCors(await execute(plan, context));
}

async function compatibilityReply(plan: CompatibilityPlan, context: PlannedRouteContext): Promise<Response> {
    let release: Release | undefined;
    try {
        if (plan.kind === "compat-openapi") {
            const prefix = "/" + plan.family + "/";
            return Response.json({ ...document, paths: Object.fromEntries(Object.entries(document.paths).filter(([path]) => path.startsWith(prefix))) });
        }
        release = await context.getRelease();
        const result = await executeCompatibility(plan, release);
        const headers = new Headers(metadata(release, result.stations, result.prediction));
        if (result.next !== undefined) headers.set("Link", nextLink("/" + plan.family + "/stations", plan.query, result.next));
        const body = result.superseded === undefined || plan.kind !== "compat-station" ? result.body
            : { ...(result.body as Record<string, unknown>), superseded_station_id: result.superseded };
        return Response.json(finite(body), { headers });
    } catch (cause) {
        if (context.defer?.(cause)) throw cause;
        const error = plan.kind === "compat-prediction" && plan.query.get("commercial_only") === "true"
            ? commercialPredictionError(cause) : cause;
        const typed = error instanceof CompatibilityError || error instanceof OpenTideConstantsError;
        const message = typed ? error.message : "The request could not be completed.";
        const code = typed ? error.code : "internal_error";
        const status = error instanceof CompatibilityError ? error.status : typed ? 400 : 500;
        const errors = error instanceof CompatibilityError && error.field
            ? [{ path: error.field, message, errorCode: code }] : [];
        return Response.json({ message, ...(errors.length ? { errors } : {}), otc: { code, release: release?.datestamp ?? null,
            ...(status === 451 ? { restriction: message } : {}) } }, { status, headers: metadata(release, []) });
    }
}

function nextLink(path: string, query: URLSearchParams, next: number): string {
    const params = new URLSearchParams(query);
    params.set("cursor", String(next));
    return "<" + path + "?" + params.toString() + '>; rel="next"';
}

function encodeDatums(result: ReturnType<Release["datums"]>): unknown {
    if (result === null) return null;
    if (!("levels" in result)) return result.map(encodeDatums);
    return { ...result, levels: result.levels.map(level => ({ ...level })) };
}

async function execute(plan: RoutePlan, context: PlannedRouteContext): Promise<Response> {
    if (plan.kind === "preflight") return new Response(null, { status: 204 });
    if (plan.kind === "native-invalid") return Response.json({ ok: false, error: {
        code: "invalid_argument", message: "Malformed path segment", fields: {} } }, { status: 400 });
    if (plan.kind === "compat-openapi" || plan.kind === "compat-stations"
        || plan.kind === "compat-station" || plan.kind === "compat-prediction") return compatibilityReply(plan, context);
    if (plan.kind === "openapi") {
        let release: Release | undefined;
        try {
            release = await context.getRelease();
            return Response.json(document, { headers: metadata(release, []) });
        } catch (error) {
            if (context.defer?.(error)) throw error;
            return Response.json(encError(error), { status: 400, headers: metadata(release, []) });
        }
    }
    let link: string | undefined;
    const strict = plan.kind === "prediction" && plan.commercial === "true";
    const response = await reply(context, strict, async (release, headers) => {
        const selected = headers.stations;
        if (plan.kind === "native-release") {
            return { release: release.datestamp, concept_doi: release.concept_doi, zenodo_version_doi: release.zenodo_version_doi,
                citation: release.citation, licences: release.licences.map(({ raw: _raw, ...licence }) => licence) };
        }
        if (plan.kind === "native-datums") {
            const found = release.station(plan.id);
            if (found !== null) selected.push(found);
            const datums = found === null ? null : encodeDatums(release.datums(found, { setId: plan.setId }));
            const otc = found === null ? null : encodeStationRights(release, found, plan.setId === undefined ? undefined : [plan.setId]);
            if (plan.setId !== undefined && otc !== null) headers.rights = otc;
            return { station_id: found?.station_id ?? null, datums, otc };
        }
        if (plan.kind === "station") {
            const found = release.station(plan.id);
            if (found !== null) selected.push(found);
            return { station: found === null ? null : { ...encStation(found), otc: encodeStationRights(release, found) } };
        }
        if (plan.kind === "prediction") {
            if (strict) release = strictPublicPredictionOwner(release);
            const target = plan.target();
            const found = "id" in target ? release.station(target.id) : release.nearest(target.nearest)?.station ?? null;
            if (found === null) return { prediction: null };
            const { height, current, stepS, includeUnits } = plan.options();
            if (plan.commercial != null && plan.commercial !== "true" && plan.commercial !== "false") {
                throw new InvalidArgumentError("commercial_only must be true or false");
            }
            let result: Prediction;
            switch (plan.operation) {
                case "timeline": result = await release.heights(found, { ...height, stepS }); break;
                case "extremes": result = await release.extremes(found, height); break;
                case "currents": result = await release.currents(found, { ...current, stepS }); break;
                case "current-events": result = await release.currentEvents(found, current); break;
            }
            const otc = commercialPredictionRights(encodePredictionRights(release, found, result, "bin_number" in result ? current : height), strict);
            headers.rights = otc;
            return { prediction: { ...encPrediction(result, includeUnits), otc } };
        }
        if (plan.kind !== "native-discovery" && plan.kind !== "stations") throw new Error("Unrecognised discovery route");
        const query = plan.kind === "native-discovery" ? plan.query : new URLSearchParams();
        const discovery = (plan.kind === "native-discovery" ? plan.route : plan).discovery();
        const paging = page(query, "limit");
        const f = filters(query);
        const request: PublicStationQuery = discovery.kind === "list"
            ? { kind: "list", options: f }
            : discovery.kind === "near" ? { kind: "near", options: { ...discovery.options, ...f } }
            : discovery.kind === "search" ? { kind: "search", options: { ...discovery.options, ...f } }
            : { kind: "bbox", options: { ...discovery.options, ...f } };
        const hits = queryPublicStations(release, request, paging.offset, paging.size);
        if (hits.length > paging.limit) link = nextLink("/stations", query, paging.offset + paging.limit);
        const rows = hits.slice(0, paging.limit);
        selected.push(...rows.map(hit => hit.station));
        return { station_ids: rows.map(hit => hit.station.station_id),
            ...(discovery.kind === "near" && { distance_km: rows.map(hit => hit.distance_km) }),
            stations: rows.map(({ station }) => ({ station_id: station.station_id, otc: encodeStationRights(release, station) })) };
    });
    if (link !== undefined && response.ok) response.headers.set("Link", link);
    return response;
}

export async function openapi(_request: Request, context: RouteContext): Promise<Response> {
    return executeRoute({ kind: "openapi" }, plannedContext(context));
}

export async function stations(request: Request, context: RouteContext): Promise<Response> {
    return executeRoute(nativeDiscovery(requestQuery(request)), plannedContext(context));
}

export async function station(_request: Request, context: RouteContext, id: string): Promise<Response> {
    return executeRoute({ kind: "station", id }, plannedContext(context));
}

function nativePrediction(request: Request, operation: PredictionOperation, id?: string): RoutePlan {
    const query = requestQuery(request);
    return { ...planPrediction(query, operation, id), commercial: query.get("commercial_only") };
}

export async function stationExtremes(request: Request, context: RouteContext, id: string): Promise<Response> {
    return executeRoute(nativePrediction(request, "extremes", id), plannedContext(context));
}
export async function stationTimeline(request: Request, context: RouteContext, id: string): Promise<Response> {
    return executeRoute(nativePrediction(request, "timeline", id), plannedContext(context));
}
export async function positionExtremes(request: Request, context: RouteContext): Promise<Response> {
    return executeRoute(nativePrediction(request, "extremes"), plannedContext(context));
}
export async function positionTimeline(request: Request, context: RouteContext): Promise<Response> {
    return executeRoute(nativePrediction(request, "timeline"), plannedContext(context));
}
export async function stationCurrents(request: Request, context: RouteContext, id: string): Promise<Response> {
    return executeRoute(nativePrediction(request, "currents", id), plannedContext(context));
}
export async function stationCurrentEvents(request: Request, context: RouteContext, id: string): Promise<Response> {
    return executeRoute(nativePrediction(request, "current-events", id), plannedContext(context));
}

export async function handleRoute(request: Request, context: RouteContext): Promise<Response | null> {
    const plan = planRoute(request, context.now?.());
    return plan === null ? null : executeRoute(plan, plannedContext(context));
}
