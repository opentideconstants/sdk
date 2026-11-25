package org.opentideconstants

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import kotlin.math.floor

internal object AstroMath {
    fun utcYear(seconds: Long): Int = Instant.ofEpochSecond(seconds).atOffset(ZoneOffset.UTC).year

    fun yearStart(year: Int): Long = LocalDate.of(year, 1, 1).atStartOfDay().toEpochSecond(ZoneOffset.UTC)

    fun reducedAngle(value: Double): Double {
        val reduced = value - 360.0 * floor(value / 360.0)
        return if (reduced == 360.0) 0.0 else reduced
    }

    fun validate(table: JsonValue.Object) {
        val id = table["astro_table_id"].optionalText() ?: ""
        fun bad(detail: String): Nothing = throw InvalidArgumentException("astro table \"$id\" $detail")
        val first = (table["first_year"] as? JsonValue.Integer)?.value ?: bad("first_year and last_year must be ordered integers")
        val last = (table["last_year"] as? JsonValue.Integer)?.value ?: bad("first_year and last_year must be ordered integers")
        if (first > last || last - first < 0 || last - first >= Int.MAX_VALUE) bad("year range is too large")
        val rows = table["constituents"] as? JsonValue.Object ?: bad("constituents must be an object")
        val width = (last - first + 1).toInt()
        for ((name, row) in rows.values) {
            if (row !is JsonValue.Object) bad("row \"$name\": must be an object")
            for (key in listOf("v0u_deg", "f")) {
                val values = (row[key] as? JsonValue.Array)?.values ?: bad("row \"$name\": $key must contain $width numbers")
                if (values.size != width || values.any { value -> number(value)?.isFinite() != true }) bad("row \"$name\": $key must contain $width numbers")
            }
            if (row["speed_deg_per_hour"] !== JsonValue.Null) {
                val speed = number(row["speed_deg_per_hour"]) ?: bad("row \"$name\": speed_deg_per_hour must be a nonnegative number")
                if (!speed.isFinite() || speed < 0) bad("row \"$name\": speed_deg_per_hour must be a nonnegative number")
            }
        }
    }

    fun index(table: JsonValue.Object, year: Int): Int {
        val first = (table["first_year"] as JsonValue.Integer).value
        val last = (table["last_year"] as JsonValue.Integer).value
        if (year.toLong() !in first..last) throw TimeOutOfRangeException("year $year is outside the astro table", mapOf("first_year" to first, "last_year" to last))
        return (year - first).toInt()
    }

    fun row(table: JsonValue.Object, name: String): JsonValue.Object {
        val value = table["constituents"][name] as? JsonValue.Object
        if (value == null || number(value["speed_deg_per_hour"]) == null) throw UnsupportedConstituentException("unsupported constituent $name", mapOf("constituent" to name))
        return value
    }

    fun equilibrium(table: JsonValue.Object, name: String, seconds: Long): Double {
        val row = row(table, name)
        val year = utcYear(seconds)
        val value = number(row["v0u_deg"].arrayValue()[index(table, year)])!!
        return reducedAngle(value + number(row["speed_deg_per_hour"])!! * ((seconds - yearStart(year)) / 3600.0))
    }

    fun nodeFactor(table: JsonValue.Object, name: String, seconds: Long): Double =
        number(row(table, name)["f"].arrayValue()[index(table, utcYear(seconds))])!!

    private fun number(value: JsonValue): Double? = when (value) {
        is JsonValue.Integer -> value.value.toDouble()
        is JsonValue.Number -> value.value
        else -> null
    }
}
