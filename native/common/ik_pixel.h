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
    const uint8_t *s = rgba + (size_t)y * (size_t)w * 4;
    uint8_t *d = dst + (size_t)y * (size_t)dst_stride;
    for (int x = 0; x < w; ++x) ik_write_px(d + (size_t)x * bpp, pf, s + (size_t)x * 4);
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
    const uint8_t *s = src + (size_t)y * (size_t)src_stride;
    uint8_t *d = rgba + (size_t)y * (size_t)w * 4;
    for (int x = 0; x < w; ++x) ik_read_px(s + (size_t)x * bpp, pf, d + (size_t)x * 4);
  }
}

/* Validates width/height for decode or encode. Returns 0 if OK. */
static inline int ik_check_dims(int w, int h, char *err, int err_cap) {
  if (w <= 0 || h <= 0) {
    ik_set_err(err, err_cap, "Invalid image dimensions");
    return -1;
  }
  if ((uint64_t)w * (uint64_t)h > IK_MAX_PIXELS) {
    ik_set_err(err, err_cap, "Image too large");
    return -1;
  }
  return 0;
}

#endif /* IK_PIXEL_H */
