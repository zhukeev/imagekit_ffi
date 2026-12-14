#ifndef IK_GIF_H
#define IK_GIF_H

#include <stdint.h>

#include "../common/ik_pixel.h"

#ifdef __cplusplus
extern "C" {
#endif

IK_EXPORT int ik_gif_version_str(uint8_t *out, int out_cap);

/* Logical screen size. */
IK_EXPORT int ik_gif_get_info(const uint8_t *data, int data_len, int *out_w,
                              int *out_h, char *err, int err_cap);

/* First frame, composited on a transparent canvas. [stride] 0 = tight. */
IK_EXPORT int ik_gif_decode(const uint8_t *data, int data_len, uint8_t *out,
                            int stride, int w, int h, int pixel_format,
                            char *err, int err_cap);

/* One-frame GIF. Exact palette when the image has <= 256 colours, otherwise
 * median-cut quantisation; alpha < 128 becomes transparent. */
IK_EXPORT int ik_gif_encode(const uint8_t *pixels, int w, int h, int stride,
                            int pixel_format, uint8_t **out, int64_t *out_len,
                            char *err, int err_cap);

/* Every frame, composited (disposal and transparency applied), as RGBA.
 * *out_loop is total plays (0 = forever, 1 = once), not GIF's repeat count.
 * Free both outputs with ik_gif_free. */
IK_EXPORT int ik_gif_anim_decode(const uint8_t *data, int data_len,
                                 uint8_t **out_frames, int32_t **out_durations,
                                 int *out_count, int *out_w, int *out_h,
                                 int *out_loop, char *err, int err_cap);

/* Encodes `count` contiguous RGBA frames; durations in ms (stored in
 * centiseconds); loop_count is total plays (0 = forever). */
IK_EXPORT int ik_gif_anim_encode(const uint8_t *frames, int w, int h,
                                 int count, const int32_t *durations_ms,
                                 int loop_count, uint8_t **out,
                                 int64_t *out_len, char *err, int err_cap);

IK_EXPORT void ik_gif_free(void *p);

#ifdef __cplusplus
}
#endif

#endif /* IK_GIF_H */
