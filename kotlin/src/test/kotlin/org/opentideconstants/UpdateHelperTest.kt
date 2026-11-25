package org.opentideconstants

import java.io.File
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val url = args[0]
    val root = args[1]
    val initial = OpenTideConstants.open(baseUrl = url, cacheDir = root, mode = Mode.STREAM)
    val old = initial.release
    check(old.datestamp == "20991231")
    val cache = Cache(File(root))
    val context = CatalogContext(url, 60.0, null, false, OnNetworkError.USE_CACHE)
    val latest = CatalogOperations.latest(cache, context)
    check(Update.check(old, latest)?.datestamp == "20991231.2")
    val plan = Update.plan(old, latest, false, false)
    check(plan.updated && plan.from == "20991231" && plan.to == "20991231.2")
    val replacement = OpenTideConstants.open(release = checkNotNull(plan.to), baseUrl = url, cacheDir = root, mode = Mode.STREAM)
    Update.complete(old, plan, replacement)
    check(replacement.release.datestamp == "20991231.2")
    check(old.datestamp == "20991231" && old.station("OTC-T-0021")?.name == "Closing Pier")
    val same = CatalogOperations.latest(cache, context)
    check(Update.check(replacement.release, same) == null)
    val unchanged = Update.plan(replacement.release, same, false, false)
    check(!unchanged.updated && unchanged.from == "20991231.2" && unchanged.to == "20991231.2")
    check(runCatching { Update.plan(old, latest, true, false) }.exceptionOrNull() is PinnedReleaseException)
    check(runCatching { Update.plan(old, latest, false, true) }.exceptionOrNull() is OfflineException)
    replacement.close()
    initial.close()
    println("PASS local update check, new release acquisition, retained prior release, unchanged, pinned and offline cases")
}
