import {
    BinNotFoundError, ExtremesOnlyError, InvalidArgumentError, NoConstantsError, QuantityMismatchError, ReferenceUnavailableError,
    type OpenTideConstants, type Station, type ConstantSet, type CurrentEventList, type CurrentSeries,
    type ExtremeList, type HeightSeries, type CurrentWindowOptions, type HeightWindowOptions, type PredictionProfile,
} from "../index.js";
import { encodePredictionRights, type PublicRights } from "../http/public-rights.js";
import { arr, isObject, num } from "../json.js";
import { predictionChosen } from "../release.js";
import { jsonLine } from "./output.js";

export type PredictionCommand = "extremes" | "timeline" | "currents" | "current-timeline" | "current-events" | "current-slack";

export function isPredictionCommand(command: string): command is PredictionCommand {
    return command === "extremes" || command === "timeline" || command === "currents"
        || command === "current-timeline" || command === "current-events" || command === "current-slack";
}

interface PredictionFlags {
    from?: string;
    to?: string;
    step?: string;
    bin?: string;
    datum?: string;
    units?: string;
    profile?: string;
    set?: string;
    threshold?: string;
    json?: boolean;
}

function iso(date: Date): string {
    return date.toISOString().replace(/\.000Z$/, "Z");
}

export function matchingConstantSets(client: OpenTideConstants, station: Station, licence?: string) {
    return station.constantSets().filter((set) => {
        if (licence === undefined) return true;
        if (set.licence.licence_id !== licence) return false;
        if (!client.release._commercialOnly) return true;
        try {
            return predictionChosen(client.release, station, set.set_id) === set;
        } catch (error) {
            if (error instanceof InvalidArgumentError) return false;
            throw error;
        }
    });
}

/** Choose the SDK's effective recommendation when it survives the command's filters. */
export function preferredPredictionSet(client: OpenTideConstants, station: Station, matches: readonly ConstantSet[]) {
    const preferred = predictionChosen(client.release, station, null);
    return matches.find((set) => set === preferred) ?? matches[0];
}

function setForLicence(client: OpenTideConstants, station: Station, flags: PredictionFlags, licence?: string): string | undefined {
    if (licence === undefined) return flags.set;
    const matches = matchingConstantSets(client, station, licence);
    const chosen = flags.set === undefined
        ? preferredPredictionSet(client, station, matches)
        : matches.find((set) => set.set_id === flags.set);
    if (flags.set !== undefined && chosen === undefined) {
        throw new NoConstantsError(`set ${flags.set} does not match licence ${licence}`);
    }
    // A named profile or offset-only station retains the SDK's selection. Its result must match below.
    return flags.set ?? (flags.profile === undefined ? chosen?.set_id : undefined);
}

type Prediction = HeightSeries | ExtremeList | CurrentSeries | CurrentEventList;

function selectedModel(rights: PublicRights) {
    return rights.sets.find((model) => model.role === "selected" || model.role === "offset");
}

function checkSelectedLicence(station: Station, rights: PublicRights, licence?: string): void {
    if (licence === undefined) return;
    if (selectedModel(rights)?.licence_id !== licence) {
        throw new NoConstantsError(`station ${station.station_id} has no selected model with licence ${licence}`);
    }
}

export async function currentSelectionRights(client: OpenTideConstants, station: Station, binNumber?: number) {
    // The SDK resolves the bin and both licences without generating events for an empty window.
    const time = new Date(0);
    try {
        const selected = await client.currentEvents(station, { start: time, stop: time, binNumber });
        return encodePredictionRights(client, station, selected);
    } catch (error) {
        if (error instanceof BinNotFoundError || error instanceof NoConstantsError || error instanceof QuantityMismatchError
            || error instanceof ReferenceUnavailableError) return null;
        throw error;
    }
}

async function currentSetForLicence(client: OpenTideConstants, station: Station, binNumber: number | undefined, licence: string) {
    const matches = matchingConstantSets(client, station, licence).filter((set) => set.quantity === "current"
        && (binNumber === undefined || arr(set.raw, "current_bins").some((bin) => isObject(bin) && num(bin, "bin") === binNumber)));
    const fallback = preferredPredictionSet(client, station, matches);
    if (fallback === undefined) return undefined;
    const rights = await currentSelectionRights(client, station, binNumber);
    return rights !== null && selectedModel(rights)?.licence_id === licence ? undefined : fallback.set_id;
}

async function slackIntervals(
    client: OpenTideConstants, station: Station, options: Parameters<OpenTideConstants["currents"]>[1],
    threshold: number, stepS: number,
) {
    const description = { approximate: true, threshold_knots: threshold, step_s: stepS };
    try {
        const sampled = await client.currents(station, { ...options, units: "knots", stepS });
        const intervals: { from: string; to: string }[] = [];
        let interval: { from: string; to: string } | undefined;
        for (const sample of sampled.items) {
            if (sample.speed > threshold) {
                interval = undefined;
                continue;
            }
            const time = iso(sample.time);
            if (interval === undefined) {
                interval = { from: time, to: time };
                intervals.push(interval);
            } else {
                interval.to = time;
            }
        }
        return { ...description, intervals };
    } catch (error) {
        if (!(error instanceof ExtremesOnlyError)) throw error;
        return { ...description, intervals: null, unavailable: error.code };
    }
}

