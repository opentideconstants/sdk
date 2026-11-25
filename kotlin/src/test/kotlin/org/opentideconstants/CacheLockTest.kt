package org.opentideconstants

import java.io.File

fun main(args: Array<String>) {
    val root = File(args.single())
    val cache = Cache(root)
    val stationFile = File("../conformance/fixtures/order/OTC_20991231.2.meta.json")
    val target = File(root, "v1/pointer/OTC_20991231.2.meta.json")
    val data = stationFile.readBytes()
    target.parentFile.mkdirs()
    cache.atomicWrite(target, data)
    check(target.readBytes().contentEquals(data))
    val streamed = File(target.parentFile, "streamed.tmp")
    streamed.writeBytes(data)
    cache.atomicPublish(streamed, target)
    check(!streamed.exists() && target.readBytes().contentEquals(data))
    cache.withReleaseLock("20991231.2") {
        val lock = File(cache.releaseDir("20991231.2"), ".lock")
        val ownerFile = File(lock, "owner.json")
        val before = JsonParser.parse(ownerFile.readText())
        val token = before["token"].requiredText()
        val timestamp = before["started_at"].requiredText()
        val modified = lock.lastModified()
        Thread.sleep(32000)
        val after = JsonParser.parse(ownerFile.readText())
        check(after["token"].requiredText() == token)
        check(after["started_at"].requiredText() != timestamp)
        check(lock.lastModified() > modified) { "lock directory mtime was not refreshed" }
        println("PASS real 32-second lock hold refreshes owner and directory mtime")
    }
    check(!File(cache.releaseDir("20991231.2"), ".lock").exists())
    check(target.readBytes().contentEquals(data))
    println("PASS shared lock released and atomic bytes preserved")
}
