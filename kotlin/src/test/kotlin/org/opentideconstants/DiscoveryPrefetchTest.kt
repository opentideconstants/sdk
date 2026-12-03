package org.opentideconstants

import com.sun.net.httpserver.HttpServer
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.InetAddress
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.Files
import java.security.MessageDigest
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong
import java.util.zip.CRC32
import java.util.zip.Deflater
import java.util.zip.GZIPOutputStream
import kotlinx.coroutines.runBlocking

// Discovery reads station records ahead in batches: over a remote BGZF archive served with Range
// requests, near/bbox/search give the local archive's results, read only candidate records, raise a
// failed record's error, and stop when the calling thread is interrupted. Discovery.selected keeps
// the batch window within the limit.

private const val STAMP = "20991231.2"

private fun sha256(bytes: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

private fun gzip(bytes: ByteArray): ByteArray =
    ByteArrayOutputStream().also { out -> GZIPOutputStream(out).use { it.write(bytes) } }.toByteArray()

/** One BGZF member: a gzip header with the BC extra field, raw deflate, CRC32 and size. */
private fun member(value: ByteArray): ByteArray {
    val deflater = Deflater(Deflater.DEFAULT_COMPRESSION, true)
    deflater.setInput(value)
    deflater.finish()
    val compressed = ByteArrayOutputStream()
    val buffer = ByteArray(65536)
    while (!deflater.finished()) compressed.write(buffer, 0, deflater.deflate(buffer))
    deflater.end()
    val body = compressed.toByteArray()
    val size = 18 + body.size + 8
    val crc = CRC32().apply { update(value) }.value
    return ByteBuffer.allocate(size).order(ByteOrder.LITTLE_ENDIAN)
        .put(byteArrayOf(31, 139.toByte(), 8, 4, 0, 0, 0, 0, 0, 255.toByte(), 6, 0, 66, 67, 2, 0))
        .putShort((size - 1).toShort()).put(body).putInt(crc.toInt()).putInt(value.size).array()
}

/** A BGZF bundle of the shared fixture's active stations. The discovery index omits the policy fields
 * (fallback, current_bins) that only records give, as the live index does, so discovery reads records. */
private class Bundle(val directory: File) {
    val names = listOf("jsonl.gz", "jsonl.gz.gzi", "station-index.json.gz", "index-v1.json.gz", "meta.json", "sha256")
        .map { "OTC_$STAMP.$it" }
    val archive = File(directory, "OTC_$STAMP.jsonl.gz")
    val archiveBytes: ByteArray
    val entries: List<IndexEntry>
    val physical = mutableMapOf<String, Long>()
    val recordSha = mutableMapOf<String, String>()

    init {
        val doc = JsonParser.parse(File("../tests/fixtures/good/OTC_20991231.2.json").readText()).objectValue()
        val stations = doc["stations"].arrayValue().map { it.objectValue() }
            .filter { (it["status"].optionalText() ?: "active") == "active" }
        val records = stations.map { CacheJson.encode(it) }
        val members = records.map { member(it + "\n".toByteArray()) }
        val raw = mutableListOf<IndexEntry>()
        val rows = mutableListOf<JsonValue>()
        var logical = 0L
        var compressed = 0L
        for ((i, station) in stations.withIndex()) {
            val id = station["station_id"].requiredText()
            val projected = Index.project(station, logical, records[i].size, NameFold::fold)
            val sets = projected["sets"].arrayValue().map { JsonValue.Object(it.objectValue().values - "fallback" - "current_bins") }
            raw.add(IndexEntry(JsonValue.Object(projected.values + ("sets" to JsonValue.Array(sets))), logical, records[i].size))
            physical[id] = compressed
            recordSha[id] = sha256(records[i])
            rows.add(JsonValue.Object(mapOf(
                "station_id" to JsonValue.Text(id), "offset" to JsonValue.Integer(logical),
                "length" to JsonValue.Integer(records[i].size.toLong()), "sha256" to JsonValue.Text(recordSha.getValue(id)),
                "bgzf_virtual_offset" to JsonValue.Text((compressed * 65536).toString()),
                "compressed_offset" to JsonValue.Integer(compressed),
                "compressed_length" to JsonValue.Integer(members[i].size.toLong()), "block_count" to JsonValue.Integer(1))))
            logical += records[i].size + 1
            compressed += members[i].size
        }
        entries = Index.resolveKinds(raw)
        directory.mkdirs()
        archiveBytes = members.fold(ByteArray(0)) { all, next -> all + next }
        archive.writeBytes(archiveBytes)
        val gzi = ByteBuffer.allocate(8 + 16 * (rows.size - 1)).order(ByteOrder.LITTLE_ENDIAN).putLong((rows.size - 1).toLong())
        for (row in rows.drop(1)) gzi.putLong((row["compressed_offset"] as JsonValue.Integer).value).putLong((row["offset"] as JsonValue.Integer).value)
        File(directory, names[1]).writeBytes(gzi.array())
        File(directory, names[4]).writeBytes(CacheJson.encode(JsonValue.Object(doc.values - "stations")))
        val jsonl = records.fold(ByteArray(0)) { all, next -> all + next + "\n".toByteArray() }
        val identity = mapOf("index_version" to JsonValue.Integer(1), "datestamp" to JsonValue.Text(STAMP),
            "jsonl" to JsonValue.Text("OTC_$STAMP.jsonl"), "jsonl_sha256" to JsonValue.Text(sha256(jsonl)),
            "jsonl_size" to JsonValue.Integer(logical))
        val index = CacheJson.encode(JsonValue.Object(identity + ("stations" to JsonValue.Array(entries.map { it.summary }))))
        File(directory, names[3]).writeBytes(gzip(index))
        val metadata = identity + mapOf(
            "stations" to JsonValue.Array(rows),
            "record_checksum_scope" to JsonValue.Text("Exact indexed native JSON record bytes, excludes one trailing LF; whole logical SHA includes all LF bytes."),
            "bgzf" to JsonValue.Object(mapOf("filename" to JsonValue.Text(names[0]), "bytes" to JsonValue.Integer(compressed),
                "sha256" to JsonValue.Text(sha256(archiveBytes)), "gzi_filename" to JsonValue.Text(names[1]),
                "gzi_sha256" to JsonValue.Text(sha256(File(directory, names[1]).readBytes())))),
            "provenance" to JsonValue.Object(mapOf("metadata_sha256" to JsonValue.Text(sha256(File(directory, names[4]).readBytes())),
                "existing_index_sha256" to JsonValue.Text(sha256(index)))))
        File(directory, names[2]).writeBytes(gzip(CacheJson.encode(JsonValue.Object(metadata))))
        File(directory, names[5]).writeText(names.take(5).joinToString("") { "${sha256(File(directory, it).readBytes())}  $it\n" })
    }

    /** The bootstrap files, without the archive, in a cache's release directory. */
    fun bootstrap(cache: Cache) {
        val target = cache.releaseDir(STAMP).apply { mkdirs() }
        for (name in names.drop(1)) File(directory, name).copyTo(File(target, name), overwrite = true)
    }
}

/** The archive over HTTP Range requests, with an optional delay and failing spans. */
private class RangeServer(private val body: ByteArray) : AutoCloseable {
    val delayMs = AtomicLong(0)
    val failing = java.util.Collections.synchronizedSet(mutableSetOf<Long>())
    val starts = ConcurrentLinkedQueue<Long>()
    private val server = HttpServer.create(InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0), 64)
    val url: String

    init {
        server.executor = Executors.newCachedThreadPool { task -> Thread(task).apply { isDaemon = true } }
        server.createContext("/archive") { exchange ->
            // HttpExchange is AutoCloseable only from JDK 13; this also runs on JDK 11.
            try {
                val match = Regex("bytes=([0-9]+)-([0-9]+)").matchEntire(exchange.requestHeaders.getFirst("Range") ?: "")
                if (match == null) {
                    exchange.sendResponseHeaders(400, -1)
                } else {
                    val start = match.groupValues[1].toLong()
                    val end = match.groupValues[2].toLong()
                    starts.add(start)
                    Thread.sleep(delayMs.get())
                    if (start in failing) {
                        exchange.sendResponseHeaders(404, -1)
                    } else {
                        val slice = body.copyOfRange(start.toInt(), end.toInt() + 1)
                        exchange.responseHeaders.add("Content-Range", "bytes $start-$end/${body.size}")
                        exchange.sendResponseHeaders(206, slice.size.toLong())
                        exchange.responseBody.write(slice)
                    }
                }
            } finally {
                exchange.close()
            }
        }
        server.start()
        url = "http://127.0.0.1:${server.address.port}/archive"
    }

    override fun close() = server.stop(0)
}

