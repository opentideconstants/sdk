package org.opentideconstants

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.security.MessageDigest

internal object HistoricalHash {
    private fun writeInt(out: ByteArrayOutputStream, n: Int) {
        require(n >= 0)
        out.write(ByteBuffer.allocate(4).putInt(n).array())
    }

    private fun writeValue(out: ByteArrayOutputStream, value: JsonValue) {
        when (value) {
            JsonValue.Null -> out.write('Z'.code)
            is JsonValue.Bool -> out.write(if (value.value) 'T'.code else 'F'.code)
            is JsonValue.Integer -> writeNumber(out, value.value.toDouble())
            is JsonValue.Number -> writeNumber(out, value.value)
            is JsonValue.Text -> {
                require(!Regex("[\\uD800-\\uDFFF]").containsMatchIn(value.value.replace(Regex("[\\uD800-\\uDBFF][\\uDC00-\\uDFFF]"), "")))
                val bytes = value.value.toByteArray(Charsets.UTF_8)
                out.write('S'.code); writeInt(out, bytes.size); out.write(bytes)
            }
            is JsonValue.Array -> {
                out.write('A'.code); writeInt(out, value.values.size)
                value.values.forEach { writeValue(out, it) }
            }
            is JsonValue.Object -> {
                val keys = value.values.keys.sortedWith { a, b ->
                    val x = a.toByteArray(Charsets.UTF_8); val y = b.toByteArray(Charsets.UTF_8)
                    var order = 0
                    for (i in 0 until minOf(x.size, y.size)) {
                        order = (x[i].toInt() and 255) - (y[i].toInt() and 255)
                        if (order != 0) break
                    }
                    if (order == 0) x.size - y.size else order
                }
                out.write('O'.code); writeInt(out, keys.size)
                keys.forEach { key -> writeValue(out, JsonValue.Text(key)); writeValue(out, value.values.getValue(key)) }
            }
        }
    }

    private fun writeNumber(out: ByteArrayOutputStream, value: Double) {
        require(value.isFinite())
        out.write('N'.code); out.write(ByteBuffer.allocate(8).putDouble(if (value == 0.0) 0.0 else value).array())
    }

    fun bytes(value: JsonValue): ByteArray = ByteArrayOutputStream().also { writeValue(it, value) }.toByteArray()

    fun projection(value: JsonValue): ByteArray {
        fun pick(v: JsonValue, keys: List<String>): MutableMap<String, JsonValue> {
            val obj = v as? JsonValue.Object ?: throw IllegalArgumentException("missing object")
            return keys.associateWith { obj.values[it] ?: throw IllegalArgumentException("missing field") }.toMutableMap()
        }
        val top = pick(value, listOf("offset_id", "source", "source_type", "source_version", "source_record_id", "qc_status", "reference_station_id", "height_adjusted_type", "time_offset_high_min", "time_offset_low_min", "height_offset_high", "height_offset_low", "datum"))
        top["vintage"] = JsonValue.Object(pick(value["vintage"], listOf("publication_year", "source_lifecycle", "current_validity", "current_accuracy", "removal_events")))
        val p = value["provenance"]
        val provenance = pick(p, listOf("source_manifest_sha256", "book", "annual_table_row", "printed_page", "pdf_page", "raw_row_text"))
        provenance["id_crosswalk"] = JsonValue.Object(pick(p["id_crosswalk"], listOf("legacy_id", "status", "modern_alias_verified")))
        provenance["reference_binding"] = JsonValue.Object(pick(p["reference_binding"], listOf("noaa_id", "station_id", "mapping_status")))
        top["provenance"] = JsonValue.Object(provenance)
        return "OTC-HISTORICAL-FIXED-V1\u0000".toByteArray(Charsets.UTF_8) + bytes(JsonValue.Object(top))
    }

    fun sha256(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) }
}
