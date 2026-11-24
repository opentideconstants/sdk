package org.opentideconstants

import java.time.Instant

// Compile separately with friend access to exercise the actual internal constructors.
// Default instances deliberately omit units; selected instances supply feet or knots.
private fun verifyUnits(model: String, default: String, selected: String, expected: String, explicit: String) {
    check(default == expected) { "$model default: expected=$expected actual=$default" }
    check(selected == explicit) { "$model selected: expected=$explicit actual=$selected" }
}

private fun heightPointUnits() {
    val default = HeightPoint(
        time = Instant.ofEpochSecond(-1, 999999999), heightM = 1.25, localTime = null,
        utcOffsetS = null, height = 4.1
    )
    val selected = HeightPoint(
        time = Instant.ofEpochSecond(-1, 999999999), heightM = 1.25, localTime = null,
        utcOffsetS = null, units = "feet", height = 4.1
    )
    verifyUnits("HeightPoint", default.units, selected.units, "meters", "feet")
    check(default.heightM == 1.25 && selected.heightM == 1.25)
    check(default.height == 4.1 && selected.height == 4.1)
    check(HeightPoint::class.java.methods.none { it.name == "setUnits" })
    println("PASS HeightPoint.units default=${default.units} selected=${selected.units}; values preserved; read-only")
}

private fun extremeUnits() {
    val default = Extreme(
        time = Instant.ofEpochSecond(-1, 999999999), type = ExtremeType.HIGH, heightM = 1.25,
        localTime = null, utcOffsetS = null, height = 4.1
    )
    val selected = Extreme(
        time = Instant.ofEpochSecond(-1, 999999999), type = ExtremeType.HIGH, heightM = 1.25,
        localTime = null, utcOffsetS = null, units = "feet",
        height = 4.1
    )
    verifyUnits("Extreme", default.units, selected.units, "meters", "feet")
    check(default.heightM == 1.25 && selected.heightM == 1.25)
    check(default.height == 4.1 && selected.height == 4.1)
    check(Extreme::class.java.methods.none { it.name == "setUnits" })
    println("PASS Extreme.units default=${default.units} selected=${selected.units}; values preserved; read-only")
}

private fun currentPointUnits() {
    val default = CurrentPoint(
        time = Instant.ofEpochSecond(-1, 999999999), velocityMajorMs = 1.25, velocityMinorMs = -0.5,
        speedMs = 1.5, directionDeg = null, localTime = null,
        utcOffsetS = null, velocityMajor = 2.5, velocityMinor = -1.0,
        speed = 3.0
    )
    val selected = CurrentPoint(
        time = Instant.ofEpochSecond(-1, 999999999), velocityMajorMs = 1.25, velocityMinorMs = -0.5,
        speedMs = 1.5, directionDeg = null, localTime = null,
        utcOffsetS = null, units = "knots", velocityMajor = 2.5,
        velocityMinor = -1.0, speed = 3.0
    )
    verifyUnits("CurrentPoint", default.units, selected.units, "m/s", "knots")
    check(default.velocityMajorMs == 1.25 && selected.velocityMajorMs == 1.25)
    check(default.velocityMinorMs == -0.5 && selected.velocityMinorMs == -0.5)
    check(default.speedMs == 1.5 && selected.speedMs == 1.5)
    check(default.velocityMajor == 2.5 && selected.velocityMajor == 2.5)
    check(default.velocityMinor == -1.0 && selected.velocityMinor == -1.0)
    check(default.speed == 3.0 && selected.speed == 3.0)
    check(CurrentPoint::class.java.methods.none { it.name == "setUnits" })
    println("PASS CurrentPoint.units default=${default.units} selected=${selected.units}; values preserved; read-only")
}

