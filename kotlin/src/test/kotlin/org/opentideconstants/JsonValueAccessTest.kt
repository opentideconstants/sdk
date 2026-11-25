package org.opentideconstants

fun main() {
    val value = JsonParser.parse("""{"type":"lighthouse","empty":null,"count":3}""")
    check(value.string("type") == "lighthouse")
    check(value.string("empty") == null)
    check(value.string("missing") == null)
    check(value.string("count") == null)
    println("PASS read-only JSON string field access")
}
