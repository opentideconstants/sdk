/* SHA-256 with the CPU's SHA instructions gives the digest of the portable
 * code: known vectors, every length around the block size, unaligned input, a
 * large buffer, and streams split so that a partial block is buffered before
 * more input arrives. Skipped (with a message) when the CPU has no SHA
 * instructions, because both sides would then be the portable code. */
#include "otc_test.h"
#include "otc_internal.h"
#include "otc_sha256_rename.h"
#include "sha-256.h"
#include "otc_sha256_hw.h"

static void hexify(const uint8_t hash[SIZE_OF_SHA_256_HASH], char hex[65])
{
    static const char digits[] = "0123456789abcdef";
    int i;
    for (i = 0; i < SIZE_OF_SHA_256_HASH; i++) {
        hex[2 * i] = digits[hash[i] >> 4];
        hex[2 * i + 1] = digits[hash[i] & 15];
    }
    hex[64] = '\0';
}

static void digest(int portable, const void *data, size_t len, char hex[65])
{
    otc__sha256_hw_disable(portable);
    otc__sha256_mem(data, len, hex);
    otc__sha256_hw_disable(0);
}

/* data written in three parts, split at a and b, with the instructions enabled. */
static void streamed(const unsigned char *data, size_t len, size_t a, size_t b, char hex[65])
{
    struct Sha_256 ctx;
    uint8_t hash[SIZE_OF_SHA_256_HASH];
    sha_256_init(&ctx, hash);
    otc__sha256_write(&ctx, data, a);
    otc__sha256_write(&ctx, data + a, b - a);
    otc__sha256_write(&ctx, data + b, len - b);
    sha_256_close(&ctx);
    hexify(hash, hex);
}

int main(void)
{
    static unsigned char buf[3 << 20];
    static const size_t splits[] = {0, 1, 13, 63, 64, 65, 100, 127, 128, 129, 200, 255, 256, 257, 1000};
    char a[65], b[65];
    size_t i, j, len;
    uint32_t x = 2463534242u;
    for (i = 0; i < sizeof buf; i++) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; buf[i] = (unsigned char)x; }

    digest(0, "abc", 3, a);
    CHECK(strcmp(a, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad") == 0);
    digest(0, "", 0, a);
    CHECK(strcmp(a, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855") == 0);
    digest(0, "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq", 56, a);
    CHECK(strcmp(a, "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1") == 0);
    if (!otc__sha256_hw_available()) {
        printf("SKIP test_sha256_hw: this CPU has no SHA-256 instructions, so only the portable code ran\n");
        return g_failures ? 1 : TEST_SKIP_RC;
    }

    for (len = 0; len <= 300; len++) {
        digest(1, buf + (len & 7), len, a);
        digest(0, buf + (len & 7), len, b);
        CHECK(strcmp(a, b) == 0);
    }
    digest(1, buf + 3, sizeof buf - 3, a);
    digest(0, buf + 3, sizeof buf - 3, b);
    CHECK(strcmp(a, b) == 0);

    /* A buffered partial block, then more input: whole blocks resume on the instructions. */
    for (len = 1000; len <= 1000 + 64; len += 64) {
        digest(1, buf + 5, len, a);
        for (i = 0; i < sizeof splits / sizeof splits[0]; i++) {
            for (j = i; j < sizeof splits / sizeof splits[0]; j++) {
                if (splits[j] > len) continue;
                streamed(buf + 5, len, splits[i], splits[j], b);
                CHECK(strcmp(a, b) == 0);
            }
        }
    }
    return test_done("test_sha256_hw");
}
