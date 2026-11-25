package org.opentideconstants

import java.time.Instant
import java.io.File
import kotlinx.coroutines.runBlocking
import kotlin.math.abs

fun main(args: Array<String>) = runBlocking {
    if (args.firstOrNull() != "helper") {
        OpenTideConstants.open(file = "../conformance/fixtures/predict/OTC_20991231.7.json", mode = Mode.EAGER).use { client ->
            val table = checkNotNull(client.astroTable())
            check(table.equilibriumArgument("M2", Instant.parse("2000-01-01T00:00:00Z")) == 120.0)
            println("PASS public M2 equilibrium argument 120 degrees")
        }
        return@runBlocking
    }
    val document = JsonParser.parse(File("../conformance/fixtures/predict/OTC_20991231.7.json").readText())
    val tables = document["astro_tables"].arrayValue().map { it.objectValue() }
    tables.forEach(AstroMath::validate)
    val client = OpenTideConstants.open(file = "../conformance/fixtures/predict/OTC_20991231.7.json", mode = Mode.EAGER)
    val cases = JsonParser.parse(File("../conformance/cases/predict-astro-values.json").readText())
    val steps = cases["cases"].arrayValue().single()["steps"].arrayValue()
    var checked = 0
    for (step in steps) {
        val op = step["op"].optionalText() ?: continue
        if (op !in listOf("equilibrium_argument", "node_factor", "equilibrium_for_year", "node_factor_for_year")) continue
        val input = step["args"]
        val expectation = step["expect"]
        val name = input["name"].requiredText()
        val id = input["id"].optionalText()
        val table = checkNotNull(client.astroTable(id))
        val actual = runCatching {
            when (op) {
                "equilibrium_argument" -> table.equilibriumArgument(name, Instant.parse(input["at"].requiredText()))
                "node_factor" -> table.nodeFactor(name, Instant.parse(input["at"].requiredText()))
                "equilibrium_for_year" -> table.equilibriumForYear(name, (input["year"] as JsonValue.Integer).value)
                else -> table.nodeFactorForYear(name, (input["year"] as JsonValue.Integer).value)
            }
        }
        val error = expectation["error"].optionalText()
        if (error == null) {
            val expected = expectation["value"].optionalNumber()!!
            check(abs(actual.getOrThrow() - expected) < 1e-8) { "$op $name expected $expected got ${actual.getOrNull()}" }
        } else {
            val actualError = actual.exceptionOrNull() as? OpenTideConstantsException
            check(actualError?.code == error) { "$op $name expected $error got $actualError" }
        }
        checked++
    }
    client.close()
    val facts = DailyAstronomy.facts()
    for (name in listOf("M2", "K1", "ALP1")) {
        val (factor, angle) = DailyAstronomy(Instant.parse("2015-06-01T12:00:00Z").epochSecond).correction(facts[name].objectValue())
        check(factor.isFinite() && factor > 0 && angle.isFinite())
    }
    println("PASS $checked actual shared public astro value/error steps; 3 daily fixture facts finite")
}
