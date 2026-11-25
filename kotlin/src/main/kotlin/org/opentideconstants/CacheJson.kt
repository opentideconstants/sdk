package org.opentideconstants

import java.math.BigDecimal
import java.math.MathContext
import java.math.RoundingMode

// Generated cache documents only. Downloaded and retained source bytes stay unchanged.
internal object CacheJson {
    fun encode(document: JsonValue): ByteArray = text(document).toByteArray(Charsets.UTF_8)

    private fun text(value: JsonValue): String = when (value) {
        JsonValue.Null -> "null"
        is JsonValue.Bool -> value.value.toString()
        is JsonValue.Integer -> value.value.toString()
        is JsonValue.Number -> number(value.value)
        is JsonValue.Text -> quote(value.value)
        is JsonValue.Array -> value.values.joinToString(",", "[", "]", transform = ::text)
        is JsonValue.Object -> value.values.keys.sortedWith(::compareScalars).joinToString(",", "{", "}") {
            quote(it) + ":" + text(value.values.getValue(it))
        }
    }

    private fun compareScalars(left: String, right: String): Int {
        var a = 0
        var b = 0
        while (a < left.length && b < right.length) {
            val x = left.codePointAt(a)
            val y = right.codePointAt(b)
            if (x != y) return x.compareTo(y)
            a += Character.charCount(x)
            b += Character.charCount(y)
        }
        return (left.length - a).compareTo(right.length - b)
    }

    private fun quote(value: String): String = buildString {
        append('"')
        var index = 0
        while (index < value.length) {
            val point = value.codePointAt(index)
            if (point in 0xd800..0xdfff) throw InvalidReleaseException("surrogate in cache JSON")
            when (point) {
                in 0..31 -> append("\\u").append(point.toString(16).padStart(4, '0'))
                34 -> append("\\\"")
                92 -> append("\\\\")
                else -> appendCodePoint(point)
            }
            index += Character.charCount(point)
        }
        append('"')
    }

    private fun number(value: Double): String {
        if (!value.isFinite()) throw InvalidReleaseException("non-finite cache JSON number")
        if (value == 0.0) return "0"
        // Older JVMs' Double.toString can emit extra digits. Find the closest
        // shortest round-trip decimal from the exact binary value instead.
        val exact = BigDecimal(kotlin.math.abs(value))
        val shortest = (1..17).asSequence().map { exact.round(MathContext(it, RoundingMode.HALF_EVEN)) }
            .first { it.toDouble() == kotlin.math.abs(value) }.stripTrailingZeros()
        val digits = shortest.unscaledValue().toString()
        val point = digits.length - shortest.scale()
        val result = if (kotlin.math.abs(value) >= 1e-6 && kotlin.math.abs(value) < 1e21) {
            when {
                point <= 0 -> "0." + "0".repeat(-point) + digits
                point >= digits.length -> digits + "0".repeat(point - digits.length)
                else -> digits.substring(0, point) + "." + digits.substring(point)
            }
        } else {
            digits.take(1) + (if (digits.length > 1) "." + digits.drop(1) else "") + "e" + (point - 1)
        }
        return if (value < 0) "-$result" else result
    }
}
