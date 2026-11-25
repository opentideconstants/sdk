package org.opentideconstants

/** Decide and validate an update without closing or replacing the held release. */
internal object Update {
    fun check(current: Release, latest: ReleaseInfo): ReleaseInfo? {
        current.checkOpen()
        return if (newer(latest.datestamp, current.datestamp)) latest else null
    }

    fun validate(current: Release, pinned: Boolean, offline: Boolean) {
        current.checkOpen()
        if (pinned) throw PinnedReleaseException("the client is pinned")
        if (offline) throw OfflineException("update needs the latest pointer")
    }

    fun plan(current: Release, latest: ReleaseInfo, pinned: Boolean, offline: Boolean): UpdateResult {
        validate(current, pinned, offline)
        val from = current.datestamp
        val next = check(current, latest)
        return if (next == null) UpdateResult(false, from, from) else UpdateResult(true, from, next.datestamp)
    }

    fun complete(current: Release, plan: UpdateResult, replacement: OpenTideConstants) {
        try {
            current.checkOpen()
            if (!plan.updated || replacement.release.datestamp != plan.to) throw InvalidReleaseException("updated release differs from pointer")
        } catch (error: Throwable) {
            replacement.close()
            throw error
        }
    }

    private fun newer(candidate: String, current: String): Boolean {
        val pattern = Regex("[0-9]{8}(\\.[2-9]|\\.[1-9][0-9]{1,8})?")
        if (!pattern.matches(candidate) || !pattern.matches(current)) throw InvalidReleaseException("invalid datestamp")
        val date = candidate.substringBefore('.').compareTo(current.substringBefore('.'))
        return if (date != 0) date > 0 else candidate.substringAfter('.', "1").toLong() > current.substringAfter('.', "1").toLong()
    }
}
