package org.opentideconstants

fun main() {
    val valid = listOf("""{"name":"\ud83d\ude00"}""", """{"name":"😀"}""")
    for (input in valid) check(JsonParser.parse(input)["name"].requiredText() == "😀")
    println("PASS eager parser accepts escaped and literal supplementary characters")
}
