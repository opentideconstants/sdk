import { parseArgs } from "node:util";
import {
    InvalidArgumentError, NoConstantsError, OfflineError, OpenTideConstants, VERSION,
    type OpenOptions, type Station, type StationFilters,
} from "../index.js";
import { arr, isObject, num, str } from "../json.js";
import { encodeStationRights, type PublicRights } from "../http/public-rights.js";
import { queryPublicStations, type PublicStationQuery } from "../release.js";
import { cells, jsonLine, stationFields } from "./output.js";
import { currentSelectionRights, isPredictionCommand, matchingConstantSets, preferredPredictionSet, runPrediction } from "./predictions.js";
import { runServe } from "./serve.js";

const usage = `Usage:
    otc stations [<name> | --near=<lat,lon>] [options]
    otc search <name> [options]
    otc extremes <station> [options]
    otc timeline <station> [options]
    otc currents <station> [options]
    otc currents stations [<name>] [options]
    otc currents timeline|events|slack <station> [options]
    otc datums <station> [options]
    otc info <station> [options]
    otc download --to <directory> [--release <datestamp>]
    otc serve [--port <number>] [options]

Options:
    --file <path>          Open a local release file
    --release <datestamp>  Pin a release (default: latest)
    --cache-dir <path>     Use this SDK cache directory
    --offline             Use verified local or cached data without network access
    --base-url <url>       Use a release mirror
    --mode <eager|stream>  Select the SDK loading mode
    --port <number>       Local server port (default: 8787; loopback only)
    --query <name>        Search station names
    --near=<lat,lon>      Find nearby stations. Use = for negative latitudes.
    --radius-km <km>      Limit nearby results (default: 50 km)
    --country <code>      Filter by ISO alpha-3 country code (US aliases USA)
    --source <name>       Filter discovery by SDK source ID
    --limit <count>       Limit discovery results
    --licence <code>      Filter by a public licence ID
    --commercial-only    Apply the SDK's strict commercial-use policy
    --from, --to <time>   Prediction window (ISO 8601 with offset)
    --step <seconds>      Sampling step for timeline commands
    --datum <name>        Height datum (SDK default: mean_level)
    --units <units>       meters|feet for heights; m/s|knots for currents
    --bin <number>        Select a current bin
    --set <id>            Select a constant set
    --profile <name>      observed-best|official
    --threshold <knots>   Approximate slack threshold (default: 0.5 knots)
    --json                Write machine-readable JSON
    --help                Show this help
`;

function parse(args: string[]) {
    try {
        return parseArgs({
            args, allowPositionals: true,
            options: {
                file: { type: "string" }, release: { type: "string" }, "cache-dir": { type: "string" },
                offline: { type: "boolean" }, "base-url": { type: "string" }, mode: { type: "string" },
                query: { type: "string" }, near: { type: "string" }, "radius-km": { type: "string" },
                country: { type: "string" }, source: { type: "string" }, limit: { type: "string" },
                licence: { type: "string" }, "commercial-only": { type: "boolean" }, set: { type: "string" }, "set-id": { type: "string" },
                profile: { type: "string" }, threshold: { type: "string" }, json: { type: "boolean" },
                help: { type: "boolean" }, from: { type: "string" }, to: { type: "string" },
                step: { type: "string" }, bin: { type: "string" }, datum: { type: "string" },
                units: { type: "string" }, port: { type: "string" },
            },
        });
    } catch (error) {
        throw new InvalidArgumentError(error instanceof Error ? error.message : String(error));
    }
}
type Flags = ReturnType<typeof parse>["values"];

function licenceCode(client: OpenTideConstants, pattern: string | undefined): string | undefined {
    if (pattern === undefined) return undefined;
    const code = pattern.trim().toLowerCase();
    const licence = client.release.licences.find((entry) => entry.licence_id.toLowerCase() === code);
    if (!licence) throw new InvalidArgumentError(`unknown licence ${pattern}`);
    return licence.licence_id;
}

