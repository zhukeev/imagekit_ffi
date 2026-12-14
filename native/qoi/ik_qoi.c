/* QOI codec for imagekit_ffi, on top of the reference qoi.h. */
#include "ik_qoi.h"

#include <stdlib.h>

#define QOI_NO_STDIO
#define QOI_IMPLEMENTATION
#include "third_party/qoi.h"

static uint32_t be32(const uint8_t *p) {
  return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

int ik_qoi_version_str(uint8_t *out, int out_cap) {
  if (!out || out_cap <= 0) return -1;
  snprintf((char *)out, (size_t)out_cap, "%s", "qoi (phoboslab ffb2d2c)");
  return 0;
}

int ik_qoi_get_info(const uint8_t *d, int len, int *out_w, int *out_h,
                    char *err, int err_cap) {
  if (!d || len < QOI_HEADER_SIZE + (int)sizeof(qoi_padding)) {
    ik_set_err(err, err_cap, "QOI too small");
    return -1;
  }
  if (be32(d) != QOI_MAGIC) {
    ik_set_err(err, err_cap, "Not a QOI image (missing 'qoif' magic)");
    return -2;
  }
  const uint32_t w = be32(d + 4), h = be32(d + 8);
  if (w > 0x7FFFFFFF || h > 0x7FFFFFFF ||
      ik_check_dims((int)w, (int)h, err, err_cap)) {
    ik_set_err(err, err_cap, "Invalid QOI dimensions");
    return -3;
  }
  if (out_w) *out_w = (int)w;
  if (out_h) *out_h = (int)h;
  return 0;
}

int ik_qoi_decode(const uint8_t *d, int len, uint8_t *out, int stride, int w,
                  int h, int pf, char *err, int err_cap) {
  int iw, ih;
  int rc = ik_qoi_get_info(d, len, &iw, &ih, err, err_cap);
  if (rc) return rc;
  if (!out || !ik_pf_bpp(pf)) {
    ik_set_err(err, err_cap, "Unsupported pixel format for QOI");
    return -4;
  }
  if (iw != w || ih != h) {
    ik_set_err(err, err_cap, "Output size does not match the QOI header");
    return -5;
  }
  qoi_desc desc;
  uint8_t *rgba = (uint8_t *)qoi_decode(d, len, &desc, 4);
  if (!rgba) {
    ik_set_err(err, err_cap, "QOI decode failed");
    return -6;
  }
  ik_rgba_to_pf(rgba, w, h, out, stride, pf);
  free(rgba);
  return 0;
}

int ik_qoi_encode(const uint8_t *px, int w, int h, int stride, int pf,
                  uint8_t **out, int64_t *out_len, char *err, int err_cap) {
  if (!px || !out || !out_len) {
    ik_set_err(err, err_cap, "Null pointer");
    return -1;
  }
  if (ik_check_dims(w, h, err, err_cap)) return -2;
  const int bpp = ik_pf_bpp(pf);
  if (!bpp) {
    ik_set_err(err, err_cap, "Unsupported pixel format for QOI");
    return -3;
  }
  if (stride <= 0) stride = w * bpp;

  const int channels = ik_pf_has_alpha(pf) ? 4 : 3;
  const uint8_t *src = px;
  uint8_t *tmp = NULL;
  const int direct = (pf == IK_PF_RGBA || pf == IK_PF_RGB) && stride == w * bpp;
  if (!direct) {
    tmp = (uint8_t *)malloc((size_t)w * h * channels);
    if (!tmp) {
      ik_set_err(err, err_cap, "Out of memory");
      return -4;
    }
    uint8_t rgba[4];
    for (int y = 0; y < h; y++) {
      const uint8_t *s = px + (size_t)y * stride;
      uint8_t *o = tmp + (size_t)y * w * channels;
      for (int x = 0; x < w; x++, o += channels) {
        ik_read_px(s + (size_t)x * bpp, pf, rgba);
        o[0] = rgba[0];
        o[1] = rgba[1];
        o[2] = rgba[2];
        if (channels == 4) o[3] = rgba[3];
      }
    }
    src = tmp;
  }

  qoi_desc desc = {(unsigned)w, (unsigned)h, (unsigned char)channels, QOI_SRGB};
  int len = 0;
  void *enc = qoi_encode(src, &desc, &len);
  free(tmp);
  if (!enc) {
    ik_set_err(err, err_cap, "QOI encode failed");
    return -5;
  }
  *out = (uint8_t *)enc;
  *out_len = len;
  return 0;
}

void ik_qoi_free(void *p) { free(p); }
