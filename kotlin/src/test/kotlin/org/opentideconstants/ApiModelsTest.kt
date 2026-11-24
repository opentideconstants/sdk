package org.opentideconstants

import java.time.Instant

// Native consumer: compiled separately against the SDK, with friend access only
// for internal model construction. Public calls below also check named arguments.
private fun declarations(client: OpenTideConstants, release: Release, station: Station) {
    val count: Int = release.stationCount
    val timestamp: Instant? = release.created
    val names: List<String> = release.constituentNames
    val aliases: Map<String, List<String>> = station.aliases
    val nullableName: String? = station.name
    release.stations(country = null, type = null, kind = null, source = null,
        sourceType = null, includeFlagged = false, includeFallback = false)
    client.nearest(lat = 0.0, lon = 0.0, maxKm = null, country = null,
        type = null, kind = null, source = null, sourceType = null,
        includeFlagged = false, includeFallback = false)
    client.heights(station = station, start = Instant.EPOCH, stop = Instant.EPOCH)
    client.heights(stationId = "station", start = Instant.EPOCH, stop = Instant.EPOCH)
    check(count >= 0 && timestamp == null && names.isEmpty() && aliases.isEmpty() && nullableName == null)
}

private fun releaseWithCreated(created: Instant?): Release = Release(
    datestamp = "test", created = created, formatVersion = "1",
    zenodoVersionDoi = null, conceptDoi = null, sourceVersions = emptyMap(),
    buildCommit = null, changelogUrl = null, files = emptyList(),
    conventions = emptyList(), licences = emptyList(), constituentNames = emptyList(),
    stats = Stats(emptyMap(), emptyMap(), emptyMap(), emptyMap(), emptyMap()),
    stationCount = 0, tombstoneCount = 0, citation = "", historicalOffsetsPolicy = ""
)

private fun storedInstants() {
    val failures = mutableListOf<String>()
    fun verify(field: String, input: Instant?, actual: Instant?) {
        val passed = if (input == null) actual == null else
            actual != null && actual.epochSecond == input.epochSecond && actual.nano == 0
        println("${if (passed) "PASS" else "FAIL"} $field " +
            "inputSeconds=${input?.epochSecond} inputNano=${input?.nano} " +
            "actualSeconds=${actual?.epochSecond} actualNano=${actual?.nano}")
        if (!passed) failures.add(field)
    }
    val inputs = listOf(
        Instant.ofEpochSecond(-1, 999999999),
        Instant.ofEpochSecond(1, 123456789),
        Instant.ofEpochSecond(-1),
        Instant.ofEpochSecond(1),
        Instant.EPOCH
    )
    for (input in inputs) {
        val span = RecordSpan(start = input, end = input, goodSamples = null)
        val build = ProvenanceBuild(null, input, input, null, null)
        verify("RecordSpan.start", input, span.start)
        verify("RecordSpan.end", input, span.end)
        verify("ProvenanceBuild.builtAt", input, build.builtAt)
        verify("ProvenanceBuild.fetchedAt", input, build.fetchedAt)
        verify("Release.created", input, releaseWithCreated(input).created)
        verify("HeightPoint.time", input, HeightPoint(input, 0.0, null, null, "m", 0.0).time)
        verify("Extreme.time", input, Extreme(input, ExtremeType.HIGH, 0.0, null, null, "m", 0.0).time)
        verify("CurrentPoint.time", input,
            CurrentPoint(input, 0.0, 0.0, 0.0, null, null, null, "m/s", 0.0, 0.0, 0.0).time)
        verify("CurrentEvent.time", input,
            CurrentEvent(input, CurrentEventType.MAX_FLOOD, 0.0, null, null, null, "m/s", 0.0).time)
    }
    val span = RecordSpan(null, null, null)
    val build = ProvenanceBuild(null, null, null, null, null)
    verify("RecordSpan.start", null, span.start)
    verify("RecordSpan.end", null, span.end)
    verify("ProvenanceBuild.builtAt", null, build.builtAt)
    verify("ProvenanceBuild.fetchedAt", null, build.fetchedAt)
    verify("Release.created", null, releaseWithCreated(null).created)
    check(failures.isEmpty()) { "Stored Instant failures: ${failures.size}: $failures" }
    println("PASS 9 stored Instant fields; 50 checks; positive/negative fractions, whole seconds, epoch and supported nulls; zero operation credit")
}

fun main() {
    storedInstants()
    val file = FileInfo("data.jsonl", null, Long.MAX_VALUE, null)
    val size: Long? = file.size
    check(file.name == "data.jsonl" && file.url == null && size == Long.MAX_VALUE)
    val result = UpdateResult(true, "old", null)
    check(result.updated && result.from == "old" && result.to == null)
    check(Kind.OTHER.value == "other")
    check(StationType.REFERENCE.value == "reference")
    val cause = IllegalStateException("native cause")
    val error: OpenTideConstantsException = NetworkException("network failed", mapOf("attempt" to 1L), cause)
    check(Exception::class.java.isInstance(error) && error.code == "network")
    check(error.message == "network failed" && error.fields["attempt"] == 1L && error.cause === cause)
    check(NetworkException::class.java.superclass == OpenTideConstantsException::class.java)
    val info = DatumInfo(null, null, null, null, null, emptyList())
    val one: DatumsResult = DatumsResult.One(info)
    val all: DatumsResult = DatumsResult.All(listOf(info))
    check(one is DatumsResult.One && one.info === info)
    check(all is DatumsResult.All && all.infos.single() === info)
    val ranges = Ranges(null, 2.0, null, null)
    check(ranges.mn == null && ranges.gt == 2.0)
    check(FileInfo::class.java.methods.none { it.name.startsWith("set") })
    println("PASS native JVM model representation, public types/defaults/overloads, Long/Int/nullability, OTHER, direct exceptions, untagged One/All; zero operation credit")
}
