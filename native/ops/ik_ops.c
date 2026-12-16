/* Pixel operations for imagekit_ffi. See ik_ops.h for the conventions. */
#include "ik_ops.h"

#include <stddef.h>
#include <stdlib.h>
#include <string.h>

/* The resizer. Everything in it is static: no symbol leaves this file. */
#define STB_IMAGE_RESIZE_STATIC
#define STB_IMAGE_RESIZE_IMPLEMENTATION
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-function"
#endif
#include "third_party/stb_image_resize2.h"
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic pop
#endif

int ik_ops_version_str(uint8_t *out, int out_cap) {
  if (!out || out_cap <= 0) return IK_OPS_EARG;
  snprintf((char *)out, (size_t)out_cap, "%s",
           "imagekit ops (stb_image_resize2 2.51)");
  return IK_OPS_OK;
}

/* ---- argument checks ---- */

static int bpp_ok(int bpp) { return bpp == 1 || bpp == 3 || bpp == 4; }

/* Checks an image description and resolves a zero stride. */
static int image_ok(const uint8_t *px, int w, int h, int bpp, int *stride) {
  if (!px || !bpp_ok(bpp) || ik_check_dims(w, h, NULL, 0)) return 0;
  if (*stride == 0) *stride = w * bpp;
  return *stride >= w * bpp;
}

int ik_ops_transform(const uint8_t *src, int w, int h, int src_stride, int bpp,
                     int op, uint8_t *dst, int dst_stride) {
  if (op < IK_OP_NONE || op > IK_OP_ROT270) return IK_OPS_EARG;
  if (!image_ok(src, w, h, bpp, &src_stride)) return IK_OPS_EARG;
  const int nw = ik_geom_swaps_sides(op) ? h : w;
  if (!dst) return IK_OPS_EARG;
  if (dst_stride == 0) dst_stride = nw * bpp;
  if (dst_stride < nw * bpp) return IK_OPS_EARG;
  ik_geom_transform(src, w, h, src_stride, bpp, op, dst, dst_stride);
  return IK_OPS_OK;
}

int ik_ops_transform_in_place(uint8_t *px, int w, int h, int stride, int bpp,
                              int op) {
  if (op != IK_OP_NONE && op != IK_OP_HFLIP && op != IK_OP_VFLIP &&
      op != IK_OP_ROT180) {
    return IK_OPS_EARG;
  }
  if (!image_ok(px, w, h, bpp, &stride)) return IK_OPS_EARG;
  ik_geom_transform_in_place(px, w, h, stride, bpp, op);
  return IK_OPS_OK;
}

int ik_ops_crop(const uint8_t *src, int w, int h, int src_stride, int bpp,
                int x, int y, int cw, int ch, uint8_t *dst, int dst_stride) {
  if (!image_ok(src, w, h, bpp, &src_stride) || !dst) return IK_OPS_EARG;
  if (x < 0 || y < 0 || cw <= 0 || ch <= 0 || (int64_t)x + cw > w ||
      (int64_t)y + ch > h) {
    return IK_OPS_EARG;
  }
  if (dst_stride == 0) dst_stride = cw * bpp;
  if (dst_stride < cw * bpp) return IK_OPS_EARG;
  ik_geom_crop(src, src_stride, bpp, x, y, cw, ch, dst, dst_stride);
  return IK_OPS_OK;
}

/* ---- pixel formats ---- */

enum { IK_BLOCK = 256 }; /* pixels converted at a time, through the stack */

/* x / 255, rounded, for x up to 255 * 255. */
IK_INLINE uint8_t div255(uint32_t x) {
  x += 128;
  return (uint8_t)((x + (x >> 8)) >> 8);
}

/* Composites [n] RGBA pixels over an opaque colour, in place. */
static void flatten_rgba(uint8_t *p, int n, const uint8_t *bg) {
  for (int i = 0; i < n; ++i, p += 4) {
    const uint32_t a = p[3], na = 255 - a;
    p[0] = div255(p[0] * a + bg[0] * na);
    p[1] = div255(p[1] * a + bg[1] * na);
    p[2] = div255(p[2] * a + bg[2] * na);
    p[3] = 255;
  }
}

