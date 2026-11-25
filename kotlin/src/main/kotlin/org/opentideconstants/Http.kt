package org.opentideconstants

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.URI
import java.net.URL
import java.security.KeyStore
import java.security.cert.CertificateFactory
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone
import java.util.zip.GZIPInputStream
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManagerFactory
import kotlin.math.ceil
import kotlin.math.max

/** Bounded HTTP primitives shared by local transport consumers. */
internal object Http {
    internal data class Response(val bytes: ByteArray, val status: Int, val etag: String?)
    private const val AGENT = "opentideconstants-kotlin/0.1.0 (+https://opentideconstants.org)"
    private val retryStatuses = setOf(408, 429, 500, 502, 503, 504)

    private fun pause(attempt: Int, retryAfter: String?) {
        val value = retryAfter?.trim()
        val integer = value?.toLongOrNull()?.takeIf { it >= 0 }?.coerceAtMost(60)
        val formatter = SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("GMT")
            isLenient = false
        }
        val dateSeconds = if (value == null || integer != null) null else try {
            val date = formatter.parse(value)
            if (date == null || formatter.format(date) != value) null else
                ceil((date.time - System.currentTimeMillis()) / 1000.0).toLong().coerceIn(0, 60)
        } catch (_: java.text.ParseException) { null }
        val seconds = max((attempt + 1).toLong(), integer ?: dateSeconds ?: 0L)
        try {
            Thread.sleep(seconds * 1000)
        } catch (error: InterruptedException) {
            Thread.currentThread().interrupt()
            throw NetworkException("HTTP retry interrupted", cause = error)
        }
    }

    private fun target(url: String, timeoutSeconds: Double): URL {
        if (!timeoutSeconds.isFinite() || timeoutSeconds <= 0 || timeoutSeconds > Int.MAX_VALUE / 1000.0) {
            throw InvalidArgumentException("invalid HTTP timeout")
        }
        val uri = try { URI(url) } catch (error: Exception) { throw InvalidArgumentException("invalid HTTP URL", cause = error) }
        if (uri.scheme !in listOf("http", "https") || uri.host == null) throw InvalidArgumentException("invalid HTTP URL")
        return try { uri.toURL() } catch (error: Exception) { throw InvalidArgumentException("invalid HTTP URL", cause = error) }
    }

    private fun connection(url: URL, timeoutSeconds: Double, userAgent: String?, proxy: String?, caFile: String?): HttpURLConnection {
        val proxyAddress = if (proxy == null) null else {
            val uri = try { URI(proxy) } catch (error: Exception) { throw InvalidArgumentException("invalid proxy URL", cause = error) }
            if (uri.scheme != "http" || uri.host == null || uri.userInfo != null || uri.query != null || uri.fragment != null ||
                uri.path?.let { it.isNotEmpty() && it != "/" } == true || uri.port > 65535) {
                throw InvalidArgumentException("unsupported proxy URL")
            }
            Proxy(Proxy.Type.HTTP, InetSocketAddress(uri.host, if (uri.port == -1) 80 else uri.port))
        }
        val socketFactory = if (caFile == null) null else try {
            val certificates = java.io.File(caFile).inputStream().use { CertificateFactory.getInstance("X.509").generateCertificates(it) }
            if (certificates.isEmpty()) throw java.security.cert.CertificateException("empty CA file")
            val store = KeyStore.getInstance(KeyStore.getDefaultType())
            store.load(null)
            certificates.forEachIndexed { index, certificate -> store.setCertificateEntry("ca-$index", certificate) }
            val manager = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
            manager.init(store)
            SSLContext.getInstance("TLS").apply { init(null, manager.trustManagers, null) }.socketFactory
        } catch (error: Exception) {
            throw FileException("cannot load CA file", mapOf("path" to caFile), error)
        }
        val conn = (if (proxyAddress == null) url.openConnection() else url.openConnection(proxyAddress)) as HttpURLConnection
        if (conn is HttpsURLConnection && socketFactory != null) conn.sslSocketFactory = socketFactory
        conn.requestMethod = "GET"
        conn.connectTimeout = (timeoutSeconds * 1000).toInt().coerceAtLeast(1)
        conn.readTimeout = conn.connectTimeout
        conn.useCaches = false
        conn.setRequestProperty("User-Agent", AGENT + (userAgent?.let { " $it" } ?: ""))
        return conn
    }

    private fun read(input: InputStream, limit: Int): ByteArray {
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(8192)
        input.use { stream ->
            while (true) {
                val count = stream.read(buffer)
                if (count < 0) break
                if (count > limit - output.size()) throw NetworkException("HTTP response exceeds configured limit")
                output.write(buffer, 0, count)
            }
        }
        return output.toByteArray()
    }

    fun response(url: String, timeoutSeconds: Double, userAgent: String? = null, etag: String? = null,
        maxBytes: Int, proxy: String? = null, caFile: String? = null): Response {
        if (maxBytes < 0) throw InvalidArgumentException("invalid HTTP response limit")
        val destination = target(url, timeoutSeconds)
        for (attempt in 0..2) {
            val conn = try { connection(destination, timeoutSeconds, userAgent, proxy, caFile) } catch (error: IOException) {
                if (attempt == 2) throw NetworkException("HTTP connection failed", cause = error)
                pause(attempt, null)
                continue
            }
            try {
                conn.setRequestProperty("Accept-Encoding", if (destination.path.endsWith(".json") || destination.path.endsWith(".jsonl")) "gzip" else "identity")
                if (etag != null) conn.setRequestProperty("If-None-Match", etag)
                val status = conn.responseCode
                if (status in retryStatuses && attempt < 2) {
                    val retryAfter = conn.getHeaderField("Retry-After")
                    conn.disconnect()
                    pause(attempt, retryAfter)
                    continue
                }
                val encoding = conn.getHeaderField("Content-Encoding")
                val source = if (status == 304) null else if (status >= 400) conn.errorStream else conn.inputStream
                val decoded = if (source != null && encoding?.equals("gzip", ignoreCase = true) == true) GZIPInputStream(source) else source
                val bytes = decoded?.let { read(it, maxBytes) } ?: ByteArray(0)
                val length = conn.getHeaderField("Content-Length")?.toLongOrNull()
                if (status != 304 && encoding == null && length != null && length != bytes.size.toLong()) throw NetworkException("short HTTP body")
                return Response(bytes, status, conn.getHeaderField("ETag"))
            } catch (error: IOException) {
                if (attempt == 2) throw NetworkException("HTTP request failed", cause = error)
                pause(attempt, null)
            } finally {
                conn.disconnect()
            }
        }
        throw NetworkException("HTTP request failed")
    }

    fun get(url: String, timeoutSeconds: Double, userAgent: String? = null, listed: Boolean = false,
        maxBytes: Int, proxy: String? = null, caFile: String? = null): ByteArray {
        val response = response(url, timeoutSeconds, userAgent, maxBytes = maxBytes, proxy = proxy, caFile = caFile)
        if (response.status == 404 && !listed) throw ReleaseNotFoundException("HTTP 404")
        if (response.status != 200) throw NetworkException("HTTP ${response.status}", mapOf("status" to response.status))
        return response.bytes
    }

    /** Stream a complete release file to a caller-owned temporary file and verify it. */
    fun download(url: String, timeoutSeconds: Double, userAgent: String?, size: Long?,
        expectedSha256: String, temporary: java.io.File, proxy: String? = null, caFile: String? = null): Long {
        val destination = target(url, timeoutSeconds)
        for (attempt in 0..2) {
            val conn = try { connection(destination, timeoutSeconds, userAgent, proxy, caFile) } catch (error: IOException) {
                if (attempt == 2) throw NetworkException("HTTP connection failed", cause = error)
                pause(attempt, null)
                continue
            }
            try {
                conn.setRequestProperty("Accept-Encoding", "identity")
                val status = conn.responseCode
                if (status in retryStatuses && attempt < 2) {
                    val retryAfter = conn.getHeaderField("Retry-After")
                    conn.disconnect()
                    pause(attempt, retryAfter)
                    continue
                }
                if (status != 200) throw NetworkException("HTTP $status", mapOf("status" to status))
                val encoding = conn.getHeaderField("Content-Encoding")
                if (encoding != null && !encoding.equals("identity", ignoreCase = true)) throw NetworkException("unexpected HTTP encoding")
                val digest = java.security.MessageDigest.getInstance("SHA-256")
                var total = 0L
                conn.inputStream.use { input ->
                    java.io.FileOutputStream(temporary).use { output ->
                        val buffer = ByteArray(65536)
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            if (total > Long.MAX_VALUE - count) throw ChecksumException("download size overflow")
                            total += count
                            if (size != null && total > size) throw ChecksumException("download size mismatch")
                            digest.update(buffer, 0, count)
                            output.write(buffer, 0, count)
                        }
                        output.fd.sync()
                    }
                }
                val actual = digest.digest().joinToString("") { "%02x".format(it) }
                if ((size != null && total != size) || actual != expectedSha256) throw ChecksumException("download checksum mismatch")
                return total
            } catch (error: IOException) {
                if (attempt == 2) throw NetworkException("HTTP request failed", cause = error)
                pause(attempt, null)
            } finally {
                conn.disconnect()
            }
        }
        throw NetworkException("HTTP request failed")
    }

    fun range(url: String, start: Long, length: Int, total: Long, timeoutSeconds: Double,
        userAgent: String? = null, proxy: String? = null, caFile: String? = null): ByteArray {
        if (start < 0 || length <= 0 || total <= 0 || start >= total || length.toLong() > total - start) {
            throw InvalidArgumentException("invalid HTTP range")
        }
        val destination = target(url, timeoutSeconds)
        for (attempt in 0..2) {
            val conn = try { connection(destination, timeoutSeconds, userAgent, proxy, caFile) } catch (error: IOException) {
                if (attempt == 2) throw NetworkException("HTTP connection failed", cause = error)
                pause(attempt, null)
                continue
            }
            try {
                val end = start + length - 1
                conn.setRequestProperty("Accept-Encoding", "identity")
                conn.setRequestProperty("Range", "bytes=$start-$end")
                val status = conn.responseCode
                if (status in retryStatuses && attempt < 2) {
                    val retryAfter = conn.getHeaderField("Retry-After")
                    conn.disconnect()
                    pause(attempt, retryAfter)
                    continue
                }
                val expected = "bytes $start-$end/$total"
                val encoding = conn.getHeaderField("Content-Encoding")?.trim()?.lowercase() ?: "identity"
                if (status != 206 || conn.getHeaderField("Content-Range") != expected || encoding != "identity") {
                    throw NetworkException("invalid HTTP range response", mapOf("status" to status))
                }
                val result = read(conn.inputStream, length)
                if (result.size != length) throw NetworkException("short HTTP range body")
                return result
            } catch (error: IOException) {
                if (attempt == 2) throw NetworkException("HTTP range request failed", cause = error)
                pause(attempt, null)
            } finally {
                conn.disconnect()
            }
        }
        throw NetworkException("HTTP range request failed")
    }
}

