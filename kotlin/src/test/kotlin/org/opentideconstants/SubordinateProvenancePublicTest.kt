package org.opentideconstants

import java.io.File
import java.time.Instant
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val expected = JsonParser.parse(File(args[1]).readText())
    val start = Instant.parse("2027-01-01T08:00:00Z")
    val stop = Instant.parse("2027-01-02T08:00:00Z")
    val explicitId = "OTC-P-0035/subordinate-offsets/OTC-P-0001"
    val results = linkedMapOf<String, ExtremeList>()
    OpenTideConstants.open(file = args[0], mode = Mode.EAGER).use { client ->
        results["inferred"] = client.extremes("OTC-P-0035", start, stop)
        results["explicit"] = client.extremes("OTC-P-0035", start, stop, offsetId = explicitId)
    }
    OpenTideConstants.open(file = "../conformance/fixtures/predict/OTC_20991231.7.jsonl").use { client ->
        results["implicit"] = client.extremes("OTC-P-0030", start, stop)
    }
    var mismatches = 0
    for ((name, result) in results) {
        val row = expected[name]
        val fields = linkedMapOf<String, Any?>("offset_id" to result.offsetId, "offset_source" to result.offsetSource,
            "offset_source_version" to result.offsetSourceVersion, "set_id" to result.setId,
            "reference_set_id" to result.referenceSetId, "reference_source_version" to result.referenceSourceVersion,
            "source" to result.source, "historical_offsets" to result.historicalOffsets)
        for ((field, actual) in fields) {
            val reference = if (field == "historical_offsets") (row[field] as? JsonValue.Bool)?.value else row[field].optionalText()
            if (actual != reference) {
                println("RED $name $field: actual=$actual reference=$reference")
                mismatches++
            }
        }
    }
    check(mismatches == 0) { "$mismatches provenance fields differ from Python reference" }
    println("PASS inferred, explicit and implicit subordinate provenance matches Python")
}
