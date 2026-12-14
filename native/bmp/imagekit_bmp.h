#ifndef IMAGEKIT_BMP_H
#define IMAGEKIT_BMP_H

#include <stdint.h>

#ifdef __cplusplus
extern "C"
{
#endif

  int bmpx_version_str(uint8_t *out, int out_cap);

  int bmpx_get_header(
      const uint8_t *data,
      int data_len,
      int *out_width,
      int *out_height,
      int *out_colorspace,
      char *err,
      int err_cap);

  int bmpx_decode_to_pixels(
      const uint8_t *data,
      int data_len,
      uint8_t *out_pixels,
      int out_stride,
      int out_width,
      int out_height,
      int pixel_format,
      int flags,
      char *err,
      int err_cap);

  int bmpx_encode_from_pixels(
      const uint8_t *pixels,
      int width,
      int height,
      int in_stride,
      int pixel_format,
      int flags,
      uint8_t **out_bmp,
      int64_t *out_size,
      char *err,
      int err_cap);

  void bmpx_free(uint8_t *buf);

#ifdef __cplusplus
}
#endif

#endif // IMAGEKIT_BMP_H