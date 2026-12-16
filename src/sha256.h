#ifndef THREEPM_SHA256_H
#define THREEPM_SHA256_H
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
typedef struct { uint32_t state[8]; uint64_t bits; unsigned char buffer[64]; size_t used; } Sha256;
void sha256_init(Sha256 *ctx);
void sha256_update(Sha256 *ctx, const void *data, size_t size);
void sha256_final(Sha256 *ctx, unsigned char out[32]);
void sha256_hex(const unsigned char hash[32], char out[65]);
int sha256_file(const char *path, char out[65]);
#endif
