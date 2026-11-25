package org.opentideconstants

/** Select the newest cached release the caller can open and, when requested, authenticate. */
internal object OfflineSelection {
    fun <T : AutoCloseable> newest(
        cache: Cache,
        verifyOnOpen: Boolean,
        open: (String, JsonValue.Object) -> T,
        verify: (T) -> Unit
    ): T? {
        for (stamp in cache.cachedReleases()) {
            val marker = cache.verified(stamp) ?: continue
            var candidate: T? = null
            try {
                candidate = open(stamp, marker)
                if (verifyOnOpen) verify(candidate)
                return candidate
            } catch (error: OpenTideConstantsException) {
                if (candidate != null) {
                    try { candidate.close() } catch (closeError: Exception) { error.addSuppressed(closeError) }
                }
                if (error !is OfflineException && error !is ChecksumException && error !is InvalidReleaseException &&
                    error !is UnsupportedFormatException && error !is ReaderTooOldException) throw error
            } catch (error: Throwable) {
                if (candidate != null) {
                    try { candidate.close() } catch (closeError: Exception) { error.addSuppressed(closeError) }
                }
                throw error
            }
        }
        return null
    }
}