async function matchingCurrentOffsets(client: OpenTideConstants, station: Station, licence: string) {
    const matches: PublicRights["sets"] = [];
    for (const row of arr(station.raw, "current_offsets")) {
        if (!isObject(row) || str(row, "licence_id") !== licence) continue;
        const binNumber = num(row, "bin");
        if (binNumber === null) continue;
        const rights = await currentSelectionRights(client, station, binNumber);
        const offset = rights?.sets.find((model) => model.role === "offset" && model.licence_id === licence);
        if (offset !== undefined && !matches.some((model) => model.source_record_id === offset.source_record_id)) matches.push(offset);
    }
    return matches;
}

function* stationsFor(client: OpenTideConstants, filters: StationFilters) {
    for (const station of client.iterStations(filters)) yield { station };
}

function* rankedStations(client: OpenTideConstants, query: PublicStationQuery, pageSize: number) {
    for (let offset = 0; ; offset += pageSize) {
        const page = queryPublicStations(client.release, query, offset, pageSize);
        yield* page;
        if (page.length < pageSize) return;
    }
}

async function discovery(client: OpenTideConstants, command: string, values: Flags, positionals: string[], licence?: string) {
    if (positionals.length > 1 || (values.query !== undefined && positionals.length !== 0) || (command === "search" && positionals.length !== 1)) {
        throw new InvalidArgumentError("supply one station name or --query, with names containing spaces quoted");
    }
    const name = positionals[0] ?? values.query;
    const limit = values.limit === undefined ? undefined : Number(values.limit);
    if (limit !== undefined && (!Number.isInteger(limit) || limit < 1)) throw new InvalidArgumentError("--limit must be a positive integer");
    if (values["radius-km"] !== undefined && values.near === undefined) throw new InvalidArgumentError("--radius-km requires --near");
    if (name !== undefined && values.near !== undefined) throw new InvalidArgumentError("choose a name or --near");
    const country = values.country?.trim().toUpperCase();
    const family = command === "current-stations" ? "current" : undefined;
    const filters: StationFilters = {
        country: country === "US" ? "USA" : country, source: values.source,
    };
    const pageSize = licence !== undefined && limit !== undefined ? 1 : limit ?? 32;
    let ranked: Iterable<{ station: Station; distance_km?: number }>;
    if (values.near !== undefined) {
        const pair = values.near.split(",");
        if (pair.length !== 2 || pair.some((part) => part.trim() === "")) {
            throw new InvalidArgumentError("--near requires latitude,longitude");
        }
        const near = { ...filters, lat: Number(pair[0]), lon: Number(pair[1]), radiusKm: Number(values["radius-km"] ?? 50) };
        ranked = family === undefined && licence === undefined ? client.near({ ...near, limit })
            : rankedStations(client, { kind: "near", options: near, family }, pageSize);
    } else if (name !== undefined) {
        ranked = family === undefined && licence === undefined ? client.search({ ...filters, name, limit }).map((station) => ({ station }))
            : rankedStations(client, { kind: "search", options: { ...filters, name }, family }, pageSize);
    } else {
        ranked = family === undefined ? stationsFor(client, filters)
            : rankedStations(client, { kind: "list", options: filters, family }, pageSize);
    }
    const rows = [];
    for (const { station, distance_km } of ranked) {
        const matchingSetIds = licence === undefined ? undefined : matchingConstantSets(client, station, licence)
            .filter((set) => family === undefined || set.quantity === "current").map((set) => set.set_id);
        const offsets = licence === undefined ? [] : await matchingCurrentOffsets(client, station, licence);
        if (matchingSetIds?.length === 0 && offsets.length === 0) continue;
        const otc = encodeStationRights(client, station, matchingSetIds);
        rows.push({
            ...stationFields(station),
            ...(distance_km === undefined ? {} : { distance_km }),
            ...(matchingSetIds === undefined ? {} : { matching_set_ids: matchingSetIds }),
            otc: { ...otc, sets: [...otc.sets, ...offsets] },
        });
        if (limit !== undefined && rows.length === limit) break;
    }
    if (values.json) return jsonLine({ stations: rows });
    const header = ["station_id", "name", "lat", "lon", "country", "type", "kind"];
    if (values.near !== undefined) header.push("distance_km");
    if (licence !== undefined) header.push("matching_set_ids");
    header.push("otc");
    return [cells(header), ...rows.map(({ otc, ...row }) => cells([...Object.values(row), JSON.stringify(otc)]))].join("\n") + "\n";
}