private fun currentEventUnits() {
    val default = CurrentEvent(
        time = Instant.ofEpochSecond(-1, 999999999), type = CurrentEventType.MAX_FLOOD, velocityMs = 1.25,
        directionDeg = null, localTime = null, utcOffsetS = null,
        velocity = 2.5
    )
    val selected = CurrentEvent(
        time = Instant.ofEpochSecond(-1, 999999999), type = CurrentEventType.MAX_FLOOD, velocityMs = 1.25,
        directionDeg = null, localTime = null, utcOffsetS = null,
        units = "knots", velocity = 2.5
    )
    verifyUnits("CurrentEvent", default.units, selected.units, "m/s", "knots")
    check(default.velocityMs == 1.25 && selected.velocityMs == 1.25)
    check(default.velocity == 2.5 && selected.velocity == 2.5)
    check(CurrentEvent::class.java.methods.none { it.name == "setUnits" })
    println("PASS CurrentEvent.units default=${default.units} selected=${selected.units}; values preserved; read-only")
}

private fun heightSeriesUnits() {
    val default = HeightSeries(
        requestedProfile = null, resolvedProfile = null, selectionStatus = null,
        selectionEvidence = null, source = null, items = emptyList(),
        stationId = null, timezone = null, method = null,
        setId = null, conventionId = null, astroTableId = null,
        referenceStationId = null, referenceBin = null, datum = null,
        datumName = null, datumKind = null, datumUncertaintyM = 0.125,
        tz = null, tzVersion = null, release = null,
        algorithm = null, offsetId = null, offsetSource = null,
        offsetSourceVersion = null, historicalOffsets = false, currentValidity = null,
        currentAccuracy = null, referenceSetId = null, referenceSourceVersion = null,
        reference2020Equivalence = null, sourceNote = null
    )
    val selected = HeightSeries(
        requestedProfile = null, resolvedProfile = null, selectionStatus = null,
        selectionEvidence = null, source = null, items = emptyList(),
        stationId = null, timezone = null, method = null,
        setId = null, conventionId = null, astroTableId = null,
        referenceStationId = null, referenceBin = null, datum = null,
        datumName = null, datumKind = null, datumUncertaintyM = 0.125,
        tz = null, tzVersion = null, release = null,
        algorithm = null, offsetId = null, offsetSource = null,
        offsetSourceVersion = null, historicalOffsets = false, currentValidity = null,
        currentAccuracy = null, referenceSetId = null, referenceSourceVersion = null,
        reference2020Equivalence = null, sourceNote = null, units = "feet"
    )
    verifyUnits("HeightSeries", default.units, selected.units, "meters", "feet")
    check(default.datumUncertaintyM == 0.125 && selected.datumUncertaintyM == 0.125)
    check(HeightSeries::class.java.methods.none { it.name == "setUnits" })
    println("PASS HeightSeries.units default=${default.units} selected=${selected.units}; values preserved; read-only")
}

private fun extremeListUnits() {
    val default = ExtremeList(
        requestedProfile = null, resolvedProfile = null, selectionStatus = null,
        selectionEvidence = null, source = null, items = emptyList(),
        stationId = null, timezone = null, method = null,
        setId = null, conventionId = null, astroTableId = null,
        referenceStationId = null, referenceBin = null, datum = null,
        datumName = null, datumKind = null, datumUncertaintyM = 0.125,
        tz = null, tzVersion = null, release = null,
        algorithm = null, offsetId = null, offsetSource = null,
        offsetSourceVersion = null, historicalOffsets = false, currentValidity = null,
        currentAccuracy = null, referenceSetId = null, referenceSourceVersion = null,
        reference2020Equivalence = null, sourceNote = null
    )
    val selected = ExtremeList(
        requestedProfile = null, resolvedProfile = null, selectionStatus = null,
        selectionEvidence = null, source = null, items = emptyList(),
        stationId = null, timezone = null, method = null,
        setId = null, conventionId = null, astroTableId = null,
        referenceStationId = null, referenceBin = null, datum = null,
        datumName = null, datumKind = null, datumUncertaintyM = 0.125,
        tz = null, tzVersion = null, release = null,
        algorithm = null, offsetId = null, offsetSource = null,
        offsetSourceVersion = null, historicalOffsets = false, currentValidity = null,
        currentAccuracy = null, referenceSetId = null, referenceSourceVersion = null,
        reference2020Equivalence = null, sourceNote = null, units = "feet"
    )
    verifyUnits("ExtremeList", default.units, selected.units, "meters", "feet")
    check(default.datumUncertaintyM == 0.125 && selected.datumUncertaintyM == 0.125)
    check(ExtremeList::class.java.methods.none { it.name == "setUnits" })
    println("PASS ExtremeList.units default=${default.units} selected=${selected.units}; values preserved; read-only")
}

