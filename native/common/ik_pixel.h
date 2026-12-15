/*
 * Shared pixel helpers for the imagekit_ffi glue libraries.
 *
 * Pixel format ids match the Dart `PixelFormat` enum (and TurboJPEG TJPF_*):
 *   0 rgb, 1 bgr, 2 rgbx, 3 bgrx, 4 xbgr, 5 xrgb, 6 gray,
 *   7 rgba, 8 bgra, 9 abgr, 10 argb, 11 cmyk (unsupported here).
 *
 * Header-only: every function is static inline so each glue library gets its
 * own copy and no symbols are exported.
 */
#ifndef IK_PIXEL_H
#define IK_PIXEL_H

#include <stdint.h>
#include <stdio.h>
#include <string.h>

#ifndef IK_EXPORT
#if defined(_WIN32)
#define IK_EXPORT __declspec(dllexport)
#else
#define IK_EXPORT __attribute__((visibility("default")))
#endif
#endif

/* Upper bound on decoded pixels (width * height): 2^28 = 268 MP, i.e. 1 GiB
 * of RGBA. Rejects absurd headers before any allocation. */
#define IK_MAX_PIXELS ((uint64_t)1 << 28)

enum {
  IK_PF_RGB = 0,
  IK_PF_BGR = 1,
  IK_PF_RGBX = 2,
  IK_PF_BGRX = 3,
  IK_PF_XBGR = 4,
  IK_PF_XRGB = 5,
  IK_PF_GRAY = 6,
  IK_PF_RGBA = 7,
  IK_PF_BGRA = 8,
  IK_PF_ABGR = 9,
  IK_PF_ARGB = 10,
  IK_PF_CMYK = 11,
};

static inline void ik_set_err(char *err, int err_cap, const char *msg) {
  if (!err || err_cap <= 0) return;
  snprintf(err, (size_t)err_cap, "%s", msg ? msg : "");
}

/* Bytes per pixel, or 0 if the format is not supported by the RGBA helpers. */
static inline int ik_pf_bpp(int pf) {
  switch (pf) {
    case IK_PF_RGB:
    case IK_PF_BGR:
      return 3;
    case IK_PF_GRAY:
      return 1;
    case IK_PF_RGBX:
    case IK_PF_BGRX:
    case IK_PF_XBGR:
    case IK_PF_XRGB:
    case IK_PF_RGBA:
    case IK_PF_BGRA:
    case IK_PF_ABGR:
    case IK_PF_ARGB:
      return 4;
    default:
      return 0;
  }
}

/* Whether the format carries a real alpha channel. */
static inline int ik_pf_has_alpha(int pf) {
  return pf == IK_PF_RGBA || pf == IK_PF_BGRA || pf == IK_PF_ABGR ||
         pf == IK_PF_ARGB;
}

static inline uint8_t ik_luma(uint8_t r, uint8_t g, uint8_t b) {
  /* BT.601: 0.299 R + 0.587 G + 0.114 B */
  return (uint8_t)((77 * r + 150 * g + 29 * b + 128) >> 8);
}

