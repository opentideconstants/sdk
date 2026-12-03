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
    ): List<IndexEntry> = search(entries, name, limit, match, {}, eligible)

    fun search(
        entries: List<IndexEntry>, name: String, limit: Long?, match: String?,
        prepare: (List<IndexEntry>) -> Unit, eligible: (IndexEntry) -> Boolean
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
        val ranked = entries.filter { rank(it) < 4 }
            .sortedWith(compareBy<IndexEntry>({ rank(it) }, { it.summary["name_folded"].optionalText() ?: "" }, { it.id }))
        return selected(ranked, limit, { it }, eligible, prepare)
    }

    fun bbox(
        entries: List<IndexEntry>, south: Double, west: Double, north: Double, east: Double,
        limit: Long?, eligible: (IndexEntry) -> Boolean
    ): List<IndexEntry> = bbox(entries, south, west, north, east, limit, {}, eligible)

    fun bbox(
        entries: List<IndexEntry>, south: Double, west: Double, north: Double, east: Double,
        limit: Long?, prepare: (List<IndexEntry>) -> Unit, eligible: (IndexEntry) -> Boolean
    ): List<IndexEntry> {
        if (!south.isFinite() || !west.isFinite() || !north.isFinite() || !east.isFinite() ||
            south !in -90.0..90.0 || north !in -90.0..90.0 || west !in -180.0..180.0 ||
            east !in -180.0..180.0 || south > north) throw InvalidArgumentException("invalid bounds")
        validateLimit(limit)
        val inside = entries.filter { entry ->
            val lat = entry.summary["lat"].optionalNumber()
            val lon = entry.summary["lon"].optionalNumber()
            lat != null && lon != null && lat >= south && lat <= north &&
                if (west <= east) lon >= west && lon <= east else lon >= west || lon <= east
        }
        return selected(inside, limit, { it }, eligible, prepare)
    }

    fun near(
        entries: List<IndexEntry>, lat: Double, lon: Double, radiusKm: Double,
        limit: Long?, eligible: (IndexEntry) -> Boolean
    ): List<Pair<Double, IndexEntry>> = near(entries, lat, lon, radiusKm, limit, {}, eligible)

    fun near(
        entries: List<IndexEntry>, lat: Double, lon: Double, radiusKm: Double,
        limit: Long?, prepare: (List<IndexEntry>) -> Unit, eligible: (IndexEntry) -> Boolean
    ): List<Pair<Double, IndexEntry>> {
        if (!lat.isFinite() || !lon.isFinite() || lat !in -90.0..90.0 || lon !in -180.0..180.0 ||
            radiusKm.isNaN() || radiusKm < 0.0) throw InvalidArgumentException("invalid geometry")
        validateLimit(limit)
        val radians = Math.PI / 180.0
        val within = entries.mapNotNull { entry ->
            val entryLat = entry.summary["lat"].optionalNumber() ?: return@mapNotNull null
            val entryLon = entry.summary["lon"].optionalNumber() ?: return@mapNotNull null
            val p = lat * radians
            val p2 = entryLat * radians
            val delta = (entryLon - lon) * radians
            val a = sin((p2 - p) / 2).let { it * it } + cos(p) * cos(p2) * sin(delta / 2).let { it * it }
            val distance = 2 * 6371.0088 * asin(min(1.0, sqrt(a)))
            if (distance <= radiusKm) distance to entry else null
        }.sortedWith(compareBy<Pair<Double, IndexEntry>>({ it.first }, { it.second.id }))
        return selected(within, limit, { it.second }, eligible, prepare)
    }

    /** Station records read ahead per batch. A batch is at most what the query can still use. */
    private const val BATCH_RECORDS = 64

    /** The items, in order, whose entries are eligible, at most limit of them. The index tests (bounds, distance,
     * name) come first; eligibility, which can read station records, runs a batch at a time after prepare reads the
     * batch's records ahead. */
    private fun <T> selected(items: List<T>, limit: Long?, entry: (T) -> IndexEntry,
        eligible: (IndexEntry) -> Boolean, prepare: (List<IndexEntry>) -> Unit): List<T> {
        val out = ArrayList<T>()
        var start = 0
        while (start < items.size && (limit == null || out.size < limit)) {
            val window = if (limit == null) BATCH_RECORDS else maxOf(1L, minOf(BATCH_RECORDS.toLong(), limit - out.size)).toInt()
            val batch = items.subList(start, minOf(items.size, start + window))
            prepare(batch.map(entry))
            for (item in batch) {
                if (eligible(entry(item))) {
                    out.add(item)
                    if (limit != null && out.size >= limit) break
                }
            }
            start += batch.size
        }
        return out
    }

    private fun validateLimit(limit: Long?) {
        if (limit != null && limit <= 0) throw InvalidArgumentException("invalid limit")
    }

    private fun <T> limited(values: List<T>, limit: Long?): List<T> =
        if (limit == null || limit >= values.size.toLong()) values else values.take(limit.toInt())
}
