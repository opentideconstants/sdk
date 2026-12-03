/* Error classification in the core library.
 * otc_require_station for a removed id whose tombstone line cannot be
 *      read reports that failure, not station_removed with "?" fields (the
 *      tombstone's merged_into names no station, so the lookup does not
 *      follow it).
 * otc_station_offsets on a station with no offsets (NOT_FOUND) leaves
 *      no stale values from an earlier call in *out: every field the earlier
 *      call set is cleared.
 * otc_open_file with require_checksum and no OTC_{D}.sha256 next to
 *      the file is OTC_E_CHECKSUM, "no OTC_{D}.sha256 next to the file", the
 *      same as otc_verify_file; without require_checksum it opens
 *      (file_unverified), the control. */
#include "otc_test.h"

#include <math.h>

#define TOMB(id) "{\"station_id\":\"" id "\",\"status\":\"removed\",\"name\":\"Gone\",\"removed_in\":\"20980101\",\"removed_reason\":\"merged\",\"merged_into\":\"OTC-X-9\"}"

int main(void)
{
    char *dir = test_tmpdir(), *path, msg[512];
    otc_release *rel = NULL;
    otc_station_t *st = NULL;
    size_t need;
    FILE *f;
    test_write(dir, "OTC_20990101.meta.json", TEST_META("20990101"));
    test_write(dir, "OTC_20990101.jsonl", TEST_STATION("OTC-X-1", "One") "\n" TOMB("OTC-X-2") "\n");
    path = test_join(dir, "OTC_20990101.jsonl");
    CHECK_STATUS(otc_open_file(path, NULL, &rel), OTC_OK);
    if (!rel) return test_done("test_errors");
    CHECK_STATUS(otc_require_station(rel, "OTC-X-2", &st), OTC_E_STATION_REMOVED);
    msg[0] = '\0';
    CHECK_STATUS(otc_last_error(rel, msg, sizeof msg, &need), OTC_OK);
    CHECK(strstr(msg, "merged into OTC-X-9") != NULL);
    if (!strstr(msg, "merged into OTC-X-9")) fprintf(stderr, "message: %s\n", msg);
    /* the file changes under the open handle: the tombstone line is no longer JSON */
    f = fopen(path, "r+b");
    if (!f || fseek(f, -20, SEEK_END) != 0 || fputs("#################\n", f) < 0 || fclose(f) != 0) {
        perror(path);
        return 2;
    }
    CHECK_STATUS(otc_require_station(rel, "OTC-X-2", &st), OTC_E_INVALID_RELEASE);
    msg[0] = '\0';
    CHECK_STATUS(otc_last_error(rel, msg, sizeof msg, &need), OTC_OK);
    CHECK(strstr(msg, "removed in ?") == NULL && strstr(msg, "not JSON") != NULL);
    if (strstr(msg, "removed in ?") || !strstr(msg, "not JSON")) fprintf(stderr, "message: %s\n", msg);
    otc_close(rel);
    rel = NULL;
    /* Missing offsets clear the output pointer. */
    test_write(dir, "OTC_20990101.jsonl", TEST_STATION("OTC-X-1", "One") "\n"
               "{\"station_id\":\"OTC-X-2\",\"status\":\"active\",\"name\":\"B\",\"lat\":1,\"lon\":1,\"type\":\"subordinate\","
               "\"subordinate_offsets\":{\"reference_station_id\":\"OTC-X-1\",\"licence_id\":\"l1\",\"time_offset_high_min\":12,"
               "\"time_offset_low_min\":-7,\"height_offset_high\":1.25,\"height_offset_low\":0.5,\"height_adjusted_type\":\"R\"},"
               "\"constant_sets\":[]}\n");
    CHECK_STATUS(otc_open_file(path, NULL, &rel), OTC_OK);
    if (rel) {
        otc_station_t *sub = NULL, *ref = NULL;
        otc_offsets_t off;
        memset(&off, 0, sizeof off);
        off.struct_size = sizeof off;
        CHECK_STATUS(otc_station(rel, "OTC-X-2", &sub), OTC_OK);
        CHECK_STATUS(otc_station(rel, "OTC-X-1", &ref), OTC_OK);
        CHECK_STATUS(otc_station_offsets(sub, &off), OTC_OK);
        /* the premise: the first call sets every field */
        CHECK(off.time_offset_high_min == 12 && off.time_offset_low_min == -7 && off.height_offset_high == 1.25
              && off.height_offset_low == 0.5 && off.height_adjusted_type == OTC_HEIGHT_ADJUSTED_TYPE_R);
        CHECK(off.reference_station_id != NULL && off.licence_id != NULL);
        CHECK_STATUS(otc_station_offsets(ref, &off), OTC_E_NOT_FOUND);
        CHECK(off.reference_station_id == NULL && off.licence_id == NULL);
        CHECK(isnan(off.time_offset_high_min) && isnan(off.time_offset_low_min));
        CHECK(isnan(off.height_offset_high) && isnan(off.height_offset_low));
        CHECK(off.height_adjusted_type == OTC_HEIGHT_ADJUSTED_TYPE_UNSET);
        CHECK(off.struct_size == sizeof off);
        otc_station_free(sub);
        otc_station_free(ref);
    }
    otc_close(rel);
    rel = NULL;
    /* No OTC_20990101.sha256 in dir. */
    {
        otc_open_options oo;
        otc_error err;
        otc_open_options_init(&oo);
        otc_error_init(&err);
        oo.error = &err;
        oo.require_checksum = true;
        CHECK_STATUS(otc_open_file(path, &oo, &rel), OTC_E_CHECKSUM);
        CHECK(rel == NULL);
        CHECK(err.status == OTC_E_CHECKSUM);
        CHECK(strstr(err.message, "no OTC_20990101.sha256 next to") != NULL);
        if (!strstr(err.message, "no OTC_20990101.sha256 next to")) fprintf(stderr, "message: %s\n", err.message);
        otc_close(rel);
        rel = NULL;
        CHECK_STATUS(otc_verify_file(path, NULL, &err), OTC_E_CHECKSUM);   /* the same answer */
        oo.require_checksum = false;
        CHECK_STATUS(otc_open_file(path, &oo, &rel), OTC_OK);
        if (rel) CHECK(otc_release_loaded_from(rel) == OTC_LOADED_FROM_FILE_UNVERIFIED);
    }
    otc_close(rel);
    free(path);
    free(dir);
    return test_done("test_errors");
}
