# Kotlin SDK

The Kotlin SDK reads OpenTideConstants releases and predicts tides and currents.
It targets JVM 11 or later and Android API 26 or later.

## Install from Maven Central

Add the coordinates to a JVM or Android Gradle project:

```kotlin
repositories {
    mavenCentral()
}

dependencies {
    implementation("org.opentideconstants:opentideconstants:0.1.1")
}
```

To build an unreleased version, install from this checkout.

## Install from this checkout

Use JDK 17 to build the SDK. From the repository root, run:

```sh
./kotlin/gradlew -p kotlin -PotcJvmOnly=true publishAllPublicationsToTestRepository
```

The command writes a Maven artifact to `kotlin/build/test-repository`.
It does not publish a public release.

For a JVM or Android Gradle project, add that directory to the dependency repositories.
Replace the path with the absolute path to your checkout:

```kotlin
repositories {
    maven { url = uri("/absolute/path/to/sdk/kotlin/build/test-repository") }
    mavenCentral()
}

dependencies {
    implementation("org.opentideconstants:opentideconstants:0.1.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.11.0")
}
```

For Android, set `minSdk` to at least 26. To download releases, add `android.permission.INTERNET` to the app manifest.

## Predict a tide

This example reads the synthetic fixture in this checkout.
Run it from the repository root, or replace the file path and station ID with your release and station.

```kotlin
import java.time.Instant
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.opentideconstants.Mode
import org.opentideconstants.OpenTideConstants

suspend fun predict(file: String) = withContext(Dispatchers.IO) {
    OpenTideConstants.open(file = file, mode = Mode.STREAM).use { client ->
        val station = client.release.requireStation("OTC-P-0001")
        val result = client.release.heights(
            station,
            Instant.parse("2010-03-01T00:00:00Z"),
            Instant.parse("2010-03-02T00:00:00Z")
        )
        result.items.forEach { point -> println("${point.time}: ${point.heightM} m") }
    }
}

fun main() = runBlocking {
    predict("conformance/fixtures/predict/OTC_20991231.7.jsonl")
}
```

The fixture produces 144 points at ten-minute intervals.
The first height is approximately `-0.986577` meters relative to the model mean.
The fixture contains synthetic data. It does not forecast tides for a real location.

On Android, call `predict` from a coroutine and pass a file path in app storage.
Keep the JSONL metadata and checksum files beside the JSONL file.
For a JSON release, use `Mode.EAGER` instead of `Mode.STREAM`.

## Data and runtime notes

Call `OpenTideConstants.open()` without `file` to use a remote release and a local cache.
Set `cacheDir` to choose the cache directory. Set `offline = true` to use an existing cache without a network request.
The `open` function is suspendable. Queries can perform disk or network work, so run them on `Dispatchers.IO`.

Redirected station IDs: a release can merge duplicate stations. The removed ID stays in the release as a tombstone, and its `mergedInto` names the station that now holds its records. `station`, `requireStation` and each call that takes a station ID (such as `heightsAt` and `extremes`) follow `mergedInto`, for up to 8 links, to that station, so an ID that you saved keeps working. The result has the new station's own `stationId`, and `station.redirectedFrom` is the ID that you asked for (null for a direct lookup): use it to update the saved ID. `tombstone(id)` still returns the tombstone. A tombstone without `mergedInto` (an empty string) is a removal: `station` returns null and `requireStation` throws `StationRemovedException`. Links that loop, or more than 8 links, throw `InvalidReleaseException`.

Use a station ID and times covered by your release and its astronomy tables.
Some stations have no usable constants, and some subordinate stations provide events but not a continuous height series.
Prediction results include the selected method and datum metadata.

Selected Android device cases passed. Full Android coverage remains unverified.
`DatumsResult.One.info` is null when the station has neither a selected constant set nor subordinate offsets.
`DatumsResult.All.infos` is always a list of datum records.

