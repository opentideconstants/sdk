package org.opentideconstants

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin

internal class HarmonicSum(
    val table: JsonValue.Object,
    constituents: List<JsonValue>,
    amplitude: String = "amplitude_m",
    phase: String = "phase_deg",
    var mean: Double = 0.0,
    multiplier: Double = 1.0,
    shiftHours: Double = 0.0,
    val daily: Boolean = false
) {
    private data class Term(val row: JsonValue.Object, val fact: JsonValue, val speed: Double, val amplitude: Double, val phase: Double)
    private data class YearTerm(val speed: Double, val amplitude: Double, val argument: Double, val omega: Double)
    private val terms: List<Term>
    val shiftSeconds = if (daily) shiftHours * 3600.0 else 0.0
    private val years = mutableMapOf<Int, Pair<Double, List<YearTerm>>>()
    private var dailyCache: Triple<Double, Double, List<YearTerm>>? = null

    init {
        AstroMath.validate(table)
        val facts = if (daily) DailyAstronomy.facts() else JsonValue.Null
        terms = constituents.map { constituent ->
            val name = constituent["name"].requiredText()
            val row = AstroMath.row(table, name)
            val speed = if (daily) number(constituent["speed_deg_per_hour"])
                ?: throw UnsupportedException("daily constituent has no native speed")
            else number(row["speed_deg_per_hour"]) ?: throw InvalidReleaseException("missing constituent speed")
            val fact = facts[name]
            if (daily && fact === JsonValue.Null) throw UnsupportedConstituentException("missing daily constituent", mapOf("constituent" to name))
            Term(row, fact, speed, multiplier * (number(constituent[amplitude]) ?: 0.0),
                AstroMath.reducedAngle((number(constituent[phase]) ?: 0.0) + speed * if (daily) 0.0 else shiftHours))
        }
    }

    private fun yearData(year: Int): Pair<Double, List<YearTerm>> = years.getOrPut(year) {
        val index = AstroMath.index(table, year)
        val data = AstroMath.yearStart(year).toDouble() to terms.map { term ->
            YearTerm(term.speed, number(term.row["f"].arrayValue()[index])!! * term.amplitude,
                number(term.row["v0u_deg"].arrayValue()[index])!! - term.phase, term.speed * RAD)
        }
        if (years.size >= 4) years.clear()
        data
    }

    private fun segmentData(seconds: Double, year: Int? = null): Pair<Double, List<YearTerm>> {
        val effective = seconds - shiftSeconds
        val y = if (daily) utcYear(effective) else year ?: utcYear(seconds)
        val annual = yearData(y)
        if (!daily) return annual
        val noon = floor(effective / 86400.0) * 86400.0 + 43200.0
        dailyCache?.let { if (it.first == noon && it.second == annual.first) return it.second to it.third }
        val mid = (annual.first + AstroMath.yearStart(y + 1)) / 2.0
        val day = DailyAstronomy(noon.toLong())
        val reference = DailyAstronomy(mid.toLong())
        val adjusted = terms.zip(annual.second).map { (term, base) ->
            val fact = term.fact.objectValue()
            val (f, u) = day.correction(fact)
            val (f0, u0) = reference.correction(fact)
            if (!f0.isFinite() || f0 <= 0.0) throw UnsupportedException("invalid daily reference factor")
            val k = number(fact["angular_weights"]["q"]) ?: 0.0
            YearTerm(base.speed, base.amplitude * f / f0, base.argument + u - u0 - k * (day.p - reference.p), base.omega)
        }
        dailyCache = Triple(noon, annual.first, adjusted)
        return annual.first to adjusted
    }

    fun value(seconds: Double, year: Int? = null, derivative: Boolean = false, segment: Double? = null): Double {
        val (origin, values) = segmentData(segment ?: seconds, year)
        val delta = (seconds - shiftSeconds - origin) / 3600.0
        var result = 0.0
        for (term in values) {
            val angle = AstroMath.reducedAngle(term.speed * delta + term.argument) * RAD
            result += if (derivative) -term.amplitude * term.omega * sin(angle) else term.amplitude * cos(angle)
        }
        return if (derivative) result else result + mean
    }

    fun bound(year: Int, derivative: Boolean, segment: Double? = null): Double =
        segmentData(segment ?: AstroMath.yearStart(year).toDouble(), year).second.sumOf {
            abs(it.amplitude) * it.omega.pow(if (derivative) 2 else 1)
        }

    fun error(year: Int, a: Double, b: Double, derivative: Boolean, segment: Double? = null): Double {
        val (origin, values) = segmentData(segment ?: AstroMath.yearStart(year).toDouble(), year)
        val delta = max(abs(a - shiftSeconds - origin), abs(b - shiftSeconds - origin)) / 3600.0
        return 4.0 * Math.ulp(1.0) * values.sumOf {
            abs(it.amplitude) * (if (derivative) it.omega else 1.0) * (abs(it.omega * delta) + 2.0 * Math.PI)
        }
    }

    private companion object {
        const val RAD = Math.PI / 180.0
        fun number(value: JsonValue): Double? = when (value) {
            is JsonValue.Integer -> value.value.toDouble()
            is JsonValue.Number -> value.value
            else -> null
        }
        fun utcYear(seconds: Double): Int = AstroMath.utcYear(floor(seconds).toLong())
    }
}