function stationInfo(client: OpenTideConstants, command: "info" | "datums", station: Station, values: Flags, licence?: string): string {
    const sets = matchingConstantSets(client, station, licence);
    const explicit = values.set === undefined ? undefined : station.constantSet(values.set);
    if (values.set !== undefined && (!explicit || (licence !== undefined && !sets.includes(explicit)))) {
        throw new NoConstantsError(`set ${values.set} is unavailable for station ${station.station_id} with the requested licence`);
    }
    if (command === "datums" && licence !== undefined && !sets.length) {
        throw new NoConstantsError(`station ${station.station_id} has no constant set with licence ${licence}`);
    }
    const setId = values.set ?? (command === "datums" && licence !== undefined
        ? preferredPredictionSet(client, station, sets)?.set_id : undefined);
    const hasOffsets = station.subordinateOffsets !== null || arr(station.raw, "current_offsets").length > 0;
    const status = sets.length > 0 ? "available" : station.constantSets().length > 0 ? "no_matching_licence"
        : hasOffsets ? "offset_model" : "metadata_only";
    const result = command === "datums" ? {
        release: client.release.datestamp, station_id: station.station_id,
        datums: client.datums(station, { setId }), datum_sources: client.datumSources(station, { setId }),
        otc: encodeStationRights(client, station, setId === undefined ? undefined : [setId]),
    } : {
        version: VERSION,
        release: client.release.datestamp,
        station: stationFields(station),
        status,
        recommended_set_id: (licence === undefined ? station.recommendedSet : sets.find((set) => set.isRecommended))?.set_id ?? null,
        sets: sets.filter((set) => values.set === undefined || values.set === set.set_id).map((set) => ({
            set_id: set.set_id, source: set.source, source_version: set.source_version,
            source_record_id: set.source_record_id,
        })),
        source_records: station.source_records.map((record) => ({
            source: record.source, source_version: record.source_version, source_record_id: record.source_record_id,
            role: record.role, disposition: record.disposition, licence_id: record.licence_id,
            upstream_licence_id: record.upstream_licence_id, published_set_ids: record.published_set_ids,
        })),
        attribution: client.attribution([station]),
        otc: encodeStationRights(client, station, values.set !== undefined ? [values.set] : licence === undefined ? undefined : sets.map((set) => set.set_id)),
    };
    return values.json ? jsonLine(result) : JSON.stringify(result, null, 4) + "\n";
}

function stationArgument(client: OpenTideConstants, id: string): Station {
    const separator = id.indexOf("/");
    if (separator > 0 && separator < id.length - 1) {
        const found = client.stationByAlias(id.slice(0, separator), id.slice(separator + 1));
        if (found !== null) return found;
    }
    return client.requireStation(id);
}

