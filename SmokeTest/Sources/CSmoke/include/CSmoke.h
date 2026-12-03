#ifndef CSMOKE_H
#define CSMOKE_H

#include <stddef.h>
#include <stdint.h>

// Decodes the first image of an AVIF file and converts it to RGBA.
// Returns 0 on success, otherwise the failing avifResult.
int csmoke_decode(const uint8_t *data, size_t size, uint32_t *width, uint32_t *height, uint32_t *depth);

// Hands dav1d a buffer that is not a sequence header. Returns dav1d's error code.
int csmoke_parse_invalid_sequence_header(void);

#endif
