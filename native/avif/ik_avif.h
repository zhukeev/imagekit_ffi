#ifndef IK_AVIF_H
#define IK_AVIF_H

#include <stdint.h>

#include "../common/ik_pixel.h"

#ifdef __cplusplus
extern "C" {
#endif

IK_EXPORT int ik_avif_version_str(uint8_t *out, int out_cap);

IK_EXPORT int ik_avif_get_info(const uint8_t *data, int data_len, int *out_w,
                               int *out_h, char *err, int err_cap);

/* Decodes the primary image (first frame of a sequence) to 8 bits per
 * channel. Alpha is returned straight. */
IK_EXPORT int ik_avif_decode(const uint8_t *data, int data_len, uint8_t *out,
                             int stride, int w, int h, int pixel_format,
                             char *err, int err_cap);

/* quality 0..100 (100 = lossless: 4:4:4 with identity matrix);
 * subsampling 0 = 4:4:4, 1 = 4:2:2, 2 = 4:2:0 (Dart Subsampling values),
 * ignored when lossless; speed 0 (slowest) .. 10 (fastest), -1 = default;
 * threads <= 0 picks the number of CPUs. */
IK_EXPORT int ik_avif_encode(const uint8_t *pixels, int w, int h, int stride,
                             int pixel_format, int quality, int subsampling,
                             int speed, int threads, uint8_t **out,
                             int64_t *out_len, char *err, int err_cap);

/* Every frame as contiguous RGBA (count * w * h * 4) and durations in ms.
 * loop is total plays (0 = forever). Free both with ik_avif_free. */
IK_EXPORT int ik_avif_anim_decode(const uint8_t *data, int data_len,
                                  uint8_t **out_frames,
                                  int32_t **out_durations, int *out_count,
                                  int *out_w, int *out_h, int *out_loop,
                                  char *err, int err_cap);

IK_EXPORT int ik_avif_anim_encode(const uint8_t *frames, int w, int h,
                                  int count, const int32_t *durations_ms,
                                  int loop_count, int quality, int speed,
                                  int threads, uint8_t **out,
                                  int64_t *out_len, char *err, int err_cap);

IK_EXPORT void ik_avif_free(void *p);

#ifdef __cplusplus
}
#endif

#endif /* IK_AVIF_H */