private var failures = 0
private fun expect(name: String, ok: Boolean, detail: String = "") {
    println("${if (ok) "PASS" else "FAIL"} $name${if (detail.isEmpty()) "" else ": $detail"}")
    if (!ok) failures++
}

private fun remote(bundle: Bundle, server: RangeServer, root: File): Pair<Release, Cache> {
    val cache = Cache(root)
    bundle.bootstrap(cache)
    val release = Reader.openRemoteBgzf(File(cache.releaseDir(STAMP), "OTC_$STAMP.jsonl.gz"), emptyList(), "fallback", false, "strict",
        cache, STAMP, server.url, 10.0, null, false)
    return release to cache
}

private fun cachedRecords(cache: Cache): Set<String> =
    File(cache.releaseDir(STAMP), "station-records").list()?.map { it.removeSuffix(".json") }?.toSet() ?: emptySet()

private data class Query(val name: String, val run: (Release) -> List<String>)

private fun queries(): List<Query> = buildList {
    for (limit in listOf(null, 1L, 2L, 5L)) {
        add(Query("near SF 30 km limit=$limit") { r -> r.near(37.8, -122.4, 30.0, limit).map { "${it.station.stationId}@${it.distanceKm}" } })
        add(Query("near world limit=$limit") { r -> r.near(0.0, 0.0, 20000.0, limit).map { "${it.station.stationId}@${it.distanceKm}" } })
        add(Query("bbox world limit=$limit") { r -> r.bbox(-90.0, -180.0, 90.0, 180.0, limit).map { it.stationId } })
        add(Query("bbox date line limit=$limit") { r -> r.bbox(-10.0, 170.0, 10.0, -170.0, limit).map { it.stationId } })
        add(Query("search harbour limit=$limit") { r -> r.search("harbour", limit).map { it.stationId } })
    }
    add(Query("near SF include flagged and fallback") { r -> r.near(37.8, -122.4, 30.0, includeFlagged = true, includeFallback = true).map { it.station.stationId } })
    add(Query("nearest Tromsø") { r -> listOfNotNull(r.nearest(69.6, 18.9)?.station?.stationId) })
}