/* Reads one pixel in format [pf] as RGBA. */
static inline void ik_read_px(const uint8_t *s, int pf, uint8_t *rgba) {
  switch (pf) {
    case IK_PF_RGB: rgba[0] = s[0]; rgba[1] = s[1]; rgba[2] = s[2]; rgba[3] = 255; break;
    case IK_PF_BGR: rgba[0] = s[2]; rgba[1] = s[1]; rgba[2] = s[0]; rgba[3] = 255; break;
    case IK_PF_RGBX: rgba[0] = s[0]; rgba[1] = s[1]; rgba[2] = s[2]; rgba[3] = 255; break;
    case IK_PF_BGRX: rgba[0] = s[2]; rgba[1] = s[1]; rgba[2] = s[0]; rgba[3] = 255; break;
    case IK_PF_XBGR: rgba[0] = s[3]; rgba[1] = s[2]; rgba[2] = s[1]; rgba[3] = 255; break;
    case IK_PF_XRGB: rgba[0] = s[1]; rgba[1] = s[2]; rgba[2] = s[3]; rgba[3] = 255; break;
    case IK_PF_GRAY: rgba[0] = rgba[1] = rgba[2] = s[0]; rgba[3] = 255; break;
    case IK_PF_RGBA: rgba[0] = s[0]; rgba[1] = s[1]; rgba[2] = s[2]; rgba[3] = s[3]; break;
    case IK_PF_BGRA: rgba[0] = s[2]; rgba[1] = s[1]; rgba[2] = s[0]; rgba[3] = s[3]; break;
    case IK_PF_ABGR: rgba[0] = s[3]; rgba[1] = s[2]; rgba[2] = s[1]; rgba[3] = s[0]; break;
    case IK_PF_ARGB: rgba[0] = s[1]; rgba[1] = s[2]; rgba[2] = s[3]; rgba[3] = s[0]; break;
    default: rgba[0] = rgba[1] = rgba[2] = 0; rgba[3] = 255; break;
  }
}

/* Writes one RGBA pixel in format [pf]. */
static inline void ik_write_px(uint8_t *d, int pf, const uint8_t *rgba) {
  const uint8_t r = rgba[0], g = rgba[1], b = rgba[2], a = rgba[3];
  switch (pf) {
    case IK_PF_RGB: d[0] = r; d[1] = g; d[2] = b; break;
    case IK_PF_BGR: d[0] = b; d[1] = g; d[2] = r; break;
    case IK_PF_RGBX: d[0] = r; d[1] = g; d[2] = b; d[3] = 255; break;
    case IK_PF_BGRX: d[0] = b; d[1] = g; d[2] = r; d[3] = 255; break;
    case IK_PF_XBGR: d[0] = 255; d[1] = b; d[2] = g; d[3] = r; break;
    case IK_PF_XRGB: d[0] = 255; d[1] = r; d[2] = g; d[3] = b; break;
    case IK_PF_GRAY: d[0] = ik_luma(r, g, b); break;
    case IK_PF_RGBA: d[0] = r; d[1] = g; d[2] = b; d[3] = a; break;
    case IK_PF_BGRA: d[0] = b; d[1] = g; d[2] = r; d[3] = a; break;
    case IK_PF_ABGR: d[0] = a; d[1] = b; d[2] = g; d[3] = r; break;
    case IK_PF_ARGB: d[0] = a; d[1] = r; d[2] = g; d[3] = b; break;
    default: break;
  }
}

/* Converts [n] RGBA pixels at [s] into format [pf] at [d], which must not
 * overlap [s] (see ik_row_rgba_in_place for that).
 *
 * One plain loop per format instead of a switch per pixel, so the compiler
 * can vectorise each. */
