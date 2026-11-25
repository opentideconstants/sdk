package org.opentideconstants

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val client = OpenTideConstants.open(baseUrl = args[0], cacheDir = args[1], mode = Mode.STREAM,
        autoUpdate = true, updateInterval = 1.0)
    val before = client.release
    Thread.sleep(1200)
    val started = CountDownLatch(1)
    val done = CountDownLatch(1)
    val outcome = AtomicReference<Throwable?>()
    val worker = Thread {
        started.countDown()
        try { client.station("OTC-T-0001") } catch (error: Throwable) { outcome.set(error) } finally { done.countDown() }
    }
    worker.start()
    check(started.await(2, TimeUnit.SECONDS))
    Thread.sleep(500)
    client.close()
    check(done.await(8, TimeUnit.SECONDS))
    check(outcome.get() is FileException)
    check(client.release === before)
    println("PASS close cancels in-flight automatic update and prevents release swap")
}
