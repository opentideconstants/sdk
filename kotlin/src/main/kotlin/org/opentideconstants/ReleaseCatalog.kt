package org.opentideconstants

/** Materialize the reference release summaries from validated online pointers. */
internal object ReleaseCatalog {
    fun releases(baseUrl: String, timeout: Double, userAgent: String?): List<ReleaseInfo> =
        immutableList(RemoteBootstrap.catalog(baseUrl, timeout, userAgent).map(::materialize))

    fun latest(baseUrl: String, timeout: Double, userAgent: String?): ReleaseInfo =
        materialize(RemoteBootstrap.latest(baseUrl, timeout, userAgent))

    private fun materialize(target: RemoteBootstrap.Target): ReleaseInfo {
        val raw = target.raw
        val files = target.files.values.sortedWith(Comparator { left, right -> left.name.compareTo(right.name) }).map { row ->
            FileInfo(row.name, row.url.toString(), row.size, row.sha256)
        }
        return ReleaseInfo(target.datestamp, target.formatVersion, raw["concept_doi"].optionalText(),
            raw["zenodo_version_doi"].optionalText(), raw["content_sha256"].optionalText() ?: "", immutableList(files))
    }
}
