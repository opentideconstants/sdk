package org.opentideconstants

fun main(args: Array<String>) {
    val base = args.single()
    var failures = 0
    for ((name, path) in listOf("500" to "OTC_latest.json", "429" to "OTC_index.json")) {
        val start = System.nanoTime()
        val result = runCatching { Http.get(base + path, 5.0, maxBytes = 1024 * 1024) }
        val elapsed = (System.nanoTime() - start) / 1_000_000
        val pass = result.getOrNull()?.isNotEmpty() == true && (name != "429" || elapsed >= 1900)
        println("${if (pass) "PASS" else "FAIL"} local fixture HTTP $name then 200: elapsed_ms=$elapsed error=${result.exceptionOrNull()?.javaClass?.simpleName}")
        if (!pass) failures++
    }
    check(failures == 0) { "$failures retry cases failed" }
}
