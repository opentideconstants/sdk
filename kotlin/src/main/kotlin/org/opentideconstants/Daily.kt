package org.opentideconstants

import kotlin.math.acos
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

internal class DailyAstronomy(seconds: Long) {
    val p: Double
    private val node: Double
    private val p1: Double
    private val angles: Map<String, Double>
    private val factors: Map<String, Double>

    init {
        val t = (seconds.toDouble() + 2209032000.0) / 3155760000.0
        p = 334 + 19.0 / 60 + 40.87 / 3600 + (3960 + 392515.94 / 3600) * t - (37.24 / 3600) * t * t - (0.045 / 3600) * t * t * t
        p1 = 281 + 13.0 / 60 + 15.0 / 3600 + (6189.03 / 3600) * t + (1.63 / 3600) * t * t + (0.012 / 3600) * t * t * t
        node = 259 + 10.0 / 60 + 57.12 / 3600 - (1800 + 482912.63 / 3600) * t + (7.58 / 3600) * t * t + (0.008 / 3600) * t * t * t
        val rad = Math.PI / 180.0
        val w = (23 + 27.0 / 60 + 8.26 / 3600) * rad
        val j = (5 + 8.0 / 60 + 43.3546 / 3600) * rad
        val n = node * rad
        val i = acos(cos(w) * cos(j) - sin(w) * sin(j) * cos(n))
        val nu = asin(sin(j) * sin(n) / sin(i))
        val xi = node - atan2(sin(w) * sin(n) / sin(i), cos(n) * cos(nu) + sin(n) * sin(nu) * cos(w)) / rad
        val prime = atan2(sin(2 * i) * sin(nu), sin(2 * i) * cos(nu) + 0.3347) / rad
        val doublePrime = atan2(sin(i).pow(2) * sin(2 * nu), sin(i).pow(2) * cos(2 * nu) + 0.0727) / rad
        val perigee = (p - xi) * rad
        val q = atan2(0.483 * sin(perigee), cos(perigee)) / rad
        val r = atan2(sin(2 * perigee), 1 / (6 * tan(i / 2).pow(2)) - cos(2 * perigee)) / rad
        angles = mapOf("xi" to xi, "nu" to nu / rad, "nu_prime" to prime, "twice_nu_double_prime" to doublePrime,
            "q" to q, "r" to r, "perigee_minus_xi_minus_q" to p - xi - q)
        val s = sin(i)
        val c = cos(i / 2)
        val h = sin(i / 2)
        val f75 = s * c * c / 0.38
        val f78 = c.pow(4) / 0.9154
        factors = mapOf("73" to (2.0 / 3 - s * s) / 0.5021, "74" to s * s / 0.1578, "75" to f75,
            "76" to sin(2 * i) / 0.7214, "77" to s * h * h / 0.0164, "78" to f78, "79" to s * s / 0.1565,
            "144" to (1 - 10 * h * h + 15 * h.pow(4)) * c * c / 0.5873, "149" to c.pow(6) / 0.8758,
            "206" to f75 * sqrt(2.31 + 1.435 * cos(2 * perigee)),
            "215" to f78 * sqrt(1 - 12 * tan(i / 2).pow(2) * cos(2 * perigee) + 36 * tan(i / 2).pow(4)),
            "227" to sqrt(0.8965 * sin(2 * i).pow(2) + 0.6001 * sin(2 * i) * cos(nu) + 0.1006),
            "235" to sqrt(19.0444 * s.pow(4) + 2.7702 * s * s * cos(2 * nu) + 0.0981))
    }

    fun correction(fact: JsonValue.Object): Pair<Double, Double> {
        val rad = Math.PI / 180.0
        if (fact["harmonic_satellites"] !== JsonValue.Null) {
            var x = 1.0
            var y = 0.0
            for (item in fact["harmonic_satellites"].arrayValue()) {
                val theta = ((item["phase_degrees"].optionalNumber() ?: 0.0) + (item["perigee"].optionalNumber() ?: 0.0) * p +
                    (item["node"].optionalNumber() ?: 0.0) * node + (item["solar_perigee"].optionalNumber() ?: 0.0) * p1) * rad
                val weight = item["weight"].optionalNumber() ?: 0.0
                x += weight * cos(theta)
                y += weight * sin(theta)
            }
            return hypot(x, y) to atan2(y, x) / rad
        }
        var factor = 1.0
        var angle = 0.0
        val powers = (fact["factor_powers"] as? JsonValue.Object)?.values.orEmpty()
        for (key in powers.keys.sorted()) {
            val base = factors[key] ?: throw UnsupportedException("unknown daily factor $key")
            factor *= base.pow(powers.getValue(key).optionalNumber() ?: throw UnsupportedException("unknown daily factor $key"))
        }
        val weights = (fact["angular_weights"] as? JsonValue.Object)?.values.orEmpty()
        for (key in weights.keys.sorted()) {
            val value = angles[key] ?: throw UnsupportedException("unknown daily angle $key")
            angle += value * (weights.getValue(key).optionalNumber() ?: throw UnsupportedException("unknown daily angle $key"))
        }
        return factor to angle
    }

    companion object {
        fun facts(): JsonValue.Object {
            val stream = DailyAstronomy::class.java.getResourceAsStream("/org/opentideconstants/production-facts.json")
                ?: throw UnsupportedException("daily astronomy facts unavailable")
            val root = stream.bufferedReader(Charsets.UTF_8).use { JsonParser.parse(it.readText()) }
            return root["facts"].objectValue()
        }
    }
}