<!-- BEGIN GENERATED NATIVE NAMES -->
| Canonical name | Kotlin name |
| --- | --- |
| Client | OpenTideConstants |
| Client.open | open |
| Client.open.release | release |
| Client.open.file | file |
| Client.open.cache_dir | cacheDir |
| Client.open.offline | offline |
| Client.open.mode | mode |
| Client.open.base_url | baseUrl |
| Client.open.timeout | timeout |
| Client.open.proxy | proxy |
| Client.open.ca_file | caFile |
| Client.open.user_agent | userAgent |
| Client.open.on_network_error | onNetworkError |
| Client.open.auto_update | autoUpdate |
| Client.open.update_interval | updateInterval |
| Client.open.logger | logger |
| Client.open.verify_on_open | verifyOnOpen |
| Client.open.commercial_only | commercialOnly |
| Client.open.commercial_basis | commercialBasis |
| Client.open.historical_offsets_policy | historicalOffsetsPolicy |
| Client.release | release |
| Client.loaded_from | loadedFrom |
| Client.last_error | lastError |
| Client.releases | releases |
| Client.latest | latest |
| Client.check_for_update | checkForUpdate |
| Client.newer_format_major | newerFormatMajor |
| Client.update | update |
| Client.download | download |
| Client.download.release | release |
| Client.download.to | to |
| Client.download.formats | formats |
| Client.download.overwrite | overwrite |
| Client.verify | verify |
| Client.cached_releases | cachedReleases |
| Client.prune | prune |
| Client.prune.keep | keep |
| Client.close | close |
| Release | Release |
| Release.datestamp | datestamp |
| Release.created | created |
| Release.format_version | formatVersion |
| Release.zenodo_version_doi | zenodoVersionDoi |
| Release.concept_doi | conceptDoi |
| Release.source_versions | sourceVersions |
| Release.build_commit | buildCommit |
| Release.changelog_url | changelogUrl |
| Release.files | files |
| Release.conventions | conventions |
| Release.convention | convention |
| Release.convention.convention_id | conventionId |
| Release.licences | licences |
| Release.licence | licence |
| Release.licence.licence_id | licenceId |
| Release.constituent_names | constituentNames |
| Release.stats | stats |
| Release.station_count | stationCount |
| Release.tombstone_count | tombstoneCount |
| Release.citation | citation |
| Release.station | station |
| Release.station.station_id | stationId |
| Release.require_station | requireStation |
| Release.require_station.station_id | stationId |
| Release.tombstone | tombstone |
| Release.tombstone.station_id | stationId |
| Release.station_by_alias | stationByAlias |
| Release.station_by_alias.system | system |
| Release.station_by_alias.alias_id | aliasId |
| Release.stations | stations |
| Release.iter_stations | iterStations |
| Release.search | search |
| Release.search.name | name |
| Release.search.limit | limit |
| Release.search.match | match |
| Release.bbox | bbox |
| Release.bbox.south | south |
| Release.bbox.west | west |
| Release.bbox.north | north |
| Release.bbox.east | east |
| Release.bbox.limit | limit |
| Release.near | near |
| Release.near.lat | lat |
| Release.near.lon | lon |
| Release.near.radius_km | radiusKm |
| Release.near.limit | limit |
| Release.nearest | nearest |
| Release.nearest.lat | lat |
| Release.nearest.lon | lon |
| Release.nearest.max_km | maxKm |
| Release.reference_station | referenceStation |
| Release.reference_station.station | station |
| Release.subordinates_of | subordinatesOf |
| Release.subordinates_of.station | station |
| Release.attribution | attribution |
| Release.attribution.stations | stations |
| Release.heights | heights |
| Release.heights.station | station |
| Release.heights.start | start |
| Release.heights.stop | stop |
| Release.heights.step_s | stepS |
| Release.heights.datum | datum |
| Release.heights.set_id | setId |
| Release.heights.offset_id | offsetId |
| Release.heights.units | units |
| Release.heights.profile | profile |
| Release.heights_at | heightsAt |
| Release.heights_at.station | station |
| Release.heights_at.times | times |
| Release.heights_at.datum | datum |
| Release.heights_at.set_id | setId |
| Release.heights_at.offset_id | offsetId |
| Release.heights_at.units | units |
| Release.heights_at.profile | profile |
| Release.extremes | extremes |
| Release.extremes.station | station |
| Release.extremes.start | start |
| Release.extremes.stop | stop |
| Release.extremes.datum | datum |
| Release.extremes.set_id | setId |
| Release.extremes.offset_id | offsetId |
| Release.extremes.units | units |
| Release.extremes.profile | profile |
| Release.currents | currents |
| Release.currents.station | station |
| Release.currents.start | start |
| Release.currents.stop | stop |
| Release.currents.step_s | stepS |
| Release.currents.bin_number | binNumber |
| Release.currents.set_id | setId |
| Release.currents.units | units |
| Release.currents.profile | profile |
| Release.current_events | currentEvents |
| Release.current_events.station | station |
| Release.current_events.start | start |
| Release.current_events.stop | stop |
| Release.current_events.bin_number | binNumber |
| Release.current_events.set_id | setId |
| Release.current_events.units | units |
| Release.current_events.profile | profile |
| Release.datums | datums |
| Release.datums.station | station |
| Release.datums.set_id | setId |
| Release.datums.all_sets | allSets |
| Release.ranges | ranges |
| Release.ranges.station | station |
| Release.ranges.set_id | setId |
| Release.astro_table | astroTable |
| Release.astro_table.id | id |
| Release.historical_offsets_policy | historicalOffsetsPolicy |
| Release.datum_sources | datumSources |
| Release.datum_sources.station | station |
| Release.datum_sources.set_id | setId |
| ReleaseInfo | ReleaseInfo |
| ReleaseInfo.datestamp | datestamp |
| ReleaseInfo.format_version | formatVersion |
| ReleaseInfo.concept_doi | conceptDoi |
| ReleaseInfo.zenodo_version_doi | zenodoVersionDoi |
| ReleaseInfo.content_sha256 | contentSha256 |
| ReleaseInfo.files | files |
| FileInfo | FileInfo |
| FileInfo.name | name |
| FileInfo.url | url |
| FileInfo.size | size |
| FileInfo.sha256 | sha256 |
| Station | Station |
| Station.station_id | stationId |
| Station.name | name |
| Station.country | country |
| Station.lat | lat |
| Station.lon | lon |
| Station.type | type |
| Station.kind | kind |
| Station.timezone | timezone |
| Station.aliases | aliases |
| Station.status | status |
| Station.is_reference | isReference |
| Station.is_subordinate | isSubordinate |
| Station.is_tide | isTide |
| Station.is_current | isCurrent |
| Station.recommended_set | recommendedSet |
| Station.constant_sets | constantSets |
| Station.constant_sets.include_no_constants | includeNoConstants |
| Station.constant_set | constantSet |
| Station.constant_set.set_id | setId |
| Station.subordinate_offsets | subordinateOffsets |
| Station.validation | validation |
| Station.raw | raw |
| Station.recommended_is_fallback | recommendedIsFallback |
| Station.subordinate_offset_alternatives | subordinateOffsetAlternatives |
| Station.source_records | sourceRecords |
| Station.redirected_from | redirectedFrom |
| Tombstone | Tombstone |
| Tombstone.station_id | stationId |
| Tombstone.name | name |
| Tombstone.status | status |
| Tombstone.removed_in | removedIn |
| Tombstone.removed_reason | removedReason |
| Tombstone.merged_into | mergedInto |
| Tombstone.detail | detail |
| Tombstone.raw | raw |
| ConstantSet | ConstantSet |
| ConstantSet.set_id | setId |
| ConstantSet.source | source |
| ConstantSet.source_type | sourceType |
| ConstantSet.quantity | quantity |
| ConstantSet.source_record_id | sourceRecordId |
| ConstantSet.source_version | sourceVersion |
| ConstantSet.record_span | recordSpan |
| ConstantSet.datum | datum |
| ConstantSet.qc_status | qcStatus |
| ConstantSet.qc_flags | qcFlags |
| ConstantSet.dropped_constituents | droppedConstituents |
| ConstantSet.time_base | timeBase |
| ConstantSet.is_recommended | isRecommended |
| ConstantSet.convention | convention |
| ConstantSet.licence | licence |
| ConstantSet.provenance | provenance |
| ConstantSet.validation | validation |
| ConstantSet.constituents | constituents |
| ConstantSet.constituent | constituent |
| ConstantSet.constituent.name | name |
| ConstantSet.raw | raw |
| ConstantSet.fallback | fallback |
| Constituent | Constituent |
| Constituent.name | name |
| Constituent.source_name | sourceName |
| Constituent.doodson | doodson |
| Constituent.speed_deg_per_hour | speedDegPerHour |
| Constituent.amplitude_m | amplitudeM |
| Constituent.phase_deg | phaseDeg |
| Constituent.amp_uncertainty_m | ampUncertaintyM |
| Constituent.phase_uncertainty_deg | phaseUncertaintyDeg |
| Constituent.kept_reason | keptReason |
| Constituent.raw | raw |
| Convention | Convention |
| Convention.convention_id | conventionId |
| Convention.phase_reference | phaseReference |
| Convention.utc_offset_hours | utcOffsetHours |
| Convention.v0_model | v0Model |
| Convention.nodal_handling | nodalHandling |
| Convention.nodal_formula_ids | nodalFormulaIds |
| Convention.constituent_table_version | constituentTableVersion |
| Convention.tables_sha256 | tablesSha256 |
| Convention.canary | canary |
| Convention.raw | raw |
| Licence | Licence |
| Licence.licence_id | licenceId |
| Licence.spdx | spdx |
| Licence.provider | provider |
| Licence.citation | citation |
| Licence.attribution | attribution |
| Licence.url | url |
| Licence.commercial_use | commercialUse |
| Licence.restriction | restriction |
| Licence.terms_url | termsUrl |
| Licence.raw | raw |
| Provenance | Provenance |
| Provenance.adapter_version | adapterVersion |
| Provenance.input_sha256 | inputSha256 |
| Provenance.selection_reason | selectionReason |
| Provenance.decision | decision |
| Provenance.build | build |
| Provenance.carried_from_release | carriedFromRelease |
| Provenance.raw | raw |
| ProvenanceBuild | ProvenanceBuild |
| ProvenanceBuild.build_commit | buildCommit |
| ProvenanceBuild.built_at | builtAt |
| ProvenanceBuild.fetched_at | fetchedAt |
| ProvenanceBuild.run_id | runId |
| ProvenanceBuild.tool_versions | toolVersions |
| TimeBase | TimeBase |
| TimeBase.code | code |
| TimeBase.reason | reason |
| TimeBase.declared | declared |
| TimeBase.published | published |
| TimeBase.correction | correction |
| TimeBase.months_dropped | monthsDropped |
| TimeBase.decided_in | decidedIn |
| TimeBase.decided_build_commit | decidedBuildCommit |
| TimeBase.evidence | evidence |
| QcFlag | QcFlag |
| QcFlag.flag | flag |
| QcFlag.reason | reason |
| QcFlag.values | values |
| DroppedConstituent | DroppedConstituent |
| DroppedConstituent.name | name |
| DroppedConstituent.dropped_reason | droppedReason |
| DroppedConstituent.detail | detail |
| Validation | Validation |
| Validation.set_id | setId |
| Validation.reference_source | referenceSource |
| Validation.reference_station | referenceStation |
| Validation.reference_distance_km | referenceDistanceKm |
| Validation.window | window |
| Validation.time_mae_min | timeMaeMin |
| Validation.time_p95_min | timeP95Min |
| Validation.time_bias_min | timeBiasMin |
| Validation.height_mae_m | heightMaeM |
| Validation.range_error_m | rangeErrorM |
| Validation.missed_events | missedEvents |
| Validation.extra_events | extraEvents |
| Validation.previous_release | previousRelease |
| SubordinateOffsets | SubordinateOffsets |
| SubordinateOffsets.reference_station_id | referenceStationId |
| SubordinateOffsets.time_offset_high_min | timeOffsetHighMin |
| SubordinateOffsets.time_offset_low_min | timeOffsetLowMin |
| SubordinateOffsets.height_offset_high | heightOffsetHigh |
| SubordinateOffsets.height_offset_low | heightOffsetLow |
| SubordinateOffsets.height_adjusted_type | heightAdjustedType |
| SubordinateOffsets.licence_id | licenceId |
| SubordinateOffsets.offset_id | offsetId |
| SubordinateOffsets.source | source |
| SubordinateOffsets.source_type | sourceType |
| SubordinateOffsets.source_version | sourceVersion |
| SubordinateOffsets.source_record_id | sourceRecordId |
| SubordinateOffsets.qc_status | qcStatus |
| SubordinateOffsets.qc_flags | qcFlags |
| SubordinateOffsets.fallback | fallback |
| SubordinateOffsets.vintage | vintage |
| SubordinateOffsets.provenance | provenance |
| Nearby | Nearby |
| Nearby.station | station |
| Nearby.distance_km | distanceKm |
| UpdateResult | UpdateResult |
| UpdateResult.updated | updated |
| UpdateResult.from | from |
| UpdateResult.to | to |
| RecordSpan | RecordSpan |
| RecordSpan.start | start |
| RecordSpan.end | end |
| RecordSpan.good_samples | goodSamples |
| Datum | Datum |
| Datum.msl_offset_m | mslOffsetM |
| Datum.named | named |
| Stats | Stats |
| Stats.type | type |
| Stats.kind | kind |
| Stats.country | country |
| Stats.source | source |
| Stats.qc_status | qcStatus |
| AstroTable | AstroTable |
| AstroTable.equilibrium_argument | equilibriumArgument |
| AstroTable.equilibrium_argument.name | name |
| AstroTable.equilibrium_argument.at | at |
| AstroTable.node_factor | nodeFactor |
| AstroTable.node_factor.name | name |
| AstroTable.node_factor.at | at |
| AstroTable.equilibrium_for_year | equilibriumForYear |
| AstroTable.equilibrium_for_year.name | name |
| AstroTable.equilibrium_for_year.year | year |
| AstroTable.node_factor_for_year | nodeFactorForYear |
| AstroTable.node_factor_for_year.name | name |
| AstroTable.node_factor_for_year.year | year |
| AstroTable.valid_range | validRange |
| HeightPoint | HeightPoint |
| HeightPoint.time | time |
| HeightPoint.height_m | heightM |
| HeightPoint.local_time | localTime |
| HeightPoint.utc_offset_s | utcOffsetS |
| HeightPoint.local_datetime | localDatetime |
| HeightPoint.local_time_object | (not applicable) |
| HeightPoint.units | units |
| HeightPoint.height | height |
| Extreme | Extreme |
| Extreme.time | time |
| Extreme.type | type |
| Extreme.height_m | heightM |
| Extreme.local_time | localTime |
| Extreme.utc_offset_s | utcOffsetS |
| Extreme.local_datetime | localDatetime |
| Extreme.local_time_object | (not applicable) |
| Extreme.units | units |
| Extreme.height | height |
| CurrentPoint | CurrentPoint |
| CurrentPoint.time | time |
| CurrentPoint.velocity_major_ms | velocityMajorMs |
| CurrentPoint.velocity_minor_ms | velocityMinorMs |
| CurrentPoint.speed_ms | speedMs |
| CurrentPoint.direction_deg | directionDeg |
| CurrentPoint.local_time | localTime |
| CurrentPoint.utc_offset_s | utcOffsetS |
| CurrentPoint.local_datetime | localDatetime |
| CurrentPoint.local_time_object | (not applicable) |
| CurrentPoint.units | units |
| CurrentPoint.velocity_major | velocityMajor |
| CurrentPoint.velocity_minor | velocityMinor |
| CurrentPoint.speed | speed |
| CurrentEvent | CurrentEvent |
| CurrentEvent.time | time |
| CurrentEvent.type | type |
| CurrentEvent.velocity_ms | velocityMs |
| CurrentEvent.direction_deg | directionDeg |
| CurrentEvent.local_time | localTime |
| CurrentEvent.utc_offset_s | utcOffsetS |
| CurrentEvent.local_datetime | localDatetime |
| CurrentEvent.local_time_object | (not applicable) |
| CurrentEvent.units | units |
| CurrentEvent.velocity | velocity |
| HeightSeries | HeightSeries |
| HeightSeries.requested_profile | requestedProfile |
| HeightSeries.resolved_profile | resolvedProfile |
| HeightSeries.selection_status | selectionStatus |
| HeightSeries.selection_evidence | selectionEvidence |
| HeightSeries.source | source |
| HeightSeries.items | items |
| HeightSeries.station_id | stationId |
| HeightSeries.timezone | timezone |
| HeightSeries.method | method |
| HeightSeries.set_id | setId |
| HeightSeries.convention_id | conventionId |
| HeightSeries.astro_table_id | astroTableId |
| HeightSeries.reference_station_id | referenceStationId |
| HeightSeries.reference_bin | referenceBin |
| HeightSeries.datum | datum |
| HeightSeries.datum_name | datumName |
| HeightSeries.datum_kind | datumKind |
| HeightSeries.datum_uncertainty_m | datumUncertaintyM |
| HeightSeries.tz | tz |
| HeightSeries.tz_version | tzVersion |
| HeightSeries.release | release |
| HeightSeries.algorithm | algorithm |
| HeightSeries.to_local | toLocal |
| HeightSeries.to_local.tz | tz |
| HeightSeries.offset_id | offsetId |
| HeightSeries.offset_source | offsetSource |
| HeightSeries.offset_source_version | offsetSourceVersion |
| HeightSeries.historical_offsets | historicalOffsets |
| HeightSeries.current_validity | currentValidity |
| HeightSeries.current_accuracy | currentAccuracy |
| HeightSeries.reference_set_id | referenceSetId |
| HeightSeries.reference_source_version | referenceSourceVersion |
| HeightSeries.reference_2020_equivalence | reference2020Equivalence |
| HeightSeries.source_note | sourceNote |
| HeightSeries.units | units |
| ExtremeList | ExtremeList |
| ExtremeList.requested_profile | requestedProfile |
| ExtremeList.resolved_profile | resolvedProfile |
| ExtremeList.selection_status | selectionStatus |
| ExtremeList.selection_evidence | selectionEvidence |
| ExtremeList.source | source |
| ExtremeList.items | items |
| ExtremeList.station_id | stationId |
| ExtremeList.timezone | timezone |
| ExtremeList.method | method |
| ExtremeList.set_id | setId |
| ExtremeList.convention_id | conventionId |
| ExtremeList.astro_table_id | astroTableId |
| ExtremeList.reference_station_id | referenceStationId |
| ExtremeList.reference_bin | referenceBin |
| ExtremeList.datum | datum |
| ExtremeList.datum_name | datumName |
| ExtremeList.datum_kind | datumKind |
| ExtremeList.datum_uncertainty_m | datumUncertaintyM |
| ExtremeList.tz | tz |
| ExtremeList.tz_version | tzVersion |
| ExtremeList.release | release |
| ExtremeList.algorithm | algorithm |
| ExtremeList.to_local | toLocal |
| ExtremeList.to_local.tz | tz |
| ExtremeList.offset_id | offsetId |
| ExtremeList.offset_source | offsetSource |
| ExtremeList.offset_source_version | offsetSourceVersion |
| ExtremeList.historical_offsets | historicalOffsets |
| ExtremeList.current_validity | currentValidity |
| ExtremeList.current_accuracy | currentAccuracy |
| ExtremeList.reference_set_id | referenceSetId |
| ExtremeList.reference_source_version | referenceSourceVersion |
| ExtremeList.reference_2020_equivalence | reference2020Equivalence |
| ExtremeList.source_note | sourceNote |
| ExtremeList.units | units |
| CurrentSeries | CurrentSeries |
| CurrentSeries.requested_profile | requestedProfile |
| CurrentSeries.resolved_profile | resolvedProfile |
| CurrentSeries.selection_status | selectionStatus |
| CurrentSeries.selection_evidence | selectionEvidence |
| CurrentSeries.source | source |
| CurrentSeries.items | items |
| CurrentSeries.station_id | stationId |
| CurrentSeries.timezone | timezone |
| CurrentSeries.method | method |
| CurrentSeries.set_id | setId |
| CurrentSeries.convention_id | conventionId |
| CurrentSeries.astro_table_id | astroTableId |
| CurrentSeries.reference_station_id | referenceStationId |
| CurrentSeries.reference_bin | referenceBin |
| CurrentSeries.datum | datum |
| CurrentSeries.datum_name | datumName |
| CurrentSeries.datum_kind | datumKind |
| CurrentSeries.datum_uncertainty_m | datumUncertaintyM |
| CurrentSeries.bin_number | binNumber |
| CurrentSeries.tz | tz |
| CurrentSeries.tz_version | tzVersion |
| CurrentSeries.release | release |
| CurrentSeries.algorithm | algorithm |
| CurrentSeries.to_local | toLocal |
| CurrentSeries.to_local.tz | tz |
| CurrentSeries.units | units |
| CurrentEventList | CurrentEventList |
| CurrentEventList.requested_profile | requestedProfile |
| CurrentEventList.resolved_profile | resolvedProfile |
| CurrentEventList.selection_status | selectionStatus |
| CurrentEventList.selection_evidence | selectionEvidence |
| CurrentEventList.source | source |
| CurrentEventList.items | items |
| CurrentEventList.station_id | stationId |
| CurrentEventList.timezone | timezone |
| CurrentEventList.method | method |
| CurrentEventList.set_id | setId |
| CurrentEventList.convention_id | conventionId |
| CurrentEventList.astro_table_id | astroTableId |
| CurrentEventList.reference_station_id | referenceStationId |
| CurrentEventList.reference_bin | referenceBin |
| CurrentEventList.datum | datum |
| CurrentEventList.datum_name | datumName |
| CurrentEventList.datum_kind | datumKind |
| CurrentEventList.datum_uncertainty_m | datumUncertaintyM |
| CurrentEventList.bin_number | binNumber |
| CurrentEventList.omitted_event_types | omittedEventTypes |
| CurrentEventList.tz | tz |
| CurrentEventList.tz_version | tzVersion |
| CurrentEventList.release | release |
| CurrentEventList.algorithm | algorithm |
| CurrentEventList.to_local | toLocal |
| CurrentEventList.to_local.tz | tz |
| CurrentEventList.units | units |
| DatumInfo | DatumInfo |
| DatumInfo.set_id | setId |
| DatumInfo.zero | zero |
| DatumInfo.zero_name | zeroName |
| DatumInfo.chart_datum | chartDatum |
| DatumInfo.msl_offset_m | mslOffsetM |
| DatumInfo.levels | levels |
| DatumLevel | DatumLevel |
| DatumLevel.key | key |
| DatumLevel.value_m | valueM |
| DatumLevel.above_chart_m | aboveChartM |
| DatumLevel.kind | kind |
| DatumLevel.method | method |
| DatumLevel.source_name | sourceName |
| DatumLevel.epoch | epoch |
| DatumLevel.data_span | dataSpan |
| DatumLevel.control_station_id | controlStationId |
| DatumLevel.control_set_id | controlSetId |
| DatumLevel.control_source_id | controlSourceId |
| DatumLevel.uncertainty_m | uncertaintyM |
| DatumLevel.uncertainty_basis | uncertaintyBasis |
| DatumLevel.flags | flags |
| DatumLevel.fallback | fallback |
| Ranges | Ranges |
| Ranges.mn | mn |
| Ranges.gt | gt |
| Ranges.dhq | dhq |
| Ranges.dlq | dlq |
| Fallback | Fallback |
| Fallback.reason | reason |
| Fallback.basis | basis |
| Fallback.otc_finding | otcFinding |
| Fallback.preferred_set_id | preferredSetId |
| Fallback.raw | raw |
| SourceRecord | SourceRecord |
| SourceRecord.source | source |
| SourceRecord.source_version | sourceVersion |
| SourceRecord.source_record_id | sourceRecordId |
| SourceRecord.role | role |
| SourceRecord.disposition | disposition |
| SourceRecord.detail | detail |
| SourceRecord.licence_id | licenceId |
| SourceRecord.upstream_licence_id | upstreamLicenceId |
| SourceRecord.published_set_ids | publishedSetIds |
| SourceRecord.provenance | provenance |
| SourceRecord.original_metadata | originalMetadata |
| SourceRecord.original_harmonics | originalHarmonics |
| SourceRecord.licence | licence |
| SourceRecord.upstream_licence | upstreamLicence |
| SourceRecord.raw | raw |
| HistoricalOffsetVintage | HistoricalOffsetVintage |
| HistoricalOffsetVintage.publication_year | publicationYear |
| HistoricalOffsetVintage.source_lifecycle | sourceLifecycle |
| HistoricalOffsetVintage.removal_events | removalEvents |
| HistoricalOffsetVintage.current_validity | currentValidity |
| HistoricalOffsetVintage.current_accuracy | currentAccuracy |
| HistoricalOffsetVintage.reference_2020_equivalence | reference2020Equivalence |
| HistoricalOffsetVintage.reference_2020_equivalence_sha256 | reference2020EquivalenceSha256 |
| HistoricalOffsetProvenance | HistoricalOffsetProvenance |
| HistoricalOffsetProvenance.source_manifest_sha256 | sourceManifestSha256 |
| HistoricalOffsetProvenance.input_sha256 | inputSha256 |
| HistoricalOffsetProvenance.book | book |
| HistoricalOffsetProvenance.annual_table_row | annualTableRow |
| HistoricalOffsetProvenance.printed_page | printedPage |
| HistoricalOffsetProvenance.pdf_page | pdfPage |
| HistoricalOffsetProvenance.raw_row_text | rawRowText |
| HistoricalOffsetProvenance.raw_values_json | rawValuesJson |
| HistoricalOffsetProvenance.id_crosswalk | idCrosswalk |
| HistoricalOffsetProvenance.reference_binding | referenceBinding |
| HistoricalOffsetProvenance.acceptance_report_sha256 | acceptanceReportSha256 |
| DatumPredictionBinding | DatumPredictionBinding |
| DatumPredictionBinding.chart_datum | chartDatum |
| DatumPredictionBinding.status | status |
| DatumPredictionBinding.limitations | limitations |
| DatumPredictionBinding.to_h | (not applicable) |
| DatumDeclaration | DatumDeclaration |
| DatumDeclaration.scope | scope |
| DatumDeclaration.set_id | setId |
| DatumDeclaration.source | source |
| DatumDeclaration.source_record_id | sourceRecordId |
| DatumDeclaration.source_version | sourceVersion |
| DatumDeclaration.disposition | disposition |
| DatumDeclaration.licence_id | licenceId |
| DatumDeclaration.upstream_licence_id | upstreamLicenceId |
| DatumDeclaration.published_set_ids | publishedSetIds |
| DatumDeclaration.field_path | fieldPath |
| DatumDeclaration.candidate | candidate |
| DatumDeclaration.provenance | provenance |
| DatumDeclaration.to_h | (not applicable) |
| DatumAlternativePath | DatumAlternativePath |
| DatumAlternativePath.kind | kind |
| DatumAlternativePath.set_id | setId |
| DatumAlternativePath.offset_id | offsetId |
| DatumAlternativePath.reference_station_id | referenceStationId |
| DatumAlternativePath.chart_datum | chartDatum |
| DatumAlternativePath.datum | datum |
| DatumAlternativePath.qualifications | qualifications |
| DatumAlternativePath.to_h | (not applicable) |
| DatumSources | DatumSources |
| DatumSources.station_id | stationId |
| DatumSources.selected_set_id | selectedSetId |
| DatumSources.prediction_binding | predictionBinding |
| DatumSources.declarations | declarations |
| DatumSources.alternative_paths | alternativePaths |
| DatumSources.to_h | (not applicable) |
| DatumsResult.One.info | DatumInfo? |
| filters.country | country |
| filters.type | type |
| filters.kind | kind |
| filters.source | source |
| filters.source_type | sourceType |
| filters.include_flagged | includeFlagged |
| filters.include_fallback | includeFallback |
| errors.not_found | (returns null) |
| errors.network | NetworkException |
| errors.release_not_found | ReleaseNotFoundException |
| errors.offline_unavailable | OfflineException |
| errors.checksum_mismatch | ChecksumException |
| errors.unsupported_format | UnsupportedFormatException |
| errors.reader_too_old | ReaderTooOldException |
| errors.invalid_release | InvalidReleaseException |
| errors.station_not_found | StationNotFoundException |
| errors.station_removed | StationRemovedException |
| errors.pinned_release | PinnedReleaseException |
| errors.cache | CacheException |
| errors.file_exists | FileExistsException |
| errors.unsupported | UnsupportedException |
| errors.io | FileException |
| errors.invalid_argument | InvalidArgumentException |
| errors.no_constants | NoConstantsException |
| errors.quantity_mismatch | QuantityMismatchException |
| errors.unsupported_convention | UnsupportedConventionException |
| errors.no_astro_table | NoAstroTableException |
| errors.unsupported_constituent | UnsupportedConstituentException |
| errors.time_out_of_range | TimeOutOfRangeException |
| errors.datum_unavailable | DatumUnavailableException |
| errors.bin_not_found | BinNotFoundException |
| errors.extremes_only | ExtremesOnlyException |
| errors.local_time_unavailable | LocalTimeUnavailableException |
| errors.unknown_time_zone | UnknownTimeZoneException |
| errors.reference_unavailable | ReferenceUnavailableException |
| errors.buffer_too_small | (not applicable) |
| errors.out_of_memory | (not applicable) |
| errors.not_built | (not applicable) |
| errors.historical_offsets_excluded | HistoricalOffsetsExcludedException |
| enums.kind | Kind |
| enums.kind.tide | TIDE |
| enums.kind.current | CURRENT |
| enums.kind.(unknown) | OTHER |
| enums.station_type | StationType |
| enums.station_type.reference | REFERENCE |
| enums.station_type.subordinate | SUBORDINATE |
| enums.station_type.(unknown) | OTHER |
| enums.station_status | StationStatus |
| enums.station_status.active | ACTIVE |
| enums.station_status.removed | REMOVED |
| enums.station_status.(unknown) | OTHER |
| enums.removed_reason | RemovedReason |
| enums.removed_reason.merged | MERGED |
| enums.removed_reason.duplicate | DUPLICATE |
| enums.removed_reason.(unknown) | OTHER |
| enums.source_type | SourceType |
| enums.source_type.official | OFFICIAL |
| enums.source_type.gauge | GAUGE |
| enums.source_type.model | MODEL |
| enums.source_type.(unknown) | OTHER |
| enums.quantity | Quantity |
| enums.quantity.water_level | WATER_LEVEL |
| enums.quantity.current | CURRENT |
| enums.quantity.(unknown) | OTHER |
| enums.qc_status | QcStatus |
| enums.qc_status.ok | OK |
| enums.qc_status.flagged | FLAGGED |
| enums.qc_status.no_constants | NO_CONSTANTS |
| enums.qc_status.(unknown) | OTHER |
| enums.loaded_from | LoadedFrom |
| enums.loaded_from.download | DOWNLOAD |
| enums.loaded_from.cache | CACHE |
| enums.loaded_from.cache_after_error | CACHE_AFTER_ERROR |
| enums.loaded_from.file | FILE |
| enums.loaded_from.file_unverified | FILE_UNVERIFIED |
| enums.loaded_from.(unknown) | OTHER |
| enums.phase_reference | PhaseReference |
| enums.phase_reference.greenwich_utc | GREENWICH_UTC |
| enums.phase_reference.local | LOCAL |
| enums.phase_reference.(unknown) | OTHER |
| enums.nodal_handling | NodalHandling |
| enums.nodal_handling.f_u_at_prediction | F_U_AT_PREDICTION |
| enums.nodal_handling.none | NONE |
| enums.nodal_handling.(unknown) | OTHER |
| enums.canary_status | CanaryStatus |
| enums.canary_status.pass | PASS |
| enums.canary_status.fail | FAIL |
| enums.canary_status.not_applicable | NOT_APPLICABLE |
| enums.canary_status.(unknown) | OTHER |
| enums.height_adjusted_type | HeightAdjustedType |
| enums.height_adjusted_type.R | R |
| enums.height_adjusted_type.A | A |
| enums.height_adjusted_type.(unknown) | OTHER |
| enums.dropped_reason | DroppedReason |
| enums.dropped_reason.rayleigh | RAYLEIGH |
| enums.dropped_reason.noise | NOISE |
| enums.dropped_reason.long_period_rule | LONG_PERIOD_RULE |
| enums.dropped_reason.non_tidal_rule | NON_TIDAL_RULE |
| enums.dropped_reason.convention | CONVENTION |
| enums.dropped_reason.other | OTHER |
| enums.dropped_reason.(unknown) | OTHER |
| enums.qc_flag | QcFlagName |
| enums.qc_flag.time_base | TIME_BASE |
| enums.qc_flag.broken_record | BROKEN_RECORD |
| enums.qc_flag.microtidal | MICROTIDAL |
| enums.qc_flag.non_tidal_signal | NON_TIDAL_SIGNAL |
| enums.qc_flag.short_record | SHORT_RECORD |
| enums.qc_flag.sibling_disagreement | SIBLING_DISAGREEMENT |
| enums.qc_flag.carried_over | CARRIED_OVER |
| enums.qc_flag.fallback:time_base_disputed | FALLBACK_TIME_BASE_DISPUTED |
| enums.qc_flag.fallback:time_base_unresolved | FALLBACK_TIME_BASE_UNRESOLVED |
| enums.qc_flag.fallback:refused_fit | FALLBACK_REFUSED_FIT |
| enums.qc_flag.fallback:short_record_uncalibrated | FALLBACK_SHORT_RECORD_UNCALIBRATED |
| enums.qc_flag.fallback:short_record_long_period | FALLBACK_SHORT_RECORD_LONG_PERIOD |
| enums.qc_flag.fallback:published_full_list | FALLBACK_PUBLISHED_FULL_LIST |
| enums.qc_flag.fallback:reliability_withheld | FALLBACK_RELIABILITY_WITHHELD |
| enums.qc_flag.fallback:licence_reading | FALLBACK_LICENCE_READING |
| enums.qc_flag.fallback:datum_gate_failed | FALLBACK_DATUM_GATE_FAILED |
| enums.qc_flag.fallback:not_in_otc_input | FALLBACK_NOT_IN_OTC_INPUT |
| enums.qc_flag.fallback:historical_offsets | FALLBACK_HISTORICAL_OFFSETS |
| enums.qc_flag.(unknown) | OTHER |
| enums.time_base_code | TimeBaseCode |
| enums.time_base_code.verified | VERIFIED |
| enums.time_base_code.corrected | CORRECTED |
| enums.time_base_code.unverified | UNVERIFIED |
| enums.time_base_code.disputed | DISPUTED |
| enums.time_base_code.(unknown) | OTHER |
| enums.decision_tier | DecisionTier |
| enums.decision_tier.rule | RULE |
| enums.decision_tier.review | REVIEW |
| enums.decision_tier.fallback | FALLBACK |
| enums.decision_tier.(unknown) | OTHER |
| enums.decision_outcome | DecisionOutcome |
| enums.decision_outcome.accept | ACCEPT |
| enums.decision_outcome.fallback | FALLBACK |
| enums.decision_outcome.(unknown) | OTHER |
| enums.alias_system | AliasSystem |
| enums.alias_system.noaa | NOAA |
| enums.alias_system.gesla | GESLA |
| enums.alias_system.ticon | TICON |
| enums.alias_system.xtide | XTIDE |
| enums.alias_system.kartverket | KARTVERKET |
| enums.alias_system.slackwater | SLACKWATER |
| enums.alias_system.webcaltides | WEBCALTIDES |
| enums.alias_system.linz | LINZ |
| enums.alias_system.shom | SHOM |
| enums.alias_system.pegelonline | PEGELONLINE |
| enums.alias_system.rws | RWS |
| enums.alias_system.mi | MI |
| enums.alias_system.dmi | DMI |
| enums.alias_system.smhi | SMHI |
| enums.alias_system.fmi | FMI |
| enums.alias_system.uhslc | UHSLC |
| enums.alias_system.(unknown) | OTHER |
| enums.mode | Mode |
| enums.mode.eager | EAGER |
| enums.mode.stream | STREAM |
| enums.mode.(unknown) | OTHER |
| enums.on_network_error | OnNetworkError |
| enums.on_network_error.use_cache | USE_CACHE |
| enums.on_network_error.raise | RAISE |
| enums.on_network_error.(unknown) | OTHER |
| enums.format | Format |
| enums.format.json | JSON |
| enums.format.json.gz | JSON_GZ |
| enums.format.jsonl | JSONL |
| enums.format.(unknown) | OTHER |
| enums.match | Match |
| enums.match.exact | EXACT |
| enums.match.(unknown) | OTHER |
| enums.extreme_type | ExtremeType |
| enums.extreme_type.high | HIGH |
| enums.extreme_type.low | LOW |
| enums.extreme_type.(unknown) | OTHER |
| enums.current_event_type | CurrentEventType |
| enums.current_event_type.max_flood | MAX_FLOOD |
| enums.current_event_type.max_ebb | MAX_EBB |
| enums.current_event_type.slack_before_flood | SLACK_BEFORE_FLOOD |
| enums.current_event_type.slack_before_ebb | SLACK_BEFORE_EBB |
| enums.current_event_type.(unknown) | OTHER |
| enums.prediction_method | PredictionMethod |
| enums.prediction_method.harmonic | HARMONIC |
| enums.prediction_method.folded_offsets | FOLDED_OFFSETS |
| enums.prediction_method.offsets | OFFSETS |
| enums.prediction_method.(unknown) | OTHER |
| enums.fallback_reason | FallbackReason |
| enums.fallback_reason.time_base_disputed | TIME_BASE_DISPUTED |
| enums.fallback_reason.time_base_unresolved | TIME_BASE_UNRESOLVED |
| enums.fallback_reason.refused_fit | REFUSED_FIT |
| enums.fallback_reason.short_record_uncalibrated | SHORT_RECORD_UNCALIBRATED |
| enums.fallback_reason.short_record_long_period | SHORT_RECORD_LONG_PERIOD |
| enums.fallback_reason.published_full_list | PUBLISHED_FULL_LIST |
| enums.fallback_reason.reliability_withheld | RELIABILITY_WITHHELD |
| enums.fallback_reason.licence_reading | LICENCE_READING |
| enums.fallback_reason.datum_gate_failed | DATUM_GATE_FAILED |
| enums.fallback_reason.not_in_otc_input | NOT_IN_OTC_INPUT |
| enums.fallback_reason.historical_offsets | HISTORICAL_OFFSETS |
| enums.fallback_reason.(unknown) | OTHER |
| enums.source_role | SourceRole |
| enums.source_role.gauge_station | GAUGE_STATION |
| enums.source_role.published_harmonic_record | PUBLISHED_HARMONIC_RECORD |
| enums.source_role.model | MODEL |
| enums.source_role.reference | REFERENCE |
| enums.source_role.(unknown) | OTHER |
| enums.source_disposition | SourceDisposition |
| enums.source_disposition.metadata_only | METADATA_ONLY |
| enums.source_disposition.not_fitted | NOT_FITTED |
| enums.source_disposition.licence_restricted | LICENCE_RESTRICTED |
| enums.source_disposition.unavailable | UNAVAILABLE |
| enums.source_disposition.retained | RETAINED |
| enums.source_disposition.(unknown) | OTHER |
<!-- END GENERATED NATIVE NAMES -->
