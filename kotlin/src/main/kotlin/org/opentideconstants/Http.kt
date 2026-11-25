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

    fun validateCaFile(path: String) {
        try {
            val certificates = java.io.File(path).inputStream().use {
                CertificateFactory.getInstance("X.509").generateCertificates(it)
            }
            if (certificates.isEmpty()) throw java.security.cert.CertificateException("empty CA file")
        } catch (error: IOException) {
            throw FileException("cannot load CA file", mapOf("path" to path), error)
        } catch (error: java.security.cert.CertificateException) {
            throw InvalidArgumentException("invalid CA file", cause = error)
        }
    }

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
        fun env(vararg names: String): String? = names.firstNotNullOfOrNull { System.getenv(it)?.takeIf(String::isNotEmpty) }
        val environmentalProxy = if (url.protocol == "https") env("https_proxy", "HTTPS_PROXY")
            else if (env("REQUEST_METHOD") != null) env("http_proxy") else env("http_proxy", "HTTP_PROXY")
        val bypass = env("no_proxy", "NO_PROXY")?.split(',')?.any { entry ->
            val host = entry.trim().lowercase(Locale.ROOT).trimStart('.')
            val target = url.host.lowercase(Locale.ROOT)
            val targetWithPort = if (url.port >= 0) "$target:${url.port}" else target
            host == "*" || (host.isNotEmpty() && (target == host || targetWithPort == host ||
                target.endsWith(".$host") || targetWithPort.endsWith(".$host")))
        } == true
        val selectedProxy = proxy ?: environmentalProxy?.takeUnless { bypass }
        var proxyAuthorization: String? = null
        val proxyAddress = if (selectedProxy == null) null else {
            val address = if ("://" in selectedProxy) selectedProxy else "http://$selectedProxy"
            val uri = try { URI(address) } catch (error: Exception) { throw InvalidArgumentException("invalid proxy URL", cause = error) }
            if (uri.scheme != "http" || uri.host == null || uri.query != null || uri.fragment != null ||
                uri.path?.let { it.isNotEmpty() && it != "/" } == true || uri.port > 65535) {
                throw InvalidArgumentException("unsupported proxy URL")
            }
            uri.userInfo?.let { userInfo ->
                val credentials = userInfo + if (':' in uri.rawUserInfo) "" else ":"
                proxyAuthorization = "Basic " + java.util.Base64.getEncoder().encodeToString(credentials.toByteArray(Charsets.UTF_8))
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
        conn.instanceFollowRedirects = false
        conn.setRequestProperty("User-Agent", AGENT + (userAgent?.let { " $it" } ?: ""))
        if (proxyAuthorization != null) conn.setRequestProperty("Proxy-Authorization", proxyAuthorization)
        return conn
    }

    private fun follow(destination: URL, timeoutSeconds: Double, userAgent: String?, proxy: String?, caFile: String?,
        headers: Map<String, String>): HttpURLConnection {
        var current = destination
        for (hop in 0..5) {
            val conn = connection(current, timeoutSeconds, userAgent, proxy, caFile)
            try {
                for ((name, value) in headers) conn.setRequestProperty(name, value)
                val status = conn.responseCode
                if (status !in setOf(301, 302, 303, 307, 308)) return conn
                val location = conn.getHeaderField("Location")
                if (location.isNullOrEmpty()) throw NetworkException("redirect has no Location", mapOf("status" to status))
                if (hop == 5) throw NetworkException("too many redirects", mapOf("status" to status))
                val next = try { URL(current, location) } catch (error: Exception) {
                    throw NetworkException("invalid redirect URL", mapOf("status" to status), error)
                }
                if (next.protocol !in listOf("http", "https") || next.host.isNullOrEmpty() ||
                    (current.protocol == "https" && next.protocol != "https")) {
                    throw NetworkException("invalid redirect target", mapOf("status" to status))
                }
                current = next
            } catch (error: Exception) {
                conn.disconnect()
                throw error
            }
            conn.disconnect()
        }
        throw NetworkException("too many redirects")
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
        val safeUrl = URI(destination.protocol, if (destination.userInfo == null) null else "***", destination.host,
            destination.port, destination.path, destination.query, destination.ref).toASCIIString()
        val headers = mutableMapOf("Accept-Encoding" to if (destination.path.endsWith(".json") || destination.path.endsWith(".jsonl")) "gzip" else "identity")
        if (etag != null) headers["If-None-Match"] = etag
        for (attempt in 0..2) {
            val conn = try { follow(destination, timeoutSeconds, userAgent, proxy, caFile, headers) } catch (error: IOException) {
                if (attempt == 2) throw NetworkException("HTTP connection failed", mapOf("url" to safeUrl), error)
                pause(attempt, null)
                continue
            }
            try {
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
                if (attempt == 2) throw NetworkException("HTTP request failed", mapOf("url" to safeUrl), error)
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
        if (response.status == 404) throw NetworkException("HTTP 404: listed file is missing on the server", mapOf("status" to 404))
        if (response.status != 200) throw NetworkException("HTTP ${response.status}", mapOf("status" to response.status))
        return response.bytes
    }

    /** Stream a complete release file to a caller-owned temporary file and verify it. */
    fun download(url: String, timeoutSeconds: Double, userAgent: String?, size: Long?,
        expectedSha256: String, temporary: java.io.File, proxy: String? = null, caFile: String? = null): Long {
        val destination = target(url, timeoutSeconds)
        val acceptGzip = destination.path.endsWith(".json") || destination.path.endsWith(".jsonl")
        val headers = mapOf("Accept-Encoding" to if (acceptGzip) "gzip" else "identity")
        for (attempt in 0..2) {
            val conn = try { follow(destination, timeoutSeconds, userAgent, proxy, caFile, headers) } catch (error: IOException) {
                if (attempt == 2) throw NetworkException("HTTP connection failed", cause = error)
                pause(attempt, null)
                continue
            }
            try {
                val status = conn.responseCode
                if (status in retryStatuses && attempt < 2) {
                    val retryAfter = conn.getHeaderField("Retry-After")
                    conn.disconnect()
                    pause(attempt, retryAfter)
                    continue
                }
                if (status != 200) throw NetworkException(
                    if (status == 404) "HTTP 404: listed file is missing on the server" else "HTTP $status", mapOf("status" to status))
                val encoding = conn.getHeaderField("Content-Encoding")?.trim()?.lowercase(Locale.ROOT) ?: "identity"
                if (encoding != "identity" && encoding != "gzip") throw NetworkException("unexpected HTTP encoding")
                val digest = java.security.MessageDigest.getInstance("SHA-256")
                var total = 0L
                var wireBytes = 0L
                val body = object : java.io.FilterInputStream(conn.inputStream) {
                    override fun read(): Int {
                        val value = super.read()
                        if (value >= 0) wireBytes++
                        return value
                    }

                    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                        val count = super.read(buffer, offset, length)
                        if (count > 0) wireBytes += count
                        return count
                    }
                }
                val decoded = if (acceptGzip && encoding == "gzip") GZIPInputStream(body) else body
                decoded.use { input ->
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
                val contentLength = conn.getHeaderField("Content-Length")?.toLongOrNull()
                if (contentLength != null && wireBytes < contentLength) throw java.io.EOFException("short HTTP body")
                val actual = digest.digest().joinToString("") { "%02x".format(it) }
                if ((size != null && total != size) || actual != expectedSha256) {
                    throw ChecksumException("download checksum mismatch", mapOf(
                        "file" to java.io.File(destination.path).name, "expected" to expectedSha256, "actual" to actual))
                }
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
        val end = start + length - 1
        val headers = mapOf("Accept-Encoding" to "identity", "Range" to "bytes=$start-$end")
        for (attempt in 0..2) {
            val conn = try { follow(destination, timeoutSeconds, userAgent, proxy, caFile, headers) } catch (error: IOException) {
                if (attempt == 2) throw NetworkException("HTTP connection failed", cause = error)
                pause(attempt, null)
                continue
            }
            try {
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

    fun requireChecksumRow(bytes: ByteArray) {
        val row = Regex("^[a-fA-F0-9]{64}[ \\t]+\\*?\\S")
        if (bytes.toString(Charsets.ISO_8859_1).lineSequence().none { row.containsMatchIn(it.trim()) }) {
            throw NetworkException("HTTP 200 checksum body has no checksum row", mapOf("status" to 200))
        }
    }

    fun readerTooOld(target: Target): ReaderTooOldException = ReaderTooOldException(
        "release ${target.datestamp} needs a reader for format ${target.minReaderVersion}; this SDK reads format $SUPPORTED_FORMAT_VERSION")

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

    fun parsePointer(bytes: ByteArray, source: URL): Target {
        val document = document(bytes)
        if (!document.values.containsKey("datestamp") || document["files"] !is JsonValue.Array) {
            throw NetworkException("HTTP 200 pointer has the wrong shape", mapOf("status" to 200))
        }
        return entry(document, source)
    }

    fun parseCatalog(bytes: ByteArray, source: URL): List<Target> {
        val document = document(bytes)
        if (document["releases"] !is JsonValue.Array) {
            throw NetworkException("HTTP 200 index has the wrong shape", mapOf("status" to 200))
        }
        return immutableList(document["releases"].arrayValue().map { entry(it.objectValue(), source) }.sortedWith(Comparator { a, b ->
            val dates = b.datestamp.substringBefore('.').compareTo(a.datestamp.substringBefore('.'))
            if (dates != 0) dates else b.datestamp.substringAfter('.', "1").toLong().compareTo(a.datestamp.substringAfter('.', "1").toLong())
        }))
    }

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
        if (!readable(selected)) throw readerTooOld(selected)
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
            val tooNew = (listOf(target) + alternatives).firstOrNull { it.formatVersion.substringBefore('.') == "1" }
            if (tooNew != null) {
                throw readerTooOld(tooNew)
            }
            throw UnsupportedFormatException("unsupported pointer format")
        }
        throw ReleaseNotFoundException("latest pointer missing")
    }

    fun manifest(target: Target, timeout: Double, userAgent: String?, proxy: String? = null, caFile: String? = null): Manifest {
        val name = "OTC_${target.datestamp}.sha256"
        val pointer = target.files[name] ?: throw ChecksumException("checksum file not listed", mapOf("file" to name))
        val bytes = Http.get(pointer.url.toString(), timeout, userAgent, listed = true, maxBytes = 16 * 1024 * 1024, proxy = proxy, caFile = caFile)
        requireChecksumRow(bytes)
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
