package org.opentideconstants

import java.time.Instant

fun main(args: Array<String>) {
    val fixturePoint = Extreme(
        Instant.parse("2021-03-13T15:13:32Z"), ExtremeType.HIGH, 0.8654036569743349,
        null, null, "meters", 0.8654036569743349
    )
    val fixtureResult = ExtremeList(
        "observed-best", "observed-best", "unmeasured", null, "noaa", listOf(fixturePoint),
        "OTC-P-0001", "America/New_York", PredictionMethod.HARMONIC, "OTC-P-0001/noaa",
        "predict-greenwich-v1", "otc-test-predict-a", null, null, null, "mean_level", null, null,
        null, null, "20991231.7", "otc-predict-1", null, null, null, false,
        null, null, null, null, null, null, "meters"
    )
    val local = if (args.contains("public")) fixtureResult.toLocal() else Local.localize(fixtureResult, "station")
    check(local.items.single().localTime == "2021-03-13T10:13:32-05:00")
    check(local.items.single().utcOffsetS == -18000L)
    check(local.timezone == "America/New_York" && local.tz == "America/New_York")
    val expectedVersion = java.time.zone.ZoneRulesProvider.getVersions("America/New_York").keys.lastOrNull()
        ?.takeIf { Regex("[0-9]{4}[a-z](?:-rearguard)?").matches(it) }
    check(local.tzVersion == expectedVersion)
    check(local.items.single().height == fixturePoint.height && local.setId == fixtureResult.setId)
    check(Local.localDatetime(fixturePoint.time, null, null) == null)
    val named = Local.resolve("America/New_York", "Asia/Kolkata")
    val fields = Local.fields(Instant.parse("2024-01-10T03:53:25Z"), named)
    check(fields.localTime == "2024-01-10T09:23:25+05:30" && fields.offsetSeconds == 19800L)
    val daylight = Local.fields(Instant.parse("2021-03-14T10:33:38Z"), Local.resolve("America/New_York", "station"))
    check(daylight.localTime == "2021-03-14T06:33:38-04:00" && daylight.offsetSeconds == -14400L)
    check(local.items.single().localDatetime()?.zone?.id == "America/New_York")
    check(local.items.single().localDatetime()?.toInstant() == fixturePoint.time)
    check(runCatching { Local.resolve(null, "station") }.exceptionOrNull() is UnknownTimeZoneException)
    check(runCatching { Local.resolve(null, "Mars/Olympus") }.exceptionOrNull() is UnknownTimeZoneException)
    val height = HeightPoint(fixturePoint.time, 0.5, null, null, "feet", 1.6404199475065615)
    val heightSeries = HeightSeries(null, null, null, null, "source", listOf(height), "station", "America/New_York",
        null, null, null, null, null, null, null, null, null, null, null, null, "release", "algorithm", null, null, null,
        false, null, null, null, null, null, null, "feet")
    val localizedHeight = heightSeries.toLocal()
    check(localizedHeight.items.single().height == height.height && localizedHeight.units == "feet")
    val point = CurrentPoint(fixturePoint.time, 1.2, -0.3, 1.25, 37.0, null, null, "knots", 2.3, -0.5, 2.4)
    val currents = CurrentSeries(null, null, null, null, "source", listOf(point), "station", "America/New_York", null,
        null, null, null, null, null, null, null, null, null, 4, null, null, "release", "algorithm", "knots")
    val localizedCurrent = currents.toLocal()
    check(localizedCurrent.items.single().speed == 2.4 && localizedCurrent.binNumber == 4L)
    val event = CurrentEvent(fixturePoint.time, CurrentEventType.MAX_FLOOD, 1.2, 37.0, null, null, "knots", 2.3)
    val events = CurrentEventList(null, null, null, null, "source", listOf(event), "station", "America/New_York", null,
        null, null, null, null, null, null, null, null, null, 4, listOf(CurrentEventType.MAX_EBB), null, null, "release", "algorithm", "knots")
    val localizedEvent = events.toLocal()
    check(localizedEvent.items.single().velocity == 2.3 && localizedEvent.omittedEventTypes == listOf(CurrentEventType.MAX_EBB))
    check(localizedHeight.items.single().localDatetime()?.zone?.id == "America/New_York")
    check(localizedCurrent.items.single().localDatetime()?.zone?.id == "America/New_York")
    check(localizedEvent.items.single().localDatetime()?.zone?.id == "America/New_York")
    check(height.localDatetime() == null && point.localDatetime() == null && event.localDatetime() == null)
    fun projection(instant: String, requested: String): Extreme {
        val item = Extreme(Instant.parse(instant), ExtremeType.HIGH, 0.5, null, null, "meters", 0.5)
        val result = ExtremeList(null, null, null, null, null, listOf(item), "station", "America/New_York", null,
            null, null, null, null, null, null, null, null, null, null, null, null, null, null, null, null, false,
            null, null, null, null, null, null, "meters")
        return result.toLocal(requested).items.single()
    }
    val oslo = projection("2022-10-30T02:02:35Z", "Europe/Oslo")
    check(oslo.localTime == "2022-10-30T03:02:35+01:00" && oslo.utcOffsetS == 3600L)
    check(oslo.localDatetime()?.zone?.id == "Europe/Oslo")
    val kolkata = projection("2024-01-10T03:53:25Z", "Asia/Kolkata")
    check(kolkata.localTime == "2024-01-10T09:23:25+05:30" && kolkata.utcOffsetS == 19800L)
    check(kolkata.localDatetime()?.zone?.id == "Asia/Kolkata")
    val chatham = projection("2024-04-06T14:35:32Z", "Pacific/Chatham")
    check(chatham.localTime == "2024-04-07T03:20:32+12:45" && chatham.utcOffsetS == 45900L)
    check(chatham.localDatetime()?.zone?.id == "Pacific/Chatham")
    println("PASS station-zone and named-zone fixture conversion")
}