static inline void ik_row_from_rgba(const uint8_t *s, uint8_t *d, int n, int pf) {
  int i;
  switch (pf) {
    case IK_PF_RGBA:
      memcpy(d, s, (size_t)n * 4);
      break;
    case IK_PF_RGB:
      for (i = 0; i < n; ++i, s += 4, d += 3) {
        const uint8_t r = s[0], g = s[1], b = s[2];
        d[0] = r; d[1] = g; d[2] = b;
      }
      break;
    case IK_PF_BGR:
      for (i = 0; i < n; ++i, s += 4, d += 3) {
        const uint8_t r = s[0], g = s[1], b = s[2];
        d[0] = b; d[1] = g; d[2] = r;
      }
      break;
    case IK_PF_GRAY:
      for (i = 0; i < n; ++i, s += 4) d[i] = ik_luma(s[0], s[1], s[2]);
      break;
    case IK_PF_RGBX:
      for (i = 0; i < n; ++i, s += 4, d += 4) {
        const uint8_t r = s[0], g = s[1], b = s[2];
        d[0] = r; d[1] = g; d[2] = b; d[3] = 255;
      }
      break;
    case IK_PF_BGRX:
      for (i = 0; i < n; ++i, s += 4, d += 4) {
        const uint8_t r = s[0], g = s[1], b = s[2];
        d[0] = b; d[1] = g; d[2] = r; d[3] = 255;
      }
      break;
    case IK_PF_XBGR:
      for (i = 0; i < n; ++i, s += 4, d += 4) {
        const uint8_t r = s[0], g = s[1], b = s[2];
        d[0] = 255; d[1] = b; d[2] = g; d[3] = r;
      }
      break;
    case IK_PF_XRGB:
      for (i = 0; i < n; ++i, s += 4, d += 4) {
        const uint8_t r = s[0], g = s[1], b = s[2];
        d[0] = 255; d[1] = r; d[2] = g; d[3] = b;
      }
      break;
    case IK_PF_BGRA:
      for (i = 0; i < n; ++i, s += 4, d += 4) {
        const uint8_t r = s[0], g = s[1], b = s[2], a = s[3];
        d[0] = b; d[1] = g; d[2] = r; d[3] = a;
      }
      break;
    case IK_PF_ABGR:
      for (i = 0; i < n; ++i, s += 4, d += 4) {
        const uint8_t r = s[0], g = s[1], b = s[2], a = s[3];
        d[0] = a; d[1] = b; d[2] = g; d[3] = r;
      }
      break;
    case IK_PF_ARGB:
      for (i = 0; i < n; ++i, s += 4, d += 4) {
        const uint8_t r = s[0], g = s[1], b = s[2], a = s[3];
        d[0] = a; d[1] = r; d[2] = g; d[3] = b;
      }
      break;
    default:
      break;
  }
}

/* Converts [n] RGBA pixels at [p] into the 4-byte format [pf], in place.
 *
 * Works through a small local buffer, block by block: an in-place loop
 * leaves the bytes that keep their position alone, and those gaps stop the
 * compiler from vectorising it. Copying a block out first turns it into the
 * loop above, at no visible cost (the block stays in the L1 cache). */
static inline void ik_row_rgba_in_place(uint8_t *p, int n, int pf) {
  uint8_t block[4 * 256];
  if (pf == IK_PF_RGBA || ik_pf_bpp(pf) != 4) return;
  while (n > 0) {
    const int m = n < 256 ? n : 256;
    memcpy(block, p, (size_t)m * 4);
    ik_row_from_rgba(block, p, m, pf);
    p += (size_t)m * 4;
    n -= m;
  }
}

/* Converts [n] pixels of format [pf] at [s] into RGBA at [d], which must not
 * overlap [s]. Formats without alpha become opaque. */
