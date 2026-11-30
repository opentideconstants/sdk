import type { Station } from "../index.js";

export function jsonLine(value: unknown): string {
    return JSON.stringify(value) + "\n";
}

export function cells(values: readonly unknown[]): string {
    return values.map((value) => String(value ?? "").replace(/[\t\r\n]/g, " ")).join("\t");
}

export function stationFields(station: Station) {
    return {
        station_id: station.station_id,
        name: station.name,
        lat: station.lat,
        lon: station.lon,
        country: station.country,
        type: station.type,
        kind: station.kind,
    };
}
