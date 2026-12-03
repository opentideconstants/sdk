/* SHA-256 with the CPU's SHA instructions when it has them (otc_sha256_hw.c).
 * Include after sha-256.h. */
#ifndef OTC_SHA256_HW_H
#define OTC_SHA256_HW_H
#include <stddef.h>
/* sha_256_write with whole blocks hashed by the CPU's SHA instructions; the same digest. */
void otc__sha256_write(struct Sha_256 *ctx, const void *data, size_t len);
#endif /* OTC_SHA256_HW_H */