/** The CLI delegates discovery, prediction and cache behavior to the public SDK. */
export async function runStations(args: string[]): Promise<string> {
    const root = args[0];
    if (root === undefined || root === "--help") return usage;
    let command = root;
    let consumed = 1;
    if (root === "currents") {
        const subcommand = args[1];
        if (subcommand === "timeline" || subcommand === "events" || subcommand === "slack" || subcommand === "stations") {
            command = `current-${subcommand}`;
            consumed = 2;
        }
    }
    const { values, positionals } = parse(args.slice(consumed));
    if (values.help) return usage;
    if (values.set !== undefined && values["set-id"] !== undefined) {
        throw new InvalidArgumentError("use either --set or --set-id");
    }
    values.set ??= values["set-id"];
    const discoveryCommand = command === "stations" || command === "search" || command === "current-stations";
    if (!isPredictionCommand(command) && !discoveryCommand && command !== "info" && command !== "datums" && command !== "serve" && command !== "download") {
        throw new InvalidArgumentError(`unknown command ${root}; use otc --help`);
    }
    if (values.port !== undefined && command !== "serve") throw new InvalidArgumentError("--port requires serve");
    const port = values.port === undefined ? 8787 : Number(values.port);
    if (command === "serve" && (!/^\d+$/.test(values.port ?? "8787") || !Number.isInteger(port) || port < 0 || port > 65535)) {
        throw new InvalidArgumentError("--port must be an integer from 0 to 65535");
    }
    if ((command === "serve" || command === "download") && positionals.length !== 0) {
        throw new InvalidArgumentError(`${command} does not take positional arguments`);
    }
    if ((isPredictionCommand(command) || command === "info" || command === "datums") && positionals.length !== 1) {
        throw new InvalidArgumentError(`${root} requires exactly one station`);
    }
    if (!discoveryCommand && [values.query, values.near, values.country, values.source, values.limit, values["radius-km"]].some((value) => value !== undefined)) {
        throw new InvalidArgumentError("discovery flags require a stations or search command");
    }
    if (!isPredictionCommand(command) && [values.from, values.step, values.bin, values.datum, values.units, values.profile, values.threshold,
        ...(command === "download" ? [] : [values.to])].some((value) => value !== undefined)) {
        throw new InvalidArgumentError("prediction flags require extremes, timeline or currents");
    }
    if (values.set !== undefined && !isPredictionCommand(command) && command !== "info" && command !== "datums") {
        throw new InvalidArgumentError("--set requires a prediction, info or datums");
    }
    if ((command === "serve" || command === "download") && values.licence !== undefined) throw new InvalidArgumentError(`--licence does not apply to ${command}`);
    if (command === "serve" && values.json) throw new InvalidArgumentError("--json does not apply to serve");
    const destination = values.to;
    if (command === "download" && (!destination?.trim() || values.file !== undefined)) {
        throw new InvalidArgumentError("download requires --to <directory> and does not accept --file");
    }
    if (values.mode !== undefined && values.mode !== "eager" && values.mode !== "stream") {
        throw new InvalidArgumentError("--mode must be eager or stream");
    }
    // SDK FILE sessions already prohibit remote reads and cannot accept the offline open flag.
    const options: OpenOptions = {
        file: values.file, release: values.release, cacheDir: values["cache-dir"],
        offline: values.file === undefined ? values.offline : undefined,
        baseUrl: values["base-url"], mode: values.mode, commercialOnly: values["commercial-only"],
    };
    const client = await OpenTideConstants.open(options);
    try {
        if (values.offline && values.file !== undefined && client.loadedFrom !== "file") {
            throw new OfflineError("--offline with --file requires the release checksum companions");
        }
        if (command === "serve") {
            await runServe(client, port);
            return "";
        }
        if (command === "download" && destination !== undefined) {
            const release = client.release.datestamp;
            const files = await client.download({ release, to: destination, formats: ["jsonl"] });
            return values.json ? jsonLine({ release, files }) : files.map((file) => file + "\n").join("");
        }
        const licence = licenceCode(client, values.licence);
        if (discoveryCommand) return await discovery(client, command, values, positionals, licence);
        const station = stationArgument(client, positionals[0]);
        if (command === "info" || command === "datums") return stationInfo(client, command, station, values, licence);
        if (!isPredictionCommand(command)) throw new InvalidArgumentError("prediction command is required");
        return await runPrediction(client, command, station, values, licence);
    } finally {
        await client.close();
    }
}
