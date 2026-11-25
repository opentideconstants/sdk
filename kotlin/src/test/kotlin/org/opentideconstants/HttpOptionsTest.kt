package org.opentideconstants

import java.nio.charset.StandardCharsets

fun main(args: Array<String>) {
    val (base, proxy, tls, caFile) = args.toList()
    val ordinary = Http.get(base + "OTC_latest.json", 5.0, maxBytes = 1024 * 1024)
    check(ordinary.isNotEmpty())
    println("PASS local fixture default HTTP")
    val viaProxy = Http.get(base + "OTC_latest.json", 5.0, maxBytes = 1024, proxy = proxy)
    check(String(viaProxy, StandardCharsets.UTF_8) == "through-proxy")
    println("PASS local fixture explicit HTTP proxy")
    val viaTls = Http.get(tls, 5.0, maxBytes = 1024, caFile = caFile)
    check(String(viaTls, StandardCharsets.UTF_8) == "through-tls")
    println("PASS local fixture HTTPS with supplied CA")
}
