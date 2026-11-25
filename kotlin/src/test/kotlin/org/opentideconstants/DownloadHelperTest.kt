package org.opentideconstants

import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) = runBlocking {
    val base = args[0]
    val cacheDir = args[1]
    val destination = File(args[2])
    val mode = args.getOrNull(3) ?: "online"
    if (mode == "offline") OpenTideConstants.open(baseUrl = base, cacheDir = cacheDir).close()
    val target = RemoteBootstrap.latest(base, 10.0, null)
    val manifest = RemoteBootstrap.manifest(target, 10.0, null)
    val type = Class.forName("org.opentideconstants.Download")
    val instance = type.getField("INSTANCE").get(null)
    val run = type.getDeclaredMethod("run", Cache::class.java, RemoteBootstrap.Manifest::class.java, File::class.java,
        List::class.java, Boolean::class.javaPrimitiveType, Double::class.javaPrimitiveType, String::class.java,
        Boolean::class.javaPrimitiveType, String::class.java, String::class.java)
    val format = when (mode) { "json" -> Format.JSON; "gzip" -> Format.JSON_GZ; else -> Format.JSONL }
    val cache = Cache(File(cacheDir))
    if (mode == "conflict") {
        check(destination.mkdirs())
        val original = File("../conformance/fixtures/fold/OTC_20991231.2.jsonl").readBytes()
        val existing = File(destination, "OTC_20991231.2.jsonl")
        existing.writeBytes(original)
        val error = runCatching {
            run.invoke(instance, cache, manifest, destination, listOf(format), false, 10.0, null, false, null, null)
        }.exceptionOrNull()
        check((error as? java.lang.reflect.InvocationTargetException)?.cause is FileExistsException)
        check(existing.readBytes().contentEquals(original) && destination.listFiles()!!.size == 1)
    }
    val paths = run.invoke(instance, cache, manifest, destination, listOf(format), mode == "conflict", 10.0, null,
        mode == "offline", null, null) as List<*>
    val names = if (mode == "bgzf") listOf("OTC_20991231.2.jsonl.gz", "OTC_20991231.2.station-index.json.gz",
        "OTC_20991231.2.index-v1.json.gz", "OTC_20991231.2.jsonl.gz.gzi", "OTC_20991231.2.meta.json", "OTC_20991231.2.sha256")
    else listOf("OTC_20991231.2.${format.value}", "OTC_20991231.2.meta.json", "OTC_20991231.2.sha256")
    check(paths.map { File(it as String).name } == names)
    for (name in names) {
        val expected = File(if (mode == "bgzf") args[4] else "../conformance/fixtures/good", name).readBytes()
        check(Files.readAllBytes(File(destination, name).toPath()).contentEquals(expected))
    }
    val again = run.invoke(instance, cache, manifest, destination, listOf(format), false, 10.0, null,
        mode == "offline", null, null) as List<*>
    check(again.isEmpty())
    println("PASS $mode download: exact shared-fixture files and identical-file reuse")
}
