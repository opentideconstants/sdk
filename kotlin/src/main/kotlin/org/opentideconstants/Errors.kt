// Generated from conformance/api.json.
package org.opentideconstants

open class OpenTideConstantsException internal constructor(
    message: String,
    val code: String,
    val fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : Exception(message, cause)

class NetworkException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "network", fields, cause)

class ReleaseNotFoundException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "release_not_found", fields, cause)

class OfflineException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "offline_unavailable", fields, cause)

class ChecksumException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "checksum_mismatch", fields, cause)

class UnsupportedFormatException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "unsupported_format", fields, cause)

class ReaderTooOldException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "reader_too_old", fields, cause)

class InvalidReleaseException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "invalid_release", fields, cause)

class StationNotFoundException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "station_not_found", fields, cause)

class StationRemovedException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "station_removed", fields, cause)

class PinnedReleaseException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "pinned_release", fields, cause)

class CacheException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "cache", fields, cause)

class FileExistsException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "file_exists", fields, cause)

class UnsupportedException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "unsupported", fields, cause)

class FileException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "io", fields, cause)

class InvalidArgumentException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "invalid_argument", fields, cause)

class NoConstantsException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "no_constants", fields, cause)

class QuantityMismatchException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "quantity_mismatch", fields, cause)

class UnsupportedConventionException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "unsupported_convention", fields, cause)

class NoAstroTableException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "no_astro_table", fields, cause)

class UnsupportedConstituentException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "unsupported_constituent", fields, cause)

class TimeOutOfRangeException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "time_out_of_range", fields, cause)

class DatumUnavailableException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "datum_unavailable", fields, cause)

class BinNotFoundException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "bin_not_found", fields, cause)

class ExtremesOnlyException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "extremes_only", fields, cause)

class LocalTimeUnavailableException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "local_time_unavailable", fields, cause)

class UnknownTimeZoneException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "unknown_time_zone", fields, cause)

class ReferenceUnavailableException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "reference_unavailable", fields, cause)

class HistoricalOffsetsExcludedException internal constructor(
    message: String,
    fields: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null
) : OpenTideConstantsException(message, "historical_offsets_excluded", fields, cause)
