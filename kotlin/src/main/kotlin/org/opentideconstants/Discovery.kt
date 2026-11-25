package org.opentideconstants

import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/** Selection on authenticated summaries; caller owns policy and station materialization. */
internal object Discovery {
    fun alias(entries: List<IndexEntry>, system: String, aliasId: String): IndexEntry? =
        entries.firstOrNull { entry ->
            entry.status == "active" && entry.summary["aliases"][system].optionalArray()
                .any { it.optionalText() == aliasId }
        }

    fun search(
        entries: List<IndexEntry>, name: String, limit: Long?, match: String?,
        eligible: (IndexEntry) -> Boolean
    ): List<IndexEntry> {
        val query = NameFold.fold(name)
        if (query.isEmpty() || (match != null && match != "exact")) throw InvalidArgumentException("invalid query or match")
        validateLimit(limit)
        fun rank(entry: IndexEntry): Int {
            val folded = entry.summary["name_folded"].optionalText() ?: ""
            return when {
                folded == query -> 0
                match != null -> 4
                folded.startsWith(query) -> 1
                folded.contains(" $query") -> 2
                folded.contains(query) -> 3
                else -> 4
            }
        }
        val selected = entries.filter { eligible(it) && rank(it) < 4 }
            .sortedWith(compareBy<IndexEntry>({ rank(it) }, { it.summary["name_folded"].optionalText() ?: "" }, { it.id }))
        return limited(selected, limit)
    }

    fun bbox(
        entries: List<IndexEntry>, south: Double, west: Double, north: Double, east: Double,
        limit: Long?, eligible: (IndexEntry) -> Boolean
    ): List<IndexEntry> {
        if (!south.isFinite() || !west.isFinite() || !north.isFinite() || !east.isFinite() ||
            south !in -90.0..90.0 || north !in -90.0..90.0 || west !in -180.0..180.0 ||
            east !in -180.0..180.0 || south > north) throw InvalidArgumentException("invalid bounds")
        validateLimit(limit)
        return limited(entries.filter { entry ->
            val lat = entry.summary["lat"].optionalNumber()
            val lon = entry.summary["lon"].optionalNumber()
            eligible(entry) && lat != null && lon != null && lat >= south && lat <= north &&
                if (west <= east) lon >= west && lon <= east else lon >= west || lon <= east
        }, limit)
    }

    fun near(
        entries: List<IndexEntry>, lat: Double, lon: Double, radiusKm: Double,
        limit: Long?, eligible: (IndexEntry) -> Boolean
    ): List<Pair<Double, IndexEntry>> {
        if (!lat.isFinite() || !lon.isFinite() || lat !in -90.0..90.0 || lon !in -180.0..180.0 ||
            radiusKm.isNaN() || radiusKm < 0.0) throw InvalidArgumentException("invalid geometry")
        validateLimit(limit)
        val radians = Math.PI / 180.0
        val selected = entries.mapNotNull { entry ->
            if (!eligible(entry)) return@mapNotNull null
            val entryLat = entry.summary["lat"].optionalNumber() ?: return@mapNotNull null
            val entryLon = entry.summary["lon"].optionalNumber() ?: return@mapNotNull null
            val p = lat * radians
            val p2 = entryLat * radians
            val delta = (entryLon - lon) * radians
            val a = sin((p2 - p) / 2).let { it * it } + cos(p) * cos(p2) * sin(delta / 2).let { it * it }
            val distance = 2 * 6371.0088 * asin(min(1.0, sqrt(a)))
            if (distance <= radiusKm) distance to entry else null
        }.sortedWith(compareBy<Pair<Double, IndexEntry>>({ it.first }, { it.second.id }))
        return limited(selected, limit)
    }

    private fun validateLimit(limit: Long?) {
        if (limit != null && limit <= 0) throw InvalidArgumentException("invalid limit")
    }

    private fun <T> limited(values: List<T>, limit: Long?): List<T> =
        if (limit == null || limit >= values.size.toLong()) values else values.take(limit.toInt())
}
