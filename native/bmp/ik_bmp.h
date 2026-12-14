#ifndef IK_BMP_H
#define IK_BMP_H

#include <stdint.h>

#include "../common/ik_pixel.h"

#ifdef __cplusplus
extern "C" {
#endif

IK_EXPORT int ik_bmp_version_str(uint8_t *out, int out_cap);

/* Reads width/height from a BMP header. Returns 0 on success. */
IK_EXPORT int ik_bmp_get_info(const uint8_t *data, int data_len, int *out_w,
                              int *out_h, char *err, int err_cap);

/* Decodes any common BMP: 1/2/4/8-bit palette, 16/24/32-bit, BI_RGB, RLE4,
 * RLE8, BI_BITFIELDS and BI_ALPHABITFIELDS, core/V3/V4/V5 headers, top-down
 * or bottom-up. [stride] 0 = tight. */
IK_EXPORT int ik_bmp_decode(const uint8_t *data, int data_len, uint8_t *out,
                            int stride, int w, int h, int pixel_format,
                            char *err, int err_cap);

/* Encodes 24-bit BGR, 32-bit BGRA (V5 header with an alpha mask) when the
 * pixel format has alpha, or 8-bit grayscale palette for GRAY input. The
 * result is freed with ik_bmp_free. */
IK_EXPORT int ik_bmp_encode(const uint8_t *pixels, int w, int h, int stride,
                            int pixel_format, uint8_t **out, int64_t *out_len,
                            char *err, int err_cap);

IK_EXPORT void ik_bmp_free(void *p);

#ifdef __cplusplus
}
#endif

#endif /* IK_BMP_H */
