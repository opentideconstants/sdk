package org.opentideconstants

import java.time.DateTimeException
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.lang.reflect.InvocationTargetException
import java.time.zone.ZoneRulesException
import java.time.zone.ZoneRulesProvider
import java.util.Locale
import kotlin.math.abs

/** Local-time projection for prediction results; all source instants and values are retained. */
internal object Local {
    internal data class Zone(val name: String, val rules: ZoneId, val version: String?)
    internal data class Fields(val localTime: String, val offsetSeconds: Long)

    fun resolve(stationTimezone: String?, requested: String): Zone {
        val name = if (requested == "station") stationTimezone else requested
        if (name == null || name.length > 255 || !Regex("[A-Za-z0-9_+\\-]+(?:/[A-Za-z0-9_+\\-]+)*").matches(name) ||
            name.startsWith("posix/") || name.startsWith("right/") || name in listOf("posixrules", "localtime", "Factory")) {
            throw UnknownTimeZoneException("unknown time zone", mapOf("zone" to name))
        }
        val zone = try { ZoneId.of(name) } catch (error: DateTimeException) {
            throw UnknownTimeZoneException("unknown time zone", mapOf("zone" to name), error)
        }
        val version = try {
            val method = ZoneRulesProvider::class.java.getMethod("getVersions", String::class.java)
            val versions = method.invoke(null, name) as? java.util.NavigableMap<*, *>
            (versions?.keys?.lastOrNull() as? String)?.takeIf { Regex("[0-9]{4}[a-z](?:-rearguard)?").matches(it) }
        } catch (_: NoSuchMethodException) { null }
        catch (_: IllegalAccessException) { null }
        catch (error: InvocationTargetException) {
            if (error.cause is ZoneRulesException) null else throw error.cause ?: error
        }
        return Zone(name, zone, version)
    }

    fun fields(time: Instant, zone: Zone): Fields {
        val wall = time.atZone(zone.rules)
        val offset = wall.offset.totalSeconds
        val magnitude = abs(offset)
        val suffix = String.format(Locale.ROOT, "%s%02d:%02d", if (offset < 0) "-" else "+", magnitude / 3600, magnitude % 3600 / 60) +
            if (magnitude % 60 == 0) "" else String.format(Locale.ROOT, ":%02d", magnitude % 60)
        return Fields(wall.format(DateTimeFormatter.ofPattern("uuuu-MM-dd'T'HH:mm:ss", Locale.ROOT)) + suffix, offset.toLong())
    }

    fun localDatetime(time: Instant, localTime: String?, zoneName: String?): ZonedDateTime? {
        if (localTime == null) return null
        return if (zoneName == null) ZonedDateTime.parse(localTime) else time.atZone(ZoneId.of(zoneName))
    }

    fun localize(result: HeightSeries, tz: String): HeightSeries {
        val zone = resolve(result.timezone, tz)
        val items = result.items.map { item ->
            val local = fields(item.time, zone)
            HeightPoint(item.time, item.heightM, local.localTime, local.offsetSeconds, item.units, item.height).also { it.localZoneName = zone.name }
        }
        return HeightSeries(result.requestedProfile, result.resolvedProfile, result.selectionStatus, result.selectionEvidence, result.source,
            immutableList(items), result.stationId, result.timezone, result.method, result.setId, result.conventionId, result.astroTableId,
            result.referenceStationId, result.referenceBin, result.datum, result.datumName, result.datumKind, result.datumUncertaintyM,
            zone.name, zone.version, result.release, result.algorithm, result.offsetId, result.offsetSource, result.offsetSourceVersion,
            result.historicalOffsets, result.currentValidity, result.currentAccuracy, result.referenceSetId, result.referenceSourceVersion,
            result.reference2020Equivalence, result.sourceNote, result.units)
    }

    fun localize(result: ExtremeList, tz: String): ExtremeList {
        val zone = resolve(result.timezone, tz)
        val items = result.items.map { item ->
            val local = fields(item.time, zone)
            Extreme(item.time, item.type, item.heightM, local.localTime, local.offsetSeconds, item.units, item.height).also { it.localZoneName = zone.name }
        }
        return ExtremeList(result.requestedProfile, result.resolvedProfile, result.selectionStatus, result.selectionEvidence, result.source,
            immutableList(items), result.stationId, result.timezone, result.method, result.setId, result.conventionId, result.astroTableId,
            result.referenceStationId, result.referenceBin, result.datum, result.datumName, result.datumKind, result.datumUncertaintyM,
            zone.name, zone.version, result.release, result.algorithm, result.offsetId, result.offsetSource, result.offsetSourceVersion,
            result.historicalOffsets, result.currentValidity, result.currentAccuracy, result.referenceSetId, result.referenceSourceVersion,
            result.reference2020Equivalence, result.sourceNote, result.units)
    }

    fun localize(result: CurrentSeries, tz: String): CurrentSeries {
        val zone = resolve(result.timezone, tz)
        val items = result.items.map { item ->
            val local = fields(item.time, zone)
            CurrentPoint(item.time, item.velocityMajorMs, item.velocityMinorMs, item.speedMs, item.directionDeg, local.localTime,
                local.offsetSeconds, item.units, item.velocityMajor, item.velocityMinor, item.speed).also { it.localZoneName = zone.name }
        }
        return CurrentSeries(result.requestedProfile, result.resolvedProfile, result.selectionStatus, result.selectionEvidence, result.source,
            immutableList(items), result.stationId, result.timezone, result.method, result.setId, result.conventionId, result.astroTableId,
            result.referenceStationId, result.referenceBin, result.datum, result.datumName, result.datumKind, result.datumUncertaintyM,
            result.binNumber, zone.name, zone.version, result.release, result.algorithm, result.units)
    }

    fun localize(result: CurrentEventList, tz: String): CurrentEventList {
        val zone = resolve(result.timezone, tz)
        val items = result.items.map { item ->
            val local = fields(item.time, zone)
            CurrentEvent(item.time, item.type, item.velocityMs, item.directionDeg, local.localTime, local.offsetSeconds, item.units, item.velocity).also { it.localZoneName = zone.name }
        }
        return CurrentEventList(result.requestedProfile, result.resolvedProfile, result.selectionStatus, result.selectionEvidence, result.source,
            immutableList(items), result.stationId, result.timezone, result.method, result.setId, result.conventionId, result.astroTableId,
            result.referenceStationId, result.referenceBin, result.datum, result.datumName, result.datumKind, result.datumUncertaintyM,
            result.binNumber, result.omittedEventTypes, zone.name, zone.version, result.release, result.algorithm, result.units)
    }
}
