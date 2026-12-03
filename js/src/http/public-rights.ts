import { InvalidReleaseError, Release, type ConstantSet, type OpenTideConstants, type Station,
    type HeightSeries, type ExtremeList, type CurrentSeries, type CurrentEventList } from "../index.js";
import { arr, isObject, num, str } from "../json.js";
import { observedMonthlyProfiles } from "../predict/datum.js";

type RightsClient = Release | Pick<OpenTideConstants, "release">;
type Prediction = HeightSeries | ExtremeList | CurrentSeries | CurrentEventList;

interface RightsSet {
    role: "selected" | "reference" | "available" | "offset" | "metadata";
    station_id: string;
    set_id: string | null;
    source: string | null;
    source_record_id: string | null;
    licence_id: string;
    licence_url: string | null;
    attribution: string | null;
    noncommercial: boolean;
    restriction: string | null;
    terms_url: string | null;
    fallback: string | null;
}

function owner(client: RightsClient): Release {
    return client instanceof Release ? client : client.release;
}

function setRights(release: Release, role: RightsSet["role"], station: Station, source: string | null,
    licenceId: string | null, setId: string | null, fallback: string | null = null,
    sourceRecordId: string | null = null): RightsSet | null {
    if (licenceId === null) return null;
    const licence = release.licence(licenceId);
    if (licence === null) {
        throw new InvalidReleaseError(`Unresolved ${role} licence at station ${station.station_id} (${licenceId})`);
    }
    return {
        role, station_id: station.station_id, set_id: setId, source, source_record_id: sourceRecordId,
        licence_id: licence.licence_id, licence_url: licence.url,
        attribution: licence.attribution ?? licence.citation, noncommercial: !licence.commercial_use || fallback === "licence_reading",
        restriction: licence.restriction, terms_url: licence.terms_url, fallback,
    };
}

function evaluatedOffsetLicence(station: Station, licenceId: string | null): string {
    if (licenceId === null) throw new InvalidReleaseError(`Unresolved offset licence at station ${station.station_id} (missing)`);
    return licenceId;
}

function constantRights(release: Release, role: RightsSet["role"], station: Station, set: ConstantSet): RightsSet | null {
    return setRights(release, role, station, set.source, set.licence.licence_id, set.set_id, set.fallback?.reason ?? null,
        set.source_record_id ?? station.source_records.find(record => record.published_set_ids.includes(set.set_id))?.source_record_id ?? null);
}

export interface PublicRights {
    release: string;
    datum: { requested: string | null; effective: string | null; kind: string | null; uncertainty_m: number | null } | null;
    selection: {
        requested_profile: string | null;
        resolved_profile: string | null;
        requested_set_id: string | null;
        requested_offset_id: string | null;
        effective_set_id: string | null;
        effective_offset_id: string | null;
        bin: number | null;
        reference_bin: number | null;
        status: string | null;
        evidence: string | null;
        fallback: string | null;
        method: string | null;
    } | null;
    sets: RightsSet[];
}

export function encodeStationRights(client: RightsClient, station: Station, setFilter?: readonly string[]): PublicRights {
    const release = owner(client);
    const sets: RightsSet[] = [];
    const selected = station.constantSets({ includeNoConstants: true })
        .filter(set => setFilter === undefined || (set.set_id !== null && setFilter.includes(set.set_id)));
    for (const set of selected) {
        const rights = constantRights(release, "available", station, set);
        if (rights !== null) sets.push(rights);
    }
    if (setFilter === undefined) {
        for (const record of station.source_records) {
            if (record.disposition !== "metadata_only" && record.disposition !== "licence_restricted") continue;
            const rights = setRights(release, "metadata", station, record.source, record.licence_id, null, null, record.source_record_id);
            if (rights !== null) sets.push(rights);
        }
        const tideOffsets = [station.subordinateOffsets, ...station.subordinateOffsetAlternatives];
        for (const offset of tideOffsets) {
            if (offset === null) continue;
            const rights = setRights(release, "offset", station, offset.source, offset.licence_id, offset.offset_id, offset.fallback?.reason ?? null, offset.source_record_id);
            if (rights !== null) sets.push(rights);
        }
        for (const offset of arr(station.raw, "current_offsets").filter(isObject)) {
            const rights = setRights(release, "offset", station, str(offset, "source"), str(offset, "licence_id"), null, null, str(offset, "source_record_id"));
            if (rights !== null && !sets.some(existing => existing.role === "offset" && existing.licence_id === rights.licence_id && existing.source_record_id === rights.source_record_id)) {
                sets.push(rights);
            }
        }
    }
    return { release: release.datestamp, datum: null, selection: null, sets };
}

