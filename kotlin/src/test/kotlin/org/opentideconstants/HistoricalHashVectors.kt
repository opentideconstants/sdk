package org.opentideconstants

import java.io.File

/** Run directly after compileTestKotlin; vectors are independent of release files. */
fun main(args: Array<String>) {
    fun hex(value: ByteArray) = value.joinToString("") { "%02x".format(it.toInt() and 255) }
    val vectors = listOf(
        JsonValue.Null to "5a",
        JsonValue.Bool(true) to "54",
        JsonValue.Bool(false) to "46",
        JsonValue.Integer(1) to "4e3ff0000000000000",
        JsonValue.Number(1.0) to "4e3ff0000000000000",
        JsonValue.Number(-0.0) to "4e0000000000000000",
        JsonValue.Text("é") to "5300000002c3a9",
        JsonValue.Text("e\u0301") to "530000000365cc81",
        JsonValue.Text("😀") to "5300000004f09f9880",
        JsonValue.Object(mapOf("y" to JsonValue.Array(listOf(JsonValue.Null, JsonValue.Bool(false))), "x" to JsonValue.Integer(1))) to "4f000000025300000001784e3ff000000000000053000000017941000000025a46"
    )
    vectors.forEach { (value, expected) -> check(hex(HistoricalHash.bytes(value)) == expected) }
    check(HistoricalHash.sha256(byteArrayOf()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    check(HistoricalHash.sha256("abc".toByteArray()) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    check(runCatching { HistoricalHash.bytes(JsonValue.Number(Double.NaN)) }.isFailure)
    check(runCatching { HistoricalHash.bytes(JsonValue.Text("\ud800")) }.isFailure)
    if (args.isNotEmpty()) {
        val expected = mapOf(
            "noaa-2020-atlantic-table2-2513" to (1716 to "b1e50c3627bc23655796779d408e5e6a64118ad067c8a1b7aaf3bac4aadcd160"),
            "noaa-2020-pacific-table2-517" to (1933 to "d852f7cc264fd813be51c05fabf7d1981b2db4965a3648da94c0a2dedc5ec185")
        )
        var count = 0
        File(args[0]).forEachLine { line ->
            val row = JsonParser.parse(line)
            val offsets = row["subordinate_offsets"]
            val vector = expected[offsets["offset_id"].optionalText()] ?: return@forEachLine
            val bytes = HistoricalHash.projection(offsets)
            check(bytes.size == vector.first && HistoricalHash.sha256(bytes) == vector.second)
            count++
        }
        check(count == 2)
    }
    println("Historical hash vectors passed")
}
