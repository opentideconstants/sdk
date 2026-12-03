/* SHA-256 compression with the CPU's SHA instructions: ARMv8 SHA2 (aarch64) and
 * Intel SHA extensions (x86-64), selected at run time. The digest is the one the
 * portable vendored code computes; this only makes hashing a cached release fast.
 * On any other target, or a CPU without the instructions, otc__sha256_write
 * feeds the vendored code alone. */
#include "otc_internal.h"
#include "otc_sha256_rename.h"
#include "sha-256.h"
#include "otc_sha256_hw.h"

#include <stdint.h>
#include <string.h>

#if defined(__aarch64__) && (defined(__GNUC__) || defined(__clang__))
#define OTC_SHA256_ARM 1
#elif (defined(__x86_64__) || defined(__amd64__)) && (defined(__GNUC__) || defined(__clang__))
#define OTC_SHA256_X86 1
#endif

#if defined(OTC_SHA256_ARM) || defined(OTC_SHA256_X86)
static const uint32_t K[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};
#endif

#if defined(OTC_SHA256_ARM)
#if defined(__linux__)
#include <sys/auxv.h>
#ifndef HWCAP_SHA2
#define HWCAP_SHA2 (1 << 6)
#endif
#endif
#include <arm_neon.h>

/* GCC 12 and older do not enable the SHA-256 intrinsics with "+sha2"; "+crypto"
 * (AES and SHA-2) works on every GCC that has them. */
#if defined(__clang__)
#define OTC_SHA_TARGET __attribute__((target("sha2")))
#else
#define OTC_SHA_TARGET __attribute__((target("+crypto")))
#endif

OTC_SHA_TARGET static void blocks_arm(uint32_t h[8], const uint8_t *p, size_t n)
{
    uint32x4_t abcd = vld1q_u32(&h[0]), efgh = vld1q_u32(&h[4]);
    while (n--) {
        uint32x4_t w[4], abcd0 = abcd, efgh0 = efgh;
        int i;
        for (i = 0; i < 4; i++) w[i] = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(p + 16 * i)));
        for (i = 0; i < 16; i++) {
            uint32x4_t wk = vaddq_u32(w[i & 3], vld1q_u32(&K[4 * i])), before = abcd;
            abcd = vsha256hq_u32(abcd, efgh, wk);
            efgh = vsha256h2q_u32(efgh, before, wk);
            /* the schedule words of rounds 4i+16..4i+19 */
            if (i < 12) w[i & 3] = vsha256su1q_u32(vsha256su0q_u32(w[i & 3], w[(i + 1) & 3]), w[(i + 2) & 3], w[(i + 3) & 3]);
        }
        abcd = vaddq_u32(abcd, abcd0);
        efgh = vaddq_u32(efgh, efgh0);
        p += 64;
    }
    vst1q_u32(&h[0], abcd);
    vst1q_u32(&h[4], efgh);
}

static int detect(void)
{
#if defined(__APPLE__) || defined(__ARM_FEATURE_SHA2)
    return 1; /* every Apple arm64 CPU has the SHA2 instructions */
#elif defined(__linux__)
    return (getauxval(AT_HWCAP) & HWCAP_SHA2) != 0;
#else
    return 0;
#endif
}

#elif defined(OTC_SHA256_X86)
#include <cpuid.h>
#include <immintrin.h>