int ik_ops_convert(const uint8_t *src, int w, int h, int src_stride,
                   int src_format, uint8_t *dst, int dst_stride, int dst_format,
                   uint32_t background, int flags) {
  const int sb = ik_pf_bpp(src_format), db = ik_pf_bpp(dst_format);
  if (!sb || !db || !src || !dst || ik_check_dims(w, h, NULL, 0)) {
    return IK_OPS_EARG;
  }
  if (src_stride == 0) src_stride = w * sb;
  if (dst_stride == 0) dst_stride = w * db;
  if (src_stride < w * sb || dst_stride < w * db) return IK_OPS_EARG;

  /* Only a format with alpha has something to composite. */
  const int flatten = (flags & IK_CONVERT_FLATTEN) && ik_pf_has_alpha(src_format);
  const uint8_t bg[3] = {(uint8_t)(background >> 16), (uint8_t)(background >> 8),
                         (uint8_t)background};
  for (int y = 0; y < h; ++y) {
    const uint8_t *s = src + (ptrdiff_t)y * src_stride;
    uint8_t *d = dst + (ptrdiff_t)y * dst_stride;
    if (src_format == dst_format && !flatten) {
      memcpy(d, s, (size_t)w * (size_t)sb);
      continue;
    }
    uint8_t block[4 * IK_BLOCK];
    for (int x = 0; x < w; x += IK_BLOCK) {
      const int m = w - x < IK_BLOCK ? w - x : IK_BLOCK;
      ik_row_to_rgba(s + (size_t)x * sb, block, m, src_format);
      if (flatten) flatten_rgba(block, m, bg);
      ik_row_from_rgba(block, d + (size_t)x * db, m, dst_format);
    }
  }
  return IK_OPS_OK;
}

int ik_ops_desaturate(uint8_t *px, int w, int h, int stride, int pixel_format) {
  const int bpp = ik_pf_bpp(pixel_format);
  if (!bpp || !px || ik_check_dims(w, h, NULL, 0)) return IK_OPS_EARG;
  if (stride == 0) stride = w * bpp;
  if (stride < w * bpp) return IK_OPS_EARG;
  if (pixel_format == IK_PF_GRAY) return IK_OPS_OK;
  for (int y = 0; y < h; ++y) {
    uint8_t *p = px + (ptrdiff_t)y * stride;
    uint8_t block[4 * IK_BLOCK];
    for (int x = 0; x < w; x += IK_BLOCK) {
      const int m = w - x < IK_BLOCK ? w - x : IK_BLOCK;
      ik_row_to_rgba(p + (size_t)x * bpp, block, m, pixel_format);
      for (int i = 0; i < m; ++i) {
        uint8_t *q = block + i * 4;
        q[0] = q[1] = q[2] = ik_luma(q[0], q[1], q[2]);
      }
      ik_row_from_rgba(block, p + (size_t)x * bpp, m, pixel_format);
    }
  }
  return IK_OPS_OK;
}

int ik_ops_is_opaque(const uint8_t *px, int w, int h, int stride,
                     int pixel_format) {
  const int bpp = ik_pf_bpp(pixel_format);
  if (!bpp || !px || ik_check_dims(w, h, NULL, 0)) return IK_OPS_EARG;
  if (stride == 0) stride = w * bpp;
  if (stride < w * bpp) return IK_OPS_EARG;
  if (!ik_pf_has_alpha(pixel_format)) return 1;
  const int at =
      (pixel_format == IK_PF_RGBA || pixel_format == IK_PF_BGRA) ? 3 : 0;
  for (int y = 0; y < h; ++y) {
    const uint8_t *a = px + (ptrdiff_t)y * stride + at;
    uint8_t all = 255;
    for (int x = 0; x < w; ++x) all &= a[(size_t)x * 4];
    if (all != 255) return 0;
  }
  return 1;
}

/* ---- resize ---- */

/* The stb layout for a pixel format, or -1 when it is not supported. */
static int resize_layout(int pf, int weight_alpha) {
  switch (pf) {
    case IK_PF_GRAY: return STBIR_1CHANNEL;
    /* No channel is converted, so the order of three channels is irrelevant. */
    case IK_PF_RGB:
    case IK_PF_BGR: return STBIR_RGB;
    case IK_PF_RGBA: return weight_alpha ? STBIR_RGBA : STBIR_RGBA_NO_AW;
    case IK_PF_BGRA: return weight_alpha ? STBIR_BGRA : STBIR_BGRA_NO_AW;
    case IK_PF_ARGB: return weight_alpha ? STBIR_ARGB : STBIR_ARGB_NO_AW;
    case IK_PF_ABGR: return weight_alpha ? STBIR_ABGR : STBIR_ABGR_NO_AW;
    /* The fourth byte is padding: four independent channels. */
    case IK_PF_RGBX:
    case IK_PF_BGRX:
    case IK_PF_XBGR:
    case IK_PF_XRGB: return STBIR_4CHANNEL;
    default: return -1;
  }
}

