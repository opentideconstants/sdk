package org.opentideconstants

import java.net.URI

/** Shared pointer-cache access for the release catalogue. */
internal object CachedCatalog {
    fun releases(cache: Cache, baseUrl: String): List<ReleaseInfo> {
        val name = "OTC_index.json"
        val stored = cache.readPointer(name) ?: throw OfflineException("release index is not cached")
        val targets = try { RemoteBootstrap.parseCatalog(stored.bytes, source(baseUrl, name)) }
        catch (error: NetworkException) { throw OfflineException("cached release index is invalid", cause = error) }
        return immutableList(targets.map { target ->
            val raw = target.raw
            val files = target.files.values.sortedWith(Comparator { left, right -> left.name.compareTo(right.name) }).map { row ->
                FileInfo(row.name, row.url.toString(), row.size, row.sha256)
            }
            ReleaseInfo(target.datestamp, target.formatVersion, raw["concept_doi"].optionalText(),
                raw["zenodo_version_doi"].optionalText(), raw["content_sha256"].optionalText() ?: "", immutableList(files))
        })
    }

    fun store(cache: Cache, name: String, bytes: ByteArray, etag: String?, baseUrl: String) {
        val url = source(baseUrl, name)
        when (name) {
            "OTC_index.json" -> RemoteBootstrap.parseCatalog(bytes, url)
            "OTC_latest-f1.json", "OTC_latest.json" -> RemoteBootstrap.parsePointer(bytes, url)
            else -> throw InvalidArgumentException("invalid pointer filename")
        }
        cache.writePointer(name, bytes, etag)
    }

    private fun source(baseUrl: String, name: String): java.net.URL {
        val base = try { URI(if (baseUrl.endsWith('/')) baseUrl else "$baseUrl/") }
        catch (error: Exception) { throw InvalidArgumentException("invalid base URL", cause = error) }
        if (base.scheme !in listOf("http", "https") || base.host == null || base.query != null || base.fragment != null) {
            throw InvalidArgumentException("invalid base URL")
        }
        return base.resolve(name).toURL()
    }
}