__attribute__((target("sha,sse4.1,ssse3"))) static void blocks_x86(uint32_t h[8], const uint8_t *p, size_t n)
{
    const __m128i mask = _mm_set_epi64x(0x0c0d0e0f08090a0bULL, 0x0405060700010203ULL);
    __m128i tmp = _mm_loadu_si128((const __m128i *)&h[0]);  /* dcba */
    __m128i state1 = _mm_loadu_si128((const __m128i *)&h[4]); /* hgfe */
    __m128i state0;
    tmp = _mm_shuffle_epi32(tmp, 0xB1);          /* cdab */
    state1 = _mm_shuffle_epi32(state1, 0x1B);    /* efgh */
    state0 = _mm_alignr_epi8(tmp, state1, 8);    /* abef */
    state1 = _mm_blend_epi16(state1, tmp, 0xF0); /* cdgh */
    while (n--) {
        __m128i w[4], abef = state0, cdgh = state1;
        int i;
        for (i = 0; i < 4; i++) w[i] = _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)(p + 16 * i)), mask);
        for (i = 0; i < 16; i++) {
            __m128i msg = _mm_add_epi32(w[i & 3], _mm_loadu_si128((const __m128i *)&K[4 * i]));
            state1 = _mm_sha256rnds2_epu32(state1, state0, msg);
            msg = _mm_shuffle_epi32(msg, 0x0E);
            state0 = _mm_sha256rnds2_epu32(state0, state1, msg);
            /* the schedule words of rounds 4i+16..4i+19 */
            if (i < 12) {
                __m128i next = _mm_add_epi32(_mm_sha256msg1_epu32(w[i & 3], w[(i + 1) & 3]),
                                             _mm_alignr_epi8(w[(i + 3) & 3], w[(i + 2) & 3], 4));
                w[i & 3] = _mm_sha256msg2_epu32(next, w[(i + 3) & 3]);
            }
        }
        state0 = _mm_add_epi32(state0, abef);
        state1 = _mm_add_epi32(state1, cdgh);
        p += 64;
    }
    tmp = _mm_shuffle_epi32(state0, 0x1B);       /* feba */
    state1 = _mm_shuffle_epi32(state1, 0xB1);    /* dchg */
    state0 = _mm_blend_epi16(tmp, state1, 0xF0); /* dcba */
    state1 = _mm_alignr_epi8(state1, tmp, 8);    /* hgfe */
    _mm_storeu_si128((__m128i *)&h[0], state0);
    _mm_storeu_si128((__m128i *)&h[4], state1);
}

static int detect(void)
{
    unsigned a, b, c, d;
    if (!__get_cpuid(1, &a, &b, &c, &d) || !(c & bit_SSE4_1) || !(c & bit_SSSE3)) return 0;
    if (__get_cpuid_max(0, NULL) < 7) return 0;
    __cpuid_count(7, 0, a, b, c, d);
    return (b & (1u << 29)) != 0; /* SHA extensions */
}
#endif

/* 1 when the CPU has the instructions, 0 when not, -1 before the first test. A
 * race between threads only repeats the same test. */
static volatile int hw_state = -1;

int otc__sha256_hw_available(void)
{
#if defined(OTC_SHA256_ARM) || defined(OTC_SHA256_X86)
    if (hw_state < 0) hw_state = detect();
    return hw_state;
#else
    return 0;
#endif
}

void otc__sha256_hw_disable(int disabled)
{
    hw_state = disabled ? 0 : -1;
}

void otc__sha256_write(struct Sha_256 *ctx, const void *data, size_t len)
{
    const uint8_t *p = (const uint8_t *)data;
    /* Whole blocks go to the instructions when no partial block is buffered; the
     * vendored code keeps the rest, the length and the padding. */
    if (len >= SIZE_OF_SHA_256_CHUNK && ctx->space_left == SIZE_OF_SHA_256_CHUNK && otc__sha256_hw_available()) {
        size_t blocks = len / SIZE_OF_SHA_256_CHUNK;
#if defined(OTC_SHA256_ARM)
        blocks_arm(ctx->h, p, blocks);
#elif defined(OTC_SHA256_X86)
        blocks_x86(ctx->h, p, blocks);
#endif
        ctx->total_len += (uint64_t)blocks * SIZE_OF_SHA_256_CHUNK;
        p += blocks * SIZE_OF_SHA_256_CHUNK;
        len -= blocks * SIZE_OF_SHA_256_CHUNK;
    }
    if (len) sha_256_write(ctx, p, len);
}