private fun currentSeriesUnits() {
    val default = CurrentSeries(
        requestedProfile = null, resolvedProfile = null, selectionStatus = null,
        selectionEvidence = null, source = null, items = emptyList(),
        stationId = null, timezone = null, method = null,
        setId = null, conventionId = null, astroTableId = null,
        referenceStationId = null, referenceBin = null, datum = null,
        datumName = null, datumKind = null, datumUncertaintyM = 0.125,
        binNumber = null, tz = null, tzVersion = null,
        release = null, algorithm = null
    )
    val selected = CurrentSeries(
        requestedProfile = null, resolvedProfile = null, selectionStatus = null,
        selectionEvidence = null, source = null, items = emptyList(),
        stationId = null, timezone = null, method = null,
        setId = null, conventionId = null, astroTableId = null,
        referenceStationId = null, referenceBin = null, datum = null,
        datumName = null, datumKind = null, datumUncertaintyM = 0.125,
        binNumber = null, tz = null, tzVersion = null,
        release = null, algorithm = null, units = "knots"
    )
    verifyUnits("CurrentSeries", default.units, selected.units, "m/s", "knots")
    check(default.datumUncertaintyM == 0.125 && selected.datumUncertaintyM == 0.125)
    check(CurrentSeries::class.java.methods.none { it.name == "setUnits" })
    println("PASS CurrentSeries.units default=${default.units} selected=${selected.units}; values preserved; read-only")
}

private fun currentEventListUnits() {
    val default = CurrentEventList(
        requestedProfile = null, resolvedProfile = null, selectionStatus = null,
        selectionEvidence = null, source = null, items = emptyList(),
        stationId = null, timezone = null, method = null,
        setId = null, conventionId = null, astroTableId = null,
        referenceStationId = null, referenceBin = null, datum = null,
        datumName = null, datumKind = null, datumUncertaintyM = 0.125,
        binNumber = null, omittedEventTypes = null, tz = null,
        tzVersion = null, release = null, algorithm = null
    )
    val selected = CurrentEventList(
        requestedProfile = null, resolvedProfile = null, selectionStatus = null,
        selectionEvidence = null, source = null, items = emptyList(),
        stationId = null, timezone = null, method = null,
        setId = null, conventionId = null, astroTableId = null,
        referenceStationId = null, referenceBin = null, datum = null,
        datumName = null, datumKind = null, datumUncertaintyM = 0.125,
        binNumber = null, omittedEventTypes = null, tz = null,
        tzVersion = null, release = null, algorithm = null,
        units = "knots"
    )
    verifyUnits("CurrentEventList", default.units, selected.units, "m/s", "knots")
    check(default.datumUncertaintyM == 0.125 && selected.datumUncertaintyM == 0.125)
    check(CurrentEventList::class.java.methods.none { it.name == "setUnits" })
    println("PASS CurrentEventList.units default=${default.units} selected=${selected.units}; values preserved; read-only")
}

fun main() {
    heightPointUnits()
    extremeUnits()
    currentPointUnits()
    currentEventUnits()
    heightSeriesUnits()
    extremeListUnits()
    currentSeriesUnits()
    currentEventListUnits()
    println("PASS 8 canonical model units defaults and explicit selections; zero operation credit")
}
