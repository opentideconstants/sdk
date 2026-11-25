package org.opentideconstants

import java.security.MessageDigest
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val client = OpenTideConstants.open(file = args[0], mode = Mode.STREAM)
    val station = client.requireStation(args[1])
    val arrays = station.sourceRecords.mapNotNull { (it.raw as? JsonValue.Object)?.values?.get("retained_datums") as? JsonValue.Array }
    check(arrays.size == 3 && arrays.sumOf { it.values.size } == 6342)
    fun digest(): String {
        val hash = MessageDigest.getInstance("SHA-256")
        for (array in arrays) {
            for (index in listOf(0, array.values.size / 2, array.values.lastIndex)) {
                hash.update(CacheJson.encode(array.values[index]))
            }
        }
        return hash.digest().joinToString("") { "%02x".format(it) }
    }
    val before = digest()
    client.close()
    check(digest() == before)
    val other = AtomicReference<String>()
    val worker = Thread { other.set(digest()) }
    worker.start()
    check(digest() == before)
    worker.join()
    check(other.get() == before)
    println("PASS largest station retained data after close and concurrent reads: sha256=$before")
}
