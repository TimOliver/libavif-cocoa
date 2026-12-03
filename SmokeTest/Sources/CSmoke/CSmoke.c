// The framework-style includes a C or Objective-C consumer would write.
#include <avif/avif.h>
#include <avif/dav1d/dav1d.h>

#include "CSmoke.h"

int csmoke_decode(const uint8_t *data, size_t size, uint32_t *width, uint32_t *height, uint32_t *depth) {
    avifDecoder *decoder = avifDecoderCreate();
    if (!decoder) return AVIF_RESULT_OUT_OF_MEMORY;

    avifResult result = avifDecoderSetIOMemory(decoder, data, size);
    if (result == AVIF_RESULT_OK) result = avifDecoderParse(decoder);
    if (result == AVIF_RESULT_OK) result = avifDecoderNextImage(decoder);
    if (result == AVIF_RESULT_OK) {
        *width = decoder->image->width;
        *height = decoder->image->height;
        *depth = decoder->image->depth;

        avifRGBImage rgb;
        avifRGBImageSetDefaults(&rgb, decoder->image);
        result = avifRGBImageAllocatePixels(&rgb);
        if (result == AVIF_RESULT_OK) {
            result = avifImageYUVToRGB(decoder->image, &rgb);
            avifRGBImageFreePixels(&rgb);
        }
    }
    avifDecoderDestroy(decoder);
    return (int)result;
}

int csmoke_parse_invalid_sequence_header(void) {
    static const uint8_t zeros[8] = { 0 };
    Dav1dSequenceHeader header;
    return dav1d_parse_sequence_header(&header, zeros, sizeof zeros);
}
