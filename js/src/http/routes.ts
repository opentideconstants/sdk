import {
    OpenTideConstantsError,
    type OpenTideConstants, type Release, type Station,
    type HeightSeries, type ExtremeList, type CurrentSeries, type CurrentEventList,
} from "../index.js";
import document from "./openapi.json" with { type: "json" };
import { collectAttribution } from "../release.js";
import { planNativeRoute, planPrediction, planStations, type NativeRoutePlan } from "./plan.js";

export interface RouteContext {
    getClient(): Promise<OpenTideConstants>;
}

/** @internal Choose a pinned owner for the plan; the Worker may suspend for a station row. */
export interface PlannedRouteContext {
    getRelease(): Promise<Release>;
    defer?(error: unknown): boolean;
}

/** @internal Shared route planning entry used by both execution environments. */
export const planRoute = planNativeRoute;

type Prediction = HeightSeries | ExtremeList | CurrentSeries | CurrentEventList;

// The encodings below expose the public SDK result fields.
// HTTP adds metadata headers; it does not add fields to that wire body.
function encStation(station: Station | null): unknown {
    if (station === null) return null;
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

function encPrediction(result: Prediction, units: boolean): unknown {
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

function encError(error: unknown): unknown {
    if (!(error instanceof OpenTideConstantsError)) {
        const name = error instanceof Error ? error.constructor.name : typeof error;
        return { ok: false, error: {
            code: `uncaught:${name}`,
            message: String(error instanceof Error ? error.stack ?? error : error),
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

function metadata(release: Release | undefined, stations?: readonly (Station | null)[], attribution?: string): HeadersInit {
    if (release === undefined) return {};
    return {
        Attribution: encodeURIComponent(attribution ?? release.attribution(stations)),
        DATESTAMP: release.datestamp,
    };
}

async function reply(context: PlannedRouteContext, run: (release: Release, selected: (Station | null)[], setAttribution: (text: string) => void) => Promise<unknown> | unknown): Promise<Response> {
    let release: Release | undefined;
    let attribution: string | undefined;
    const selected: (Station | null)[] = [];
    try {
        release = await context.getRelease();
        return Response.json({ ok: true, result: finite(await run(release, selected, text => { attribution = text; })) }, { headers: metadata(release, selected, attribution) });
    } catch (error) {
        if (context.defer?.(error)) throw error;
        return Response.json(encError(error), { status: 400, headers: metadata(release, selected) });
    }
}

function plannedContext(context: RouteContext): PlannedRouteContext {
    return { getRelease: async () => (await context.getClient()).release };
}

function requestQuery(request: Request): URLSearchParams {
    return new URL(request.url).searchParams;
}

/** @internal The installed server and bounded Worker run the same parsed plan. */
export async function executeRoute(plan: NativeRoutePlan, context: PlannedRouteContext): Promise<Response> {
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
    return reply(context, async (release, selected, setAttribution) => {
        if (plan.kind === "station") {
            const found = release.station(plan.id);
            if (found !== null) selected.push(found);
            return { station: encStation(found) };
        }
        if (plan.kind === "prediction") {
            const target = plan.target();
            const found = "id" in target ? release.station(target.id) : release.nearest(target.nearest)?.station ?? null;
            if (found === null) return { prediction: null };
            selected.push(found);
            const { height, current, stepS, includeUnits } = plan.options();
            let result: Prediction;
            switch (plan.operation) {
                case "timeline": result = await release.heights(found, { ...height, stepS }); break;
                case "extremes": result = await release.extremes(found, height); break;
                case "currents": result = await release.currents(found, { ...current, stepS }); break;
                case "current-events": result = await release.currentEvents(found, current); break;
            }
            return { prediction: encPrediction(result, includeUnits) };
        }
        const discovery = plan.discovery();
        if (discovery.kind === "near") {
            const nearby = release.near(discovery.options);
            selected.push(...nearby.map(hit => hit.station));
            return { station_ids: nearby.map(hit => hit.station.station_id), distance_km: nearby.map(hit => hit.distance_km) };
        }
        if (discovery.kind === "search" || discovery.kind === "bbox") {
            const found = discovery.kind === "search" ? release.search(discovery.options) : release.bbox(discovery.options);
            selected.push(...found);
            return { station_ids: found.map(station => station.station_id) };
        }
        const station_ids: string[] = [];
        const attribution = collectAttribution(release);
        for (const found of release.iterStations()) {
            station_ids.push(found.station_id);
            attribution.add(found);
            if (discovery.limit !== undefined && station_ids.length === discovery.limit) break;
        }
        setAttribution(attribution.text());
        return { station_ids };
    });
}

export async function openapi(_request: Request, context: RouteContext): Promise<Response> {
    return executeRoute({ kind: "openapi" }, plannedContext(context));
}

export async function stations(request: Request, context: RouteContext): Promise<Response> {
    return executeRoute(planStations(requestQuery(request)), plannedContext(context));
}

export async function station(_request: Request, context: RouteContext, id: string): Promise<Response> {
    return executeRoute({ kind: "station", id }, plannedContext(context));
}

export async function stationExtremes(request: Request, context: RouteContext, id: string): Promise<Response> {
    return executeRoute(planPrediction(requestQuery(request), "extremes", id), plannedContext(context));
}
export async function stationTimeline(request: Request, context: RouteContext, id: string): Promise<Response> {
    return executeRoute(planPrediction(requestQuery(request), "timeline", id), plannedContext(context));
}
export async function positionExtremes(request: Request, context: RouteContext): Promise<Response> {
    return executeRoute(planPrediction(requestQuery(request), "extremes"), plannedContext(context));
}
export async function positionTimeline(request: Request, context: RouteContext): Promise<Response> {
    return executeRoute(planPrediction(requestQuery(request), "timeline"), plannedContext(context));
}
export async function stationCurrents(request: Request, context: RouteContext, id: string): Promise<Response> {
    return executeRoute(planPrediction(requestQuery(request), "currents", id), plannedContext(context));
}
export async function stationCurrentEvents(request: Request, context: RouteContext, id: string): Promise<Response> {
    return executeRoute(planPrediction(requestQuery(request), "current-events", id), plannedContext(context));
}

export async function handleRoute(request: Request, context: RouteContext): Promise<Response | null> {
    const plan = planRoute(request);
    return plan === null ? null : executeRoute(plan, plannedContext(context));
}