/** Read-only release pointer and checksum binding for the client bootstrap. */
internal object RemoteBootstrap {
    data class FileRow(val name: String, val sha256: String, val size: Long, val url: URL)
    data class Target(val datestamp: String, val files: Map<String, FileRow>, val formatVersion: String, val minReaderVersion: String,
        val raw: JsonValue.Object)
    data class Manifest(val target: Target, val bytes: ByteArray, val rows: Map<String, String>)

    private fun document(bytes: ByteArray): JsonValue.Object = try {
        val text = Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(bytes)).toString()
        JsonParser.parse(text).objectValue()
    } catch (error: Exception) {
        throw NetworkException("HTTP 200 pointer is not valid JSON", cause = error)
    }

    private fun entry(document: JsonValue.Object, source: URL): Target {
        val stamp = document["datestamp"].optionalText()
        if (stamp == null || !Regex("[0-9]{8}(\\.[2-9]|\\.[1-9][0-9]{1,8})?").matches(stamp)) {
            throw InvalidReleaseException("bad pointer datestamp")
        }
        val format = document["format_version"].optionalText()
        val minimum = document["min_reader_version"].optionalText() ?: "1.0"
        if (format == null || !Regex("(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)").matches(format) ||
            !Regex("(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)").matches(minimum)) {
            throw InvalidReleaseException("bad pointer format version")
        }
        val files = linkedMapOf<String, FileRow>()
        for (value in document["files"].arrayValue()) {
            val row = value.objectValue()
            val fileName = row["name"].requiredText()
            val hash = row["sha256"].requiredText().lowercase(Locale.ROOT)
            val size = (row["size"] as? JsonValue.Integer)?.value
            if (fileName.isEmpty() || fileName in listOf(".", "..") || '/' in fileName || '\\' in fileName ||
                !Regex("[0-9a-f]{64}").matches(hash) || size == null || size < 0 || files.containsKey(fileName)) {
                throw InvalidReleaseException("malformed pointer file")
            }
            val reference = row["url"].optionalText() ?: fileName
            val url = try { source.toURI().resolve(reference) } catch (error: Exception) {
                throw InvalidReleaseException("invalid pointer file URL", cause = error)
            }
            if (url.scheme !in listOf("http", "https") || url.host == null) throw InvalidReleaseException("invalid pointer file URL")
            files[fileName] = FileRow(fileName, hash, size, url.toURL())
        }
        return Target(stamp, immutableMap(files), format, minimum, document)
    }

    private fun readable(target: Target): Boolean {
        val version = target.minReaderVersion.split('.').map { it.toBigInteger() }
        return target.formatVersion.substringBefore('.') == "1" &&
            (version[0] < java.math.BigInteger.ONE || version[0] == java.math.BigInteger.ONE && version[1] == java.math.BigInteger.ZERO)
    }

    fun parsePointer(bytes: ByteArray, source: URL): Target = entry(document(bytes), source)

    fun parseCatalog(bytes: ByteArray, source: URL): List<Target> =
        immutableList(document(bytes)["releases"].arrayValue().map { entry(it.objectValue(), source) }.sortedWith(Comparator { a, b ->
            val dates = b.datestamp.substringBefore('.').compareTo(a.datestamp.substringBefore('.'))
            if (dates != 0) dates else b.datestamp.substringAfter('.', "1").toLong().compareTo(a.datestamp.substringAfter('.', "1").toLong())
        }))

    fun catalog(baseUrl: String, timeout: Double, userAgent: String?, proxy: String? = null, caFile: String? = null): List<Target> {
        val source = base(baseUrl).resolve("OTC_index.json").toURL()
        val response = Http.response(source.toString(), timeout, userAgent, maxBytes = 16 * 1024 * 1024, proxy = proxy, caFile = caFile)
        if (response.status == 404) throw ReleaseNotFoundException("release index missing")
        if (response.status != 200) throw NetworkException("HTTP ${response.status}", mapOf("status" to response.status))
        return parseCatalog(response.bytes, source)
    }

    fun version(baseUrl: String, stamp: String, timeout: Double, userAgent: String?, proxy: String? = null, caFile: String? = null): Target {
        if (!Regex("[0-9]{8}(\\.[2-9]|\\.[1-9][0-9]{1,8})?").matches(stamp)) throw InvalidArgumentException("invalid datestamp")
        val selected = catalog(baseUrl, timeout, userAgent, proxy, caFile).firstOrNull { it.datestamp == stamp }
            ?: throw ReleaseNotFoundException("release not found")
        if (selected.formatVersion.substringBefore('.') != "1") throw UnsupportedFormatException("unsupported pointer format")
        if (!readable(selected)) throw ReaderTooOldException("release needs a newer reader")
        return selected
    }

    /** These are marker-verified candidates; the caller must still authenticate and open the files. */
    fun fallbackCandidates(cache: Cache, selected: String, policy: OnNetworkError, error: Throwable): List<String> =
        if (selected == "latest" && policy == OnNetworkError.USE_CACHE && error is NetworkException) cache.cachedReleases() else emptyList()

    fun latest(baseUrl: String, timeout: Double, userAgent: String?, proxy: String? = null, caFile: String? = null): Target {
        val base = base(baseUrl)
        for (name in listOf("OTC_latest-f1.json", "OTC_latest.json")) {
            val source = base.resolve(name).toURL()
            val response = Http.response(source.toString(), timeout, userAgent, maxBytes = 16 * 1024 * 1024, proxy = proxy, caFile = caFile)
            if (response.status == 404) continue
            if (response.status != 200) throw NetworkException("HTTP ${response.status}", mapOf("status" to response.status))
            val target = parsePointer(response.bytes, source)
            if (readable(target)) return target
            val alternatives = try { catalog(baseUrl, timeout, userAgent, proxy, caFile) } catch (_: ReleaseNotFoundException) { emptyList() }
            alternatives.firstOrNull(::readable)?.let { return it }
            if ((listOf(target) + alternatives).any { it.formatVersion.substringBefore('.') == "1" }) {
                throw ReaderTooOldException("release needs a newer reader")
            }
            throw UnsupportedFormatException("unsupported pointer format")
        }
        throw ReleaseNotFoundException("latest pointer missing")
    }

    fun manifest(target: Target, timeout: Double, userAgent: String?, proxy: String? = null, caFile: String? = null): Manifest {
        val name = "OTC_${target.datestamp}.sha256"
        val pointer = target.files[name] ?: throw ChecksumException("checksum file not listed", mapOf("file" to name))
        val bytes = Http.get(pointer.url.toString(), timeout, userAgent, listed = true, maxBytes = 16 * 1024 * 1024, proxy = proxy, caFile = caFile)
        val actual = java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        if (actual != pointer.sha256 || bytes.size.toLong() != pointer.size) throw ChecksumException("checksum file differs from pointer", mapOf("file" to name))
        val text = try { Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(bytes)).toString() }
        catch (error: java.nio.charset.CharacterCodingException) { throw InvalidReleaseException("checksum file not UTF8", cause = error) }
        val rows = linkedMapOf<String, String>()
        for (line in text.lines().filter { it.isNotBlank() }) {
            val match = Regex("([a-fA-F0-9]{64})[ \\t]+\\*?(.+)").matchEntire(line)
                ?: throw InvalidReleaseException("invalid checksum row")
            val fileName = match.groupValues[2].trim()
            val evidence = Regex("evidence/sha256/[0-9a-f]{64}\\.json").matches(fileName)
            if (fileName.isEmpty() || fileName in listOf(".", "..") || '\\' in fileName ||
                ('/' in fileName && !evidence) || rows.put(fileName, match.groupValues[1].lowercase(Locale.ROOT)) != null) {
                throw InvalidReleaseException("invalid checksum filename")
            }
        }
        if (rows.isEmpty()) throw NetworkException("checksum body has no checksum row")
        val expected = target.files.filterKeys { it != name }
        if (rows.keys != expected.keys || expected.any { (fileName, row) -> rows[fileName] != row.sha256 }) {
            throw ChecksumException("pointer/checksum disagreement")
        }
        return Manifest(target, bytes, immutableMap(rows))
    }

    private fun base(value: String): URI {
        val uri = try { URI(value) } catch (error: Exception) { throw InvalidArgumentException("invalid base URL", cause = error) }
        if (uri.scheme !in listOf("http", "https") || uri.host == null || uri.query != null || uri.fragment != null) {
            throw InvalidArgumentException("invalid base URL")
        }
        return if (uri.path.endsWith('/')) uri else URI("$uri/")
    }
}