function predictionOutput(result: Prediction, items: Prediction["items"], rights: PublicRights, flags: PredictionFlags, approx?: Awaited<ReturnType<typeof slackIntervals>>): string {
    // Preserve the existing prediction fields and expose the SDK's selected model and event omissions.
    const metadataKeys = [
        "station_id", "timezone", "method", "set_id", "convention_id", "astro_table_id", "reference_station_id",
        "reference_bin", "datum", "datum_name", "datum_kind", "datum_uncertainty_m", "tz", "tz_version", "release", "algorithm", "units",
        "source", "requested_profile", "resolved_profile", "selection_status", "selection_evidence",
    ] as const;
    const metadata = {
        ...Object.fromEntries(metadataKeys.map((key) => [key, result[key]])),
        bin_number: "bin_number" in result ? result.bin_number : null,
        omitted_event_types: "omitted_event_types" in result ? result.omitted_event_types : null,
    };
    const rows = items.map((item) => ({
        ...item, time: iso(item.time),
        ...("height" in item ? { height: item.height } : "velocity" in item ? { velocity: item.velocity } : {
            velocity_major: item.velocity_major, velocity_minor: item.velocity_minor, speed: item.speed,
        }),
    }));
    if (flags.json) {
        return jsonLine({ prediction: { ...metadata, items: rows }, otc: rights, ...(approx === undefined ? {} : { threshold_intervals: approx }) });
    }
    const lines = Object.entries(metadata).map(([key, value]) => `# ${key}\t${JSON.stringify(value)}`);
    lines.push(`# otc\t${JSON.stringify(rights)}`);
    if (approx !== undefined) lines.push(`# threshold_intervals\t${JSON.stringify(approx)}`);
    lines.push("", Object.keys(rows[0] ?? {}).join("\t"));
    for (const row of rows) {
        lines.push(Object.entries(row).map(([key, value]) => JSON.stringify(
            key === "time" ? new Date(row.time).toLocaleString("en-US", { timeZoneName: "short" }) : value,
        )).join("\t"));
    }
    return lines.join("\n") + "\n";
}

/** Translate CLI arguments. The SDK owns prediction, datum, and unit validation. */
export async function runPrediction(
    client: OpenTideConstants, command: PredictionCommand, station: Station, flags: PredictionFlags, licence?: string, now = () => new Date(),
): Promise<string> {
    const tide = command === "timeline" || command === "extremes";
    const events = command === "current-events" || command === "current-slack";
    const slack = command === "current-slack";
    const continuous = !events && command !== "extremes";
    if (!continuous && !slack && flags.step !== undefined) throw new InvalidArgumentError("--step applies to timelines and sampled slack");
    if (tide && flags.bin !== undefined) throw new InvalidArgumentError("--bin applies to currents");
    if (!tide && flags.datum !== undefined) throw new InvalidArgumentError("--datum applies to height predictions");
    if (!slack && flags.threshold !== undefined) throw new InvalidArgumentError("--threshold applies to currents slack");
    const units = flags.units;
    if (units !== undefined && (tide ? units !== "meters" && units !== "feet" : units !== "m/s" && units !== "knots")) {
        throw new InvalidArgumentError(tide ? "--units must be meters or feet" : "--units must be m/s or knots");
    }
    const profile = flags.profile;
    if (profile !== undefined && profile !== "official" && profile !== "observed-best") {
        throw new InvalidArgumentError("--profile must be official or observed-best");
    }
    const start = flags.from === undefined ? now() : new Date(flags.from);
    const stop = flags.to === undefined ? new Date(start.getTime() + (continuous ? 24 : 72) * 3600000) : new Date(flags.to);
    const stepS = flags.step === undefined ? (command === "currents" ? undefined : continuous ? 3600 : undefined) : Number(flags.step);
    const binNumber = flags.bin === undefined ? undefined : Number(flags.bin);
    const setId = !tide && licence !== undefined && flags.set === undefined && flags.profile === undefined
        ? await currentSetForLicence(client, station, binNumber, licence)
        : setForLicence(client, station, flags, licence);
    const options = { start, stop, setId, profile: profile as PredictionProfile | undefined };
    const currentOptions: CurrentWindowOptions = {
        ...options,
        units: units === "m/s" || units === "knots" ? units : undefined,
        binNumber,
    };
    const heightOptions: HeightWindowOptions = { ...options, datum: flags.datum, units: units === "meters" || units === "feet" ? units : undefined };
    const threshold = Number(flags.threshold ?? 0.5);
    if (slack && (flags.threshold?.trim() === "" || !Number.isFinite(threshold) || threshold < 0)) {
        throw new InvalidArgumentError("--threshold must be a nonnegative number of knots");
    }
    if (events) {
        const result = await client.currentEvents(station, currentOptions);
        const rights = encodePredictionRights(client, station, result, { setId });
        checkSelectedLicence(station, rights, licence);
        if (!slack) return predictionOutput(result, result.items, rights, flags);
        const approx = await slackIntervals(client, station, currentOptions, threshold, stepS ?? 600);
        const items = result.items.filter((item) => item.type === "slack_before_flood" || item.type === "slack_before_ebb");
        return predictionOutput(result, items, rights, flags, approx);
    }
    const result = command === "timeline" ? await client.heights(station, { ...heightOptions, stepS })
        : command === "extremes" ? await client.extremes(station, heightOptions)
            : await client.currents(station, { ...currentOptions, stepS });
    const rights = encodePredictionRights(client, station, result, { setId });
    checkSelectedLicence(station, rights, licence);
    return predictionOutput(result, result.items, rights, flags);
}