private fun identicalToLocal(bundle: Bundle, scratch: File) = runBlocking {
    val local = OpenTideConstants.open(file = bundle.archive.path)
    RangeServer(bundle.archiveBytes).use { server ->
        for (query in queries()) {
            val (release, _) = remote(bundle, server, File(scratch, "same-${query.name.hashCode()}"))
            val expected = query.run(local.release)
            val actual = query.run(release)
            expect("remote ${query.name} equals the local archive", expected == actual, "local=$expected remote=$actual")
            release.close()
        }
    }
    local.close()
}

private fun candidatesOnly(bundle: Bundle, scratch: File) {
    RangeServer(bundle.archiveBytes).use { server ->
        val (release, cache) = remote(bundle, server, File(scratch, "candidates"))
        val result = release.near(37.8, -122.4, 30.0)
        // The candidates are the stations within 30 km; their references are within it too in this fixture.
        val byId = bundle.entries.associateBy { it.id }
        val candidates = bundle.entries.filter { e ->
            val lat = e.summary["lat"].optionalNumber() ?: return@filter false
            val lon = e.summary["lon"].optionalNumber() ?: return@filter false
            haversine(37.8, -122.4, lat, lon) <= 30.0
        }.map { it.id }
        val wanted = (candidates + candidates.mapNotNull { byId.getValue(it).summary["reference_station_id"].optionalText() }).toSet()
        val cached = cachedRecords(cache)
        val allowed = wanted.map { bundle.recordSha.getValue(it) }.toSet()
        expect("near reads only candidate records", cached.isNotEmpty() && allowed.containsAll(cached) && cached.size < bundle.entries.size,
            "cached=${cached.size} candidates=${wanted.sorted()} results=${result.map { it.station.stationId }}")
        release.close()
    }
}

private fun failingRecordRaises(bundle: Bundle, scratch: File) {
    RangeServer(bundle.archiveBytes).use { server ->
        val (release, cache) = remote(bundle, server, File(scratch, "failing"))
        val victim = "OTC-T-0003"
        server.failing.add(bundle.physical.getValue(victim))
        val error = runCatching { release.near(37.8, -122.4, 30.0) }.exceptionOrNull()
        val cached = cachedRecords(cache)
        expect("a failing Range response raises that record's error", error is NetworkException, "error=$error")
        expect("nothing is cached for the failed record", bundle.recordSha.getValue(victim) !in cached, "cached=${cached.size}")
        release.close()
    }
}

