package org.opentideconstants

import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val (base, proxy, _, caFile) = args.toList()
    var failures = 0
    for (option in listOf("proxy", "caFile")) {
        val result = runCatching {
            OpenTideConstants.open(baseUrl = base, proxy = proxy.takeIf { option == "proxy" }, caFile = caFile.takeIf { option == "caFile" }).close()
        }
        println("${if (result.isSuccess) "PASS" else "FAIL"} public $option: ${result.exceptionOrNull()?.javaClass?.simpleName}")
        if (result.isFailure) failures++
    }
    check(failures == 0)
}