internal data class HarmonicEvent(val time: Double, val kind: String, val value: Double)

internal fun harmonicEvents(total: HarmonicSum, start: Double, stop: Double, slack: Boolean = false): List<HarmonicEvent> =
    unroundedHarmonicEvents(total, start, stop, slack).filter { start <= floor(it.time + 0.5) && floor(it.time + 0.5) < stop }

internal fun unroundedHarmonicEvents(total: HarmonicSum, start: Double, stop: Double, slack: Boolean = false): List<HarmonicEvent> {
    if (start == stop) return emptyList()
    val first = floor(start / 360.0) * 360.0 - 3600.0
    val last = ceil((stop + 3600.0 - first) / 360.0) * 360.0 + first
    var point = first
    while (point <= last) { AstroMath.index(total.table, AstroMath.utcYear(floor(point).toLong())); point += 360.0 }
    val derivative = !slack
    val roots = mutableListOf<HarmonicEvent>()
    var left = first
    while (left < last) {
        val segment = left
        val year = AstroMath.utcYear(floor(left).toLong())
        val rightEdge = if (total.daily) min(left + 360.0, (floor((left - total.shiftSeconds) / 86400.0) + 1) * 86400.0 + total.shiftSeconds) else left + 360.0
        val bound = total.bound(year, derivative, segment)
        fun value(time: Double) = total.value(time, year, derivative, segment)
        fun subdivide(leftValue: Double, rightValue: Double, fa: Double, fb: Double, depth: Int) {
            var a = leftValue
            var b = rightValue
            val margin = bound * ((b - a) / 3600.0) * (1.0 + 1e-9) + 2.0 * total.error(year, a, b, derivative, segment) + 1e-12 * max(1.0, bound)
            if (abs(fa) + abs(fb) > margin) return
            if (depth < 9) {
                val middle = (a + b) / 2.0
                val fm = value(middle)
                subdivide(a, middle, fa, fm, depth + 1)
                subdivide(middle, b, fm, fb, depth + 1)
                return
            }
            if (total.daily && rightValue == rightEdge && fb == 0.0 && (rightEdge - total.shiftSeconds) % 86400.0 == 0.0) return
            val falling = fa > 0 && fb <= 0
            val rising = fa < 0 && fb >= 0
            if (!falling && !rising) return
            while (b - a > 0.01) {
                val middle = (a + b) / 2.0
                val fm = value(middle)
                if ((falling && fm > 0) || (rising && fm < 0)) a = middle else b = middle
            }
            val root = (a + b) / 2.0
            if (total.daily && (root <= segment || root >= rightEdge)) return
            val kind = if (slack) { if (falling) "slack_before_ebb" else "slack_before_flood" } else { if (falling) "high" else "low" }
            roots.add(HarmonicEvent(root, kind, if (slack) 0.0 else total.value(root, year, segment = segment)))
        }
        subdivide(left, rightEdge, value(left), value(rightEdge), 0)
        left = rightEdge
    }
    val firstYear = AstroMath.utcYear(floor(first).toLong())
    val lastYear = AstroMath.utcYear(floor(last).toLong())
    if (!total.daily && firstYear < lastYear) {
        for (year in firstYear + 1..lastYear) {
            val boundary = AstroMath.yearStart(year).toDouble()
            if (!(first < boundary && boundary < last)) continue
            val old = total.value(boundary, year - 1, derivative)
            val new = total.value(boundary, year, derivative)
            if (old == 0.0 || new == 0.0 || (old > 0) == (new > 0)) continue
            val l = roots.lastOrNull { it.time <= boundary }
            val r = roots.firstOrNull { it.time > boundary }
            if (l != null && r != null && r.time - l.time < 3600.0) {
                val loser = if (slack) r else if (eventSurvivor(listOf(l, r, l), false) == l) r else l
                roots.remove(loser)
            } else {
                val kind = if (slack) { if (new > 0) "slack_before_flood" else "slack_before_ebb" } else { if (old > 0) "high" else "low" }
                roots.add(HarmonicEvent(boundary, kind, if (slack) 0.0 else total.value(boundary, year)))
            }
            roots.sortWith(java.util.Comparator { a, b -> a.time.compareTo(b.time) })
        }
    }
    if (total.daily) {
        var boundary = (floor((first - total.shiftSeconds) / 86400.0) + 1) * 86400.0 + total.shiftSeconds
        while (boundary < last) {
            val before = boundary - 0.01
            val after = boundary + 0.01
            val oldYear = AstroMath.utcYear(floor(before).toLong())
            val newYear = AstroMath.utcYear(floor(boundary).toLong())
            val oldHeight = total.value(boundary, oldYear, segment = before)
            val newHeight = total.value(boundary, newYear, segment = boundary)
            val oldD = total.value(boundary, oldYear, true, before)
            val newD = total.value(boundary, newYear, true, boundary)
            if (oldHeight == newHeight && oldD == 0.0 && newD == 0.0) {
                val l = total.value(before, oldYear, true, before)
                val r = total.value(after, newYear, true, boundary)
                if (l > 0 && r < 0) roots.add(HarmonicEvent(boundary, "high", newHeight))
                if (l < 0 && r > 0) roots.add(HarmonicEvent(boundary, "low", newHeight))
            }
            boundary += 86400.0
        }
        roots.sortWith(java.util.Comparator { a, b -> a.time.compareTo(b.time) })
    }
    val kept = mutableListOf<HarmonicEvent>()
    val cluster = mutableListOf<HarmonicEvent>()
    for (candidate in roots) {
        if (cluster.isNotEmpty() && candidate.time - cluster.last().time >= 1.0) {
            eventSurvivor(cluster, slack)?.let { kept.add(it) }
            cluster.clear()
        }
        cluster.add(candidate)
    }
    eventSurvivor(cluster, slack)?.let { kept.add(it) }
    return kept
}

private fun eventSurvivor(cluster: List<HarmonicEvent>, slack: Boolean): HarmonicEvent? {
    if (cluster.isEmpty() || cluster.size % 2 == 0) return null
    if (slack) return cluster[2 * ((cluster.size - 1) / 4)]
    val high = cluster.first().kind == "high"
    var best = cluster.first()
    for (candidate in cluster) {
        if (candidate.kind != best.kind) continue
        val better = if (high) candidate.value > best.value else candidate.value < best.value
        if (better || (candidate.value == best.value && candidate.time < best.time)) best = candidate
    }
    return best
}
