/* SHA-256 with the CPU's SHA instructions gives the digest of the portable
 * code: known vectors, every length around the block size, unaligned input,
 * and a large buffer, with and without the instructions. */
#include "otc_test.h"
#include "otc_internal.h"

static void digest(int portable, const void *data, size_t len, char hex[65])
{
    otc__sha256_hw_disable(portable);
    otc__sha256_mem(data, len, hex);
    otc__sha256_hw_disable(0);
}

int main(void)
{
    static unsigned char buf[3 << 20];
    char a[65], b[65];
    size_t i, len;
    uint32_t x = 2463534242u;
    for (i = 0; i < sizeof buf; i++) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; buf[i] = (unsigned char)x; }
    printf("SHA instructions: %s\n", otc__sha256_hw_available() ? "yes" : "no");

    digest(0, "abc", 3, a);
    CHECK(strcmp(a, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad") == 0);
    digest(0, "", 0, a);
    CHECK(strcmp(a, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855") == 0);
    digest(0, "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq", 56, a);
    CHECK(strcmp(a, "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1") == 0);

    for (len = 0; len <= 300; len++) {
        digest(1, buf + (len & 7), len, a);
        digest(0, buf + (len & 7), len, b);
        CHECK(strcmp(a, b) == 0);
    }
    digest(1, buf + 3, sizeof buf - 3, a);
    digest(0, buf + 3, sizeof buf - 3, b);
    CHECK(strcmp(a, b) == 0);
    return test_done("test_sha256_hw");
}
