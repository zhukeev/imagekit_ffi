#ifndef IK_JXL_H
#define IK_JXL_H

#include <stdint.h>

#include "../common/ik_pixel.h"

#ifdef __cplusplus
extern "C" {
#endif

IK_EXPORT int ik_jxl_version_str(uint8_t *out, int out_cap);

/* Oriented size of the image. */
IK_EXPORT int ik_jxl_get_info(const uint8_t *data, int data_len, int *out_w,
                              int *out_h, char *err, int err_cap);

/* First frame, 8 bits per channel, orientation applied, straight alpha.
 * Lossy (XYB) images are converted to sRGB. */
IK_EXPORT int ik_jxl_decode(const uint8_t *data, int data_len, uint8_t *out,
                            int stride, int w, int h, int pixel_format,
                            char *err, int err_cap);

/* quality 0..100 (100 = lossless, otherwise libjxl's quality→distance
 * mapping; 90 ≈ distance 1.0); effort 1 (fastest) .. 10, 0 = default 7;
 * threads 0 = number of CPUs, 1 = single-threaded. */
IK_EXPORT int ik_jxl_encode(const uint8_t *pixels, int w, int h, int stride,
                            int pixel_format, int quality, int effort,
                            int threads, uint8_t **out, int64_t *out_len,
                            char *err, int err_cap);

/* Every displayed frame as contiguous RGBA plus durations in ms. loop is
 * total plays (0 = forever). Free both with ik_jxl_free. */
IK_EXPORT int ik_jxl_anim_decode(const uint8_t *data, int data_len,
                                 uint8_t **out_frames, int32_t **out_durations,
                                 int *out_count, int *out_w, int *out_h,
                                 int *out_loop, char *err, int err_cap);

IK_EXPORT int ik_jxl_anim_encode(const uint8_t *frames, int w, int h,
                                 int count, const int32_t *durations_ms,
                                 int loop_count, int quality, int effort,
                                 int threads, uint8_t **out, int64_t *out_len,
                                 char *err, int err_cap);

/* Lossless JPEG recompression: the JPEG can be rebuilt bit-exactly with
 * ik_jxl_to_jpeg. */
IK_EXPORT int ik_jxl_from_jpeg(const uint8_t *jpeg, int jpeg_len, int effort,
                               int threads, uint8_t **out, int64_t *out_len,
                               char *err, int err_cap);

/* Rebuilds the original JPEG from a file made by ik_jxl_from_jpeg. */
IK_EXPORT int ik_jxl_to_jpeg(const uint8_t *data, int data_len, uint8_t **out,
                             int64_t *out_len, char *err, int err_cap);

IK_EXPORT void ik_jxl_free(void *p);

#ifdef __cplusplus
}
#endif

#endif /* IK_JXL_H */
