import { InvalidArgumentError } from "../errors.js";
import type { CurrentOptions, HeightOptions } from "../predict/engine.js";
import type { BboxOptions, NearOptions, NearestOptions, SearchOptions } from "../types.js";

export type PredictionOperation = "extremes" | "timeline" | "currents" | "current-events";
type Discovery =
    | { kind: "list"; limit: number | undefined }
    | { kind: "search"; options: SearchOptions }
    | { kind: "near"; options: NearOptions }
    | { kind: "bbox"; options: BboxOptions };
type PredictionTarget = { id: string } | { nearest: NearestOptions };
interface PredictionOptions {
    height: HeightOptions & { start: Date; stop: Date };
    current: CurrentOptions & { start: Date; stop: Date };
    stepS: number | undefined;
    includeUnits: boolean;
}

export type NativeRoutePlan =
    | { readonly kind: "openapi" }
    | { readonly kind: "stations"; readonly discovery: () => Discovery }
    | { readonly kind: "station"; readonly id: string }
    | { readonly kind: "prediction"; readonly operation: PredictionOperation;
        readonly target: () => PredictionTarget; readonly options: () => PredictionOptions };

function once<T>(parse: () => T): () => T {
    let cached: { value: T } | undefined;
    return () => (cached ??= { value: parse() }).value;
}

function required(query: URLSearchParams, name: string): string {
    const value = query.get(name);
    if (value === null || value.trim() === "") throw new InvalidArgumentError(`${name} is required`);
    return value;
}

function number(query: URLSearchParams, name: string): number {
    return Number(required(query, name));
}

function timestamp(query: URLSearchParams, name: string): Date {
    const value = required(query, name);
    if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})$/i.test(value)) {
        throw new InvalidArgumentError(`${name} must be an ISO 8601 timestamp with an explicit offset`);
    }
    return new Date(value);
}

export function planStations(query: URLSearchParams): NativeRoutePlan & { kind: "stations" } {
    return Object.freeze({ kind: "stations", discovery: once<Discovery>(() => {
        const search = query.has("q"), bbox = query.has("bbox");
        const near = query.has("lat") || query.has("lon") || query.has("radius_km");
        if (Number(search) + Number(bbox) + Number(near) > 1) {
            throw new InvalidArgumentError("choose search, near or bbox");
        }
        const limit = query.has("limit") ? number(query, "limit") : undefined;
        if (near) return { kind: "near", options: {
            lat: number(query, "lat"), lon: number(query, "lon"), radiusKm: number(query, "radius_km"), limit,
        } };
        if (bbox) {
            const values = required(query, "bbox").split(",");
            if (values.length !== 4 || values.some(value => value.trim() === "")) {
                throw new InvalidArgumentError("bbox requires west,south,east,north");
            }
            const [west, south, east, north] = values.map(Number);
            return { kind: "bbox", options: { west, south, east, north, limit } };
        }
        if (search) return { kind: "search", options: { name: required(query, "q"), limit } };
        if (limit !== undefined && (!Number.isInteger(limit) || limit < 1)) {
            throw new InvalidArgumentError(`limit must be an integer of 1 or more, or null; got ${JSON.stringify(limit)}`);
        }
        return { kind: "list", limit };
    }) });
}

export function planPrediction(query: URLSearchParams, operation: PredictionOperation, id?: string): NativeRoutePlan & { kind: "prediction" } {
    return Object.freeze({ kind: "prediction", operation, target: once<PredictionTarget>(() => id !== undefined ? { id } : {
        nearest: {
            lat: number(query, "lat"), lon: number(query, "lon"),
            ...(query.has("radius_km") ? { maxKm: number(query, "radius_km") } : {}),
        },
    }), options: once<PredictionOptions>(() => {
        // Preserve native validation order. A missing station returns null before parsing the time window.
        const window = { start: timestamp(query, "from"), stop: timestamp(query, "to") };
        const units = query.get("units") ?? undefined;
        const stepS = query.has("step") ? number(query, "step") : undefined;
        if (operation === "timeline" && stepS === undefined) throw new InvalidArgumentError("timeline requires step in seconds");
        if ((operation === "extremes" || operation === "current-events") && stepS !== undefined) {
            throw new InvalidArgumentError("step applies to timeline and currents");
        }
        const current = operation === "currents" || operation === "current-events";
        if (current && query.has("datum")) throw new InvalidArgumentError("datum applies to height predictions");
        if (!current && query.has("bin")) throw new InvalidArgumentError("bin applies to current predictions");
        const setId = query.get("set_id") ?? undefined;
        const profile = (query.get("profile") ?? undefined) as HeightOptions["profile"];
        return {
            height: { ...window, datum: query.get("datum") ?? undefined, units: units as HeightOptions["units"], setId,
                offsetId: query.get("offset_id") ?? undefined, profile },
            current: { ...window, units: units as CurrentOptions["units"], setId, profile,
                ...(query.has("bin") ? { binNumber: number(query, "bin") } : {}) },
            stepS, includeUnits: query.has("units"),
        };
    }) });
}

export function planNativeRoute(request: Request): NativeRoutePlan | null {
    if (request.method !== "GET") return null;
    const { pathname: path, searchParams: query } = new URL(request.url);
    if (path === "/openapi.json") return Object.freeze({ kind: "openapi" });
    if (path === "/stations") return planStations(query);
    if (path === "/extremes") return planPrediction(query, "extremes");
    if (path === "/timeline") return planPrediction(query, "timeline");
    const match = /^\/stations\/([^/]+)(?:\/(extremes|timeline|currents|current-events))?$/.exec(path);
    if (!match) return null;
    const id = decodeURIComponent(match[1]);
    const operation = match[2] as PredictionOperation | undefined;
    return operation === undefined ? Object.freeze({ kind: "station", id }) : planPrediction(query, operation, id);
}
