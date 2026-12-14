#ifndef IK_QOI_H
#define IK_QOI_H

#include <stdint.h>

#include "../common/ik_pixel.h"

#ifdef __cplusplus
extern "C" {
#endif

IK_EXPORT int ik_qoi_version_str(uint8_t *out, int out_cap);
IK_EXPORT int ik_qoi_get_info(const uint8_t *data, int data_len, int *out_w,
                              int *out_h, char *err, int err_cap);
IK_EXPORT int ik_qoi_decode(const uint8_t *data, int data_len, uint8_t *out,
                            int stride, int w, int h, int pixel_format,
                            char *err, int err_cap);
/* Writes 4 channels when the pixel format has alpha, otherwise 3. */
IK_EXPORT int ik_qoi_encode(const uint8_t *pixels, int w, int h, int stride,
                            int pixel_format, uint8_t **out, int64_t *out_len,
                            char *err, int err_cap);
IK_EXPORT void ik_qoi_free(void *p);

#ifdef __cplusplus
}
#endif

#endif /* IK_QOI_H */
