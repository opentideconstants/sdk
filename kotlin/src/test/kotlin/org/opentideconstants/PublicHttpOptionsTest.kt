package org.opentideconstants

import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val normal = args[0]; val proxy = args[1]; val tls = args[2]
    val caFile = args[3]; val bgzfProxy = args[4]; val bgzfTls = args[5]
    val scratch = Files.createTempDirectory("otc-options-").toFile()
    var failures = 0
    try {
        val cases = listOf("default", "proxy", "ca", "bgzf-proxy", "bgzf-ca")
        for (name in cases) {
            val proxyValue = when (name) { "proxy" -> proxy; "bgzf-proxy" -> bgzfProxy; else -> null }
            val caValue = caFile.takeIf { name == "ca" || name == "bgzf-ca" }
            val base = when (name) { "ca" -> tls; "bgzf-ca" -> bgzfTls; "proxy", "bgzf-proxy" -> "http://127.0.0.1:1/"; else -> normal }
            val result = runCatching {
                OpenTideConstants.open(baseUrl = base, proxy = proxyValue, caFile = caValue,
                    cacheDir = File(scratch, name).path, mode = Mode.STREAM).use { client ->
                    check(client.requireStation("OTC-T-0001").stationId == "OTC-T-0001")
                    if (!name.startsWith("bgzf")) {
                        check(client.latest().datestamp == "20991231.2")
                        check(client.releases().any { it.datestamp == "20991231.2" })
                    }
                }
            }
            println("${if (result.isSuccess) "PASS" else "FAIL"} public $name: ${result.exceptionOrNull()?.javaClass?.simpleName}: ${result.exceptionOrNull()?.message}")
            if (result.isFailure) failures++
        }
    } finally {
        scratch.deleteRecursively()
    }
    check(failures == 0) { "$failures public HTTP option cases failed" }
}