static int resize_filter(int filter) {
  switch (filter) {
    case IK_FILTER_AUTO: return STBIR_FILTER_DEFAULT;
    case IK_FILTER_NEAREST: return STBIR_FILTER_POINT_SAMPLE;
    case IK_FILTER_BOX: return STBIR_FILTER_BOX;
    case IK_FILTER_BILINEAR: return STBIR_FILTER_TRIANGLE;
    case IK_FILTER_BICUBIC: return STBIR_FILTER_CATMULLROM;
    case IK_FILTER_MITCHELL: return STBIR_FILTER_MITCHELL;
    default: return -1;
  }
}

static int resize_pass(const uint8_t *src, int sw, int sh, int src_stride,
                       uint8_t *dst, int dw, int dh, int dst_stride,
                       int layout, stbir_datatype type, int stb_filter) {
  void *done = stbir_resize(src, sw, sh, src_stride, dst, dw, dh, dst_stride,
                            (stbir_pixel_layout)layout, type, STBIR_EDGE_CLAMP,
                            (stbir_filter)stb_filter);
  return done ? IK_OPS_OK : IK_OPS_ENOMEM;
}

int ik_ops_resize(const uint8_t *src, int sw, int sh, int src_stride,
                  uint8_t *dst, int dw, int dh, int dst_stride,
                  int pixel_format, int filter, int flags) {
  const int bpp = ik_pf_bpp(pixel_format);
  const int stb_filter = resize_filter(filter);
  if (resize_layout(pixel_format, 1) < 0 || stb_filter < 0) return IK_OPS_EARG;
  if (!image_ok(src, sw, sh, bpp, &src_stride)) return IK_OPS_EARG;
  if (!image_ok(dst, dw, dh, bpp, &dst_stride)) return IK_OPS_EARG;

  if (sw == dw && sh == dh) {
    const size_t row = (size_t)sw * (size_t)bpp;
    for (int y = 0; y < sh; ++y) {
      memcpy(dst + (ptrdiff_t)y * dst_stride, src + (ptrdiff_t)y * src_stride,
             row);
    }
    return IK_OPS_OK;
  }

  /* Weighting the colours by alpha takes about as long again as the resize
   * itself and changes nothing when every pixel is opaque. Looking first is
   * cheap, and stops at the first pixel that is not. */
  int weight_alpha = !(flags & IK_RESIZE_NO_ALPHA_WEIGHT);
  if (weight_alpha && ik_pf_has_alpha(pixel_format) &&
      ik_ops_is_opaque(src, sw, sh, src_stride, pixel_format) == 1) {
    weight_alpha = 0;
  }
  const int layout = resize_layout(pixel_format, weight_alpha);
  const stbir_datatype type =
      (flags & IK_RESIZE_SRGB) ? STBIR_TYPE_UINT8_SRGB : STBIR_TYPE_UINT8;

  /* AUTO, shrinking a side to a quarter or less: a wide filter over every
   * source pixel is slow, so the side is first averaged down by a whole
   * factor with the box filter, to no less than twice the target, and the
   * real filter does the rest. */
  if (filter == IK_FILTER_AUTO) {
    const int fx = sw / dw / 2, fy = sh / dh / 2;
    if (fx >= 2 || fy >= 2) {
      const int kx = fx < 2 ? 1 : fx, ky = fy < 2 ? 1 : fy;
      const int mw = (sw + kx - 1) / kx, mh = (sh + ky - 1) / ky;
      const int mid_stride = mw * bpp;
      uint8_t *mid = (uint8_t *)malloc((size_t)mid_stride * (size_t)mh);
      if (!mid) return IK_OPS_ENOMEM;
      int rc = resize_pass(src, sw, sh, src_stride, mid, mw, mh, mid_stride,
                           layout, type, STBIR_FILTER_BOX);
      if (rc == IK_OPS_OK) {
        rc = resize_pass(mid, mw, mh, mid_stride, dst, dw, dh, dst_stride,
                         layout, type, stb_filter);
      }
      free(mid);
      return rc;
    }
  }
  return resize_pass(src, sw, sh, src_stride, dst, dw, dh, dst_stride, layout,
                     type, stb_filter);
}
