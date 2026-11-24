// Generated from conformance/api.json.
package org.opentideconstants

enum class Kind(val value: String) {
    TIDE("tide"),
    CURRENT("current"),
    OTHER("other")
}

enum class StationType(val value: String) {
    REFERENCE("reference"),
    SUBORDINATE("subordinate"),
    OTHER("other")
}

enum class StationStatus(val value: String) {
    ACTIVE("active"),
    REMOVED("removed"),
    OTHER("other")
}

enum class RemovedReason(val value: String) {
    MERGED("merged"),
    DUPLICATE("duplicate"),
    OTHER("other")
}

enum class SourceType(val value: String) {
    OFFICIAL("official"),
    GAUGE("gauge"),
    MODEL("model"),
    OTHER("other")
}

enum class Quantity(val value: String) {
    WATER_LEVEL("water_level"),
    CURRENT("current"),
    OTHER("other")
}

enum class QcStatus(val value: String) {
    OK("ok"),
    FLAGGED("flagged"),
    NO_CONSTANTS("no_constants"),
    OTHER("other")
}

enum class LoadedFrom(val value: String) {
    DOWNLOAD("download"),
    CACHE("cache"),
    CACHE_AFTER_ERROR("cache_after_error"),
    FILE("file"),
    FILE_UNVERIFIED("file_unverified"),
    OTHER("other")
}

enum class PhaseReference(val value: String) {
    GREENWICH_UTC("greenwich_utc"),
    LOCAL("local"),
    OTHER("other")
}

enum class NodalHandling(val value: String) {
    F_U_AT_PREDICTION("f_u_at_prediction"),
    NONE("none"),
    OTHER("other")
}

enum class CanaryStatus(val value: String) {
    PASS("pass"),
    FAIL("fail"),
    NOT_APPLICABLE("not_applicable"),
    OTHER("other")
}

enum class HeightAdjustedType(val value: String) {
    R("R"),
    A("A"),
    OTHER("other")
}

enum class DroppedReason(val value: String) {
    RAYLEIGH("rayleigh"),
    NOISE("noise"),
    LONG_PERIOD_RULE("long_period_rule"),
    NON_TIDAL_RULE("non_tidal_rule"),
    CONVENTION("convention"),
    OTHER("other")
}

enum class QcFlagName(val value: String) {
    TIME_BASE("time_base"),
    BROKEN_RECORD("broken_record"),
    MICROTIDAL("microtidal"),
    NON_TIDAL_SIGNAL("non_tidal_signal"),
    SHORT_RECORD("short_record"),
    SIBLING_DISAGREEMENT("sibling_disagreement"),
    CARRIED_OVER("carried_over"),
    FALLBACK_TIME_BASE_DISPUTED("fallback:time_base_disputed"),
    FALLBACK_TIME_BASE_UNRESOLVED("fallback:time_base_unresolved"),
    FALLBACK_REFUSED_FIT("fallback:refused_fit"),
    FALLBACK_SHORT_RECORD_UNCALIBRATED("fallback:short_record_uncalibrated"),
    FALLBACK_SHORT_RECORD_LONG_PERIOD("fallback:short_record_long_period"),
    FALLBACK_PUBLISHED_FULL_LIST("fallback:published_full_list"),
    FALLBACK_RELIABILITY_WITHHELD("fallback:reliability_withheld"),
    FALLBACK_LICENCE_READING("fallback:licence_reading"),
    FALLBACK_DATUM_GATE_FAILED("fallback:datum_gate_failed"),
    FALLBACK_NOT_IN_OTC_INPUT("fallback:not_in_otc_input"),
    FALLBACK_HISTORICAL_OFFSETS("fallback:historical_offsets"),
    OTHER("other")
}

enum class TimeBaseCode(val value: String) {
    VERIFIED("verified"),
    CORRECTED("corrected"),
    UNVERIFIED("unverified"),
    DISPUTED("disputed"),
    OTHER("other")
}

enum class DecisionTier(val value: String) {
    RULE("rule"),
    REVIEW("review"),
    FALLBACK("fallback"),
    OTHER("other")
}

enum class DecisionOutcome(val value: String) {
    ACCEPT("accept"),
    FALLBACK("fallback"),
    OTHER("other")
}

enum class AliasSystem(val value: String) {
    NOAA("noaa"),
    GESLA("gesla"),
    TICON("ticon"),
    XTIDE("xtide"),
    KARTVERKET("kartverket"),
    SLACKWATER("slackwater"),
    WEBCALTIDES("webcaltides"),
    LINZ("linz"),
    SHOM("shom"),
    PEGELONLINE("pegelonline"),
    RWS("rws"),
    MI("mi"),
    DMI("dmi"),
    SMHI("smhi"),
    FMI("fmi"),
    UHSLC("uhslc"),
    OTHER("other")
}

enum class Mode(val value: String) {
    EAGER("eager"),
    STREAM("stream"),
    OTHER("other")
}

enum class OnNetworkError(val value: String) {
    USE_CACHE("use_cache"),
    RAISE("raise"),
    OTHER("other")
}

enum class Format(val value: String) {
    JSON("json"),
    JSON_GZ("json.gz"),
    JSONL("jsonl"),
    OTHER("other")
}

enum class Match(val value: String) {
    EXACT("exact"),
    OTHER("other")
}

enum class ExtremeType(val value: String) {
    HIGH("high"),
    LOW("low"),
    OTHER("other")
}

enum class CurrentEventType(val value: String) {
    MAX_FLOOD("max_flood"),
    MAX_EBB("max_ebb"),
    SLACK_BEFORE_FLOOD("slack_before_flood"),
    SLACK_BEFORE_EBB("slack_before_ebb"),
    OTHER("other")
}

enum class PredictionMethod(val value: String) {
    HARMONIC("harmonic"),
    FOLDED_OFFSETS("folded_offsets"),
    OFFSETS("offsets"),
    OTHER("other")
}

enum class FallbackReason(val value: String) {
    TIME_BASE_DISPUTED("time_base_disputed"),
    TIME_BASE_UNRESOLVED("time_base_unresolved"),
    REFUSED_FIT("refused_fit"),
    SHORT_RECORD_UNCALIBRATED("short_record_uncalibrated"),
    SHORT_RECORD_LONG_PERIOD("short_record_long_period"),
    PUBLISHED_FULL_LIST("published_full_list"),
    RELIABILITY_WITHHELD("reliability_withheld"),
    LICENCE_READING("licence_reading"),
    DATUM_GATE_FAILED("datum_gate_failed"),
    NOT_IN_OTC_INPUT("not_in_otc_input"),
    HISTORICAL_OFFSETS("historical_offsets"),
    OTHER("other")
}

enum class SourceRole(val value: String) {
    GAUGE_STATION("gauge_station"),
    PUBLISHED_HARMONIC_RECORD("published_harmonic_record"),
    MODEL("model"),
    REFERENCE("reference"),
    OTHER("other")
}

enum class SourceDisposition(val value: String) {
    METADATA_ONLY("metadata_only"),
    NOT_FITTED("not_fitted"),
    LICENCE_RESTRICTED("licence_restricted"),
    UNAVAILABLE("unavailable"),
    RETAINED("retained"),
    OTHER("other")
}
