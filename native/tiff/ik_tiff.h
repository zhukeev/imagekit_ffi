#ifndef IK_TIFF_H
#define IK_TIFF_H

#include <stdint.h>

#include "../common/ik_pixel.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Compression ids for ik_tiff_encode (match the Dart TiffCompression). */
enum {
  IK_TIFF_NONE = 0,
  IK_TIFF_LZW = 1,
  IK_TIFF_DEFLATE = 2,
  IK_TIFF_PACKBITS = 3,
};

IK_EXPORT int ik_tiff_version_str(uint8_t *out, int out_cap);

/* Size of the first page. */
IK_EXPORT int ik_tiff_get_info(const uint8_t *data, int data_len, int *out_w,
                               int *out_h, char *err, int err_cap);

/* Number of pages (directories). */
IK_EXPORT int ik_tiff_page_count(const uint8_t *data, int data_len,
                                 int *out_count, char *err, int err_cap);

/* Decodes the first page. Exact for 8-bit RGB/RGBA/gray/gray+alpha; other
 * layouts (palette, 16-bit, CMYK, YCbCr, tiled, ...) go through libtiff's
 * RGBA reader. Alpha is returned straight (not premultiplied). */
IK_EXPORT int ik_tiff_decode(const uint8_t *data, int data_len, uint8_t *out,
                             int stride, int w, int h, int pixel_format,
                             char *err, int err_cap);

/* Writes 8-bit gray (GRAY input), RGBA (formats with alpha, unassociated
 * alpha) or RGB. [compression] is one of IK_TIFF_*; [deflate_level] 1..9
 * applies to Deflate. Free the result with ik_tiff_free. */
IK_EXPORT int ik_tiff_encode(const uint8_t *pixels, int w, int h, int stride,
                             int pixel_format, int compression,
                             int deflate_level, uint8_t **out,
                             int64_t *out_len, char *err, int err_cap);

IK_EXPORT void ik_tiff_free(void *p);

#ifdef __cplusplus
}
#endif

#endif /* IK_TIFF_H */
