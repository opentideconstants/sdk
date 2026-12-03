/* otc_station and otc_require_station follow tombstone merged_into links
 * (tests/fixtures/redirect, found from this file's path):
 *   one hop and several hops give the surviving station, and
 *      otc_station_redirected_from gives the id asked for (OTC_E_NOT_FOUND
 *      for a direct lookup);
 *   a loop, or more than 8 links, is OTC_E_INVALID_RELEASE;
 *   a tombstone with no merged_into, a link to one, and a link to an id the
 *      release does not have keep OTC_E_NOT_FOUND / OTC_E_STATION_REMOVED. */
#include "otc_test.h"

static otc_release *g_rel;

static void check_redirect(const char *asked, const char *survivor)
{
    char id[64], from[64];
    otc_station_t *st = NULL;
    int pass;
    for (pass = 0; pass < 2; pass++) {
        otc_status s = pass ? otc_require_station(g_rel, asked, &st) : otc_station(g_rel, asked, &st);
        CHECK_STATUS(s, OTC_OK);
        if (s != OTC_OK) continue;
        CHECK_STATUS(otc_station_station_id(st, id, sizeof id, NULL), OTC_OK);
        CHECK(strcmp(id, survivor) == 0);
        CHECK_STATUS(otc_station_redirected_from(st, from, sizeof from, NULL), OTC_OK);
        CHECK(strcmp(from, asked) == 0);
        otc_station_free(st);
        st = NULL;
    }
}

static void check_invalid(const char *asked, const char *expect)
{
    char msg[512];
    otc_station_t *st = NULL;
    int pass;
    for (pass = 0; pass < 2; pass++) {
        CHECK_STATUS(pass ? otc_require_station(g_rel, asked, &st) : otc_station(g_rel, asked, &st),
                     OTC_E_INVALID_RELEASE);
        CHECK(st == NULL);
        msg[0] = '\0';
        otc_last_error(g_rel, msg, sizeof msg, NULL);
        CHECK(strstr(msg, expect) != NULL);
        if (!strstr(msg, expect)) fprintf(stderr, "message: %s\n", msg);
    }
}

/* Whether path ends in tail, with / or \ as the separator. */
static int ends_with_path(const char *path, const char *tail)
{
    size_t n = strlen(path), m = strlen(tail), i;
    if (n < m) return 0;
    for (i = 0; i < m; i++) {
        char a = path[n - m + i], b = tail[i];
        if (a != b && !(b == '/' && a == '\\')) return 0;
    }
    return 1;
}

static void check_removed(const char *asked)
{
    otc_station_t *st = NULL;
    CHECK_STATUS(otc_station(g_rel, asked, &st), OTC_E_NOT_FOUND);
    CHECK(st == NULL);
    CHECK_STATUS(otc_require_station(g_rel, asked, &st), OTC_E_STATION_REMOVED);
    CHECK(st == NULL);
}

int main(void)
{
    /* __FILE__ is .../c/tests/test_redirect.c; the fixture is .../tests/fixtures/redirect */
    const char *tail = "c/tests/test_redirect.c";
    char path[4096], from[64];
    size_t n = strlen(__FILE__);
    otc_station_t *st = NULL;
    if (!ends_with_path(__FILE__, tail))
        return test_skip("test_redirect", "cannot find the repository from __FILE__");
    snprintf(path, sizeof path, "%.*stests/fixtures/redirect/OTC_20991231.2.jsonl", (int)(n - strlen(tail)), __FILE__);
    CHECK_STATUS(otc_open_file(path, NULL, &g_rel), OTC_OK);
    if (!g_rel) return test_done("test_redirect");

    /* a direct lookup is not redirected */
    CHECK_STATUS(otc_station(g_rel, "OTC-T-0001", &st), OTC_OK);
    CHECK_STATUS(otc_station_redirected_from(st, from, sizeof from, NULL), OTC_E_NOT_FOUND);
    otc_station_free(st);
    st = NULL;

    check_redirect("OTC-T-0005", "OTC-T-0001");   /* one hop */
    check_redirect("OTC-T-0901", "OTC-T-0001");   /* 0901 -> 0902 -> 0005 -> 0001 */
    check_redirect("OTC-T-0931", "OTC-T-0001");   /* 8 links, the most a lookup follows */

    check_invalid("OTC-T-0911", "OTC-T-0911 -> OTC-T-0912 -> OTC-T-0911");
    check_invalid("OTC-T-0930", "more than 8 merged_into links");

    check_removed("OTC-T-0921");   /* no merged_into */
    check_removed("OTC-T-0922");   /* links to 0921 */
    check_removed("OTC-T-0923");   /* links to an id the release does not have */
    CHECK_STATUS(otc_require_station(g_rel, "OTC-T-9999", &st), OTC_E_STATION_NOT_FOUND);

    otc_close(g_rel);
    return test_done("test_redirect");
}