export function encodePredictionRights(client: RightsClient, selected: Station, result: Prediction,
    requested: { setId?: string | null; offsetId?: string | null } = {}): PublicRights {
    const release = owner(client);
    const sets: RightsSet[] = [];
    const reference = result.reference_station_id === null ? null : release._activeStation(result.reference_station_id);
    const referenceId = "reference_set_id" in result ? result.reference_set_id ?? result.set_id : result.set_id;
    const offsetId = "offset_id" in result ? result.offset_id : null;
    const direct = reference === null && result.set_id !== null ? selected.constantSet(result.set_id) : null;
    const referenceSet = reference !== null && referenceId !== null ? reference.constantSet(referenceId) : null;
    const add = (rights: RightsSet | null): void => { if (rights !== null) sets.push(rights); };
    if (direct !== null) add(constantRights(release, "selected", selected, direct));
    let effectiveOffsetId = offsetId;
    if (offsetId?.startsWith(selected.station_id + "/observed-monthly/")) {
        const monthly = observedMonthlyProfiles(selected).find(profile => profile.offsetId === offsetId);
        if (monthly) add(setRights(release, "offset", selected, str(monthly.source, "source"), evaluatedOffsetLicence(selected, str(monthly.source, "licence_id")),
            offsetId, null, str(monthly.source, "source_record_id")));
    }
    if (reference !== null && "bin_number" in result) {
        const offset = arr(selected.raw, "current_offsets").filter(isObject).find(row => num(row, "bin") === result.bin_number);
        if (offset) add(setRights(release, "offset", selected, str(offset, "source") ?? result.source,
            evaluatedOffsetLicence(selected, str(offset, "licence_id")), null, null, str(offset, "source_record_id")));
    } else if (reference !== null) {
        const offset = offsetId === null ? selected.subordinateOffsets
            : [selected.subordinateOffsets, ...selected.subordinateOffsetAlternatives].find(value => value?.offset_id === offsetId);
        if (offset) {
            effectiveOffsetId = offset.offset_id;
            add(setRights(release, "offset", selected, offset.source, evaluatedOffsetLicence(selected, offset.licence_id),
                offset.offset_id, offset.fallback?.reason ?? null, offset.source_record_id));
        }
    }
    if (reference !== null && referenceSet !== null) add(constantRights(release, "reference", reference, referenceSet));
    return {
        release: release.datestamp,
        datum: { requested: result.datum, effective: result.datum_name, kind: result.datum_kind, uncertainty_m: result.datum_uncertainty_m },
        selection: {
            requested_profile: result.requested_profile, resolved_profile: result.resolved_profile,
            requested_set_id: requested.setId ?? null, requested_offset_id: requested.offsetId ?? null,
            effective_set_id: direct?.set_id ?? referenceSet?.set_id ?? null, effective_offset_id: effectiveOffsetId,
            bin: "bin_number" in result ? result.bin_number : null, reference_bin: result.reference_bin,
            status: result.selection_status, evidence: result.selection_evidence,
            fallback: sets.find(row => row.fallback !== null)?.fallback ?? null, method: result.method,
        },
        sets,
    };
}