static inline void ik_row_to_rgba(const uint8_t *s, uint8_t *d, int n, int pf) {
  int i;
  switch (pf) {
    case IK_PF_RGBA:
      memcpy(d, s, (size_t)n * 4);
      break;
    case IK_PF_RGB:
      for (i = 0; i < n; ++i, s += 3, d += 4) {
        d[0] = s[0]; d[1] = s[1]; d[2] = s[2]; d[3] = 255;
      }
      break;
    case IK_PF_BGR:
      for (i = 0; i < n; ++i, s += 3, d += 4) {
        d[0] = s[2]; d[1] = s[1]; d[2] = s[0]; d[3] = 255;
      }
      break;
    case IK_PF_GRAY:
      for (i = 0; i < n; ++i, d += 4) {
        d[0] = d[1] = d[2] = s[i]; d[3] = 255;
      }
      break;
    case IK_PF_RGBX:
      for (i = 0; i < n; ++i, s += 4, d += 4) {
        const uint8_t r = s[0], g = s[1], b = s[2];
        d[0] = r; d[1] = g; d[2] = b; d[3] = 255;
      }
      break;
    case IK_PF_BGRX:
      for (i = 0; i < n; ++i, s += 4, d += 4) {
        const uint8_t b = s[0], g = s[1], r = s[2];
        d[0] = r; d[1] = g; d[2] = b; d[3] = 255;
      }
      break;
    case IK_PF_XBGR:
      for (i = 0; i < n; ++i, s += 4, d += 4) {
        const uint8_t b = s[1], g = s[2], r = s[3];
        d[0] = r; d[1] = g; d[2] = b; d[3] = 255;
      }
      break;
    case IK_PF_XRGB:
      for (i = 0; i < n; ++i, s += 4, d += 4) {
        const uint8_t r = s[1], g = s[2], b = s[3];
        d[0] = r; d[1] = g; d[2] = b; d[3] = 255;
      }
      break;
    case IK_PF_BGRA:
      for (i = 0; i < n; ++i, s += 4, d += 4) {
        const uint8_t b = s[0], g = s[1], r = s[2], a = s[3];
        d[0] = r; d[1] = g; d[2] = b; d[3] = a;
      }
      break;
    case IK_PF_ABGR:
      for (i = 0; i < n; ++i, s += 4, d += 4) {
        const uint8_t a = s[0], b = s[1], g = s[2], r = s[3];
        d[0] = r; d[1] = g; d[2] = b; d[3] = a;
      }
      break;
    case IK_PF_ARGB:
      for (i = 0; i < n; ++i, s += 4, d += 4) {
        const uint8_t a = s[0], r = s[1], g = s[2], b = s[3];
        d[0] = r; d[1] = g; d[2] = b; d[3] = a;
      }
      break;
    default: /* same as ik_read_px: opaque black */
      for (i = 0; i < n; ++i, d += 4) {
        d[0] = d[1] = d[2] = 0; d[3] = 255;
      }
      break;
  }
}

/* Converts a tightly packed RGBA image into [pf] at [dst] with [dst_stride]
 * (0 = tight). Fast path when [pf] is RGBA and rows are tight. */
static inline void ik_rgba_to_pf(const uint8_t *rgba, int w, int h,
                                 uint8_t *dst, int dst_stride, int pf) {
  const int bpp = ik_pf_bpp(pf);
  if (dst_stride <= 0) dst_stride = w * bpp;
  if (pf == IK_PF_RGBA && dst_stride == w * 4) {
    memcpy(dst, rgba, (size_t)w * (size_t)h * 4);
    return;
  }
  for (int y = 0; y < h; ++y) {
    ik_row_from_rgba(rgba + (size_t)y * (size_t)w * 4,
                     dst + (size_t)y * (size_t)dst_stride, w, pf);
  }
}

/* Converts [src] in [pf] with [src_stride] (0 = tight) into tight RGBA. */
static inline void ik_pf_to_rgba(const uint8_t *src, int w, int h,
                                 int src_stride, int pf, uint8_t *rgba) {
  const int bpp = ik_pf_bpp(pf);
  if (src_stride <= 0) src_stride = w * bpp;
  if (pf == IK_PF_RGBA && src_stride == w * 4) {
    memcpy(rgba, src, (size_t)w * (size_t)h * 4);
    return;
  }
  for (int y = 0; y < h; ++y) {
    ik_row_to_rgba(src + (size_t)y * (size_t)src_stride,
                   rgba + (size_t)y * (size_t)w * 4, w, pf);
  }
}

/* Validates width/height for decode or encode. Returns 0 if OK. */
static inline int ik_check_dims(int w, int h, char *err, int err_cap) {
  if (w <= 0 || h <= 0) {
    ik_set_err(err, err_cap, "Invalid image dimensions");
    return -1;
  }
  if ((uint64_t)w * (uint64_t)h > IK_MAX_PIXELS) {
    ik_set_err(err, err_cap, "Image too large (more than 2^28 pixels)");
    return -1;
  }
  return 0;
}

#endif /* IK_PIXEL_H */