private fun interruptStops(bundle: Bundle, scratch: File) {
    RangeServer(bundle.archiveBytes).use { server ->
        val (release, _) = remote(bundle, server, File(scratch, "interrupt"))
        server.delayMs.set(1500)
        var error: Throwable? = null
        var flag = false
        var elapsedMs = 0L
        val worker = Thread {
            val start = System.nanoTime()
            error = runCatching { release.near(0.0, 0.0, 20000.0) }.exceptionOrNull()
            elapsedMs = (System.nanoTime() - start) / 1_000_000
            flag = Thread.currentThread().isInterrupted
        }
        worker.start()
        Thread.sleep(400)
        worker.interrupt()
        worker.join(30_000)
        expect("an interrupted prefetch stops promptly", !worker.isAlive && elapsedMs < 1200, "elapsed_ms=$elapsedMs")
        expect("the interrupt propagates as an error and keeps the thread's flag",
            error is NetworkException && error?.cause is InterruptedException && flag, "error=$error cause=${error?.cause} flag=$flag")
        release.close()
    }
}

private fun haversine(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
    val r = Math.PI / 180.0
    val a = Math.pow(Math.sin((lat2 - lat1) * r / 2), 2.0) + Math.cos(lat1 * r) * Math.cos(lat2 * r) * Math.pow(Math.sin((lon2 - lon1) * r / 2), 2.0)
    return 2 * 6371.0088 * Math.asin(Math.min(1.0, Math.sqrt(a)))
}

/** Discovery.selected over 300 entries, one in seven eligible: windows, limit edges and order. */
private fun selectedWindows() {
    val entries = (0 until 300).map { i ->
        IndexEntry(JsonValue.Object(mapOf("station_id" to JsonValue.Text("S%03d".format(i)), "status" to JsonValue.Text("active"),
            "lat" to JsonValue.Number(i * 0.01), "lon" to JsonValue.Number(0.0))), i.toLong(), 1)
    }
    val eligibleIds = entries.filterIndexed { i, _ -> i % 7 == 0 }.map { it.id }.toSet()
    for (limit in listOf(null, 1L, 42L, 43L, 44L, 63L, 64L, 65L, 128L)) {
        for (kind in listOf("near", "bbox")) {
            val batches = mutableListOf<List<String>>()
            val prepared = mutableSetOf<String>()
            var early = false
            val evaluated = mutableListOf<String>()
            val eligible = { e: IndexEntry -> if (e.id !in prepared) early = true; evaluated.add(e.id); e.id in eligibleIds }
            val prepare = { batch: List<IndexEntry> -> batches.add(batch.map { it.id }); prepared.addAll(batch.map { it.id }); Unit }
            val got = if (kind == "near") Discovery.near(entries, 0.0, 0.0, 1000.0, limit, prepare, eligible).map { it.second.id }
                else Discovery.bbox(entries, -1.0, -1.0, 10.0, 1.0, limit, prepare, eligible).map { it.id }
            val want = entries.map { it.id }.filter { it in eligibleIds }.let { if (limit == null) it else it.take(limit.toInt()) }
            var found = 0
            var windowsOk = true
            for (batch in batches) {
                val window = if (limit == null) 64 else maxOf(1L, minOf(64L, limit - found)).toInt()
                if (batch.size > window || limit != null && found >= limit) windowsOk = false
                found += batch.count { it in eligibleIds && it in evaluated }
            }
            expect("selected $kind limit=$limit", got == want && windowsOk && !early && batches.flatten() == batches.flatten().distinct(),
                "got=${got.size} want=${want.size} batches=${batches.map { it.size }} early=$early")
        }
    }
}

fun main(args: Array<String>) {
    val scratch = (args.getOrNull(0)?.let(::File) ?: Files.createTempDirectory("otc-prefetch").toFile()).apply { mkdirs() }
    val bundle = Bundle(File(scratch, "bundle"))
    val only = args.getOrNull(1)
    if (only == null || only == "selected") selectedWindows()
    if (only == null || only == "same") identicalToLocal(bundle, scratch)
    if (only == null || only == "candidates") candidatesOnly(bundle, scratch)
    if (only == null || only == "failing") failingRecordRaises(bundle, scratch)
    if (only == null || only == "interrupt") interruptStops(bundle, scratch)
    check(failures == 0) { "$failures discovery prefetch checks failed" }
}
