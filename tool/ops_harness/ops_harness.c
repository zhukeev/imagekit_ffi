/*
 * Checks native/ops against plain per-pixel reference loops, and times it.
 * Built and run by run.sh, with AddressSanitizer and UBSan for the checks.
 *
 *   ops_harness          correctness: exits 1 on the first mismatch
 *   ops_harness bench    timings on a 12 MP image
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "ops/ik_ops.h"

static int failures = 0;

#define CHECK(cond, ...)                 \
  do {                                   \
    if (!(cond)) {                       \
      printf("FAIL: " __VA_ARGS__);      \
      printf("\n");                      \
      if (++failures > 20) exit(1);      \
    }                                    \
  } while (0)

static uint32_t rng_state = 0x9E3779B9u;
static uint8_t rnd(void) {
  rng_state ^= rng_state << 13;
  rng_state ^= rng_state >> 17;
  rng_state ^= rng_state << 5;
  return (uint8_t)(rng_state >> 11);
}

/* An image with [pad] bytes after every row, all filled with random bytes. */
static uint8_t *make(int w, int h, int bpp, int pad, int *stride) {
  *stride = w * bpp + pad;
  const size_t n = (size_t)*stride * (size_t)h;
  uint8_t *p = malloc(n);
  for (size_t i = 0; i < n; ++i) p[i] = rnd();
  return p;
}

/* Where source pixel (x, y) lands; mirrors transformRgba in Dart. */
static void map(int op, int w, int h, int x, int y, int *dx, int *dy) {
  switch (op) {
    case IK_OP_HFLIP: *dx = w - 1 - x; *dy = y; break;
    case IK_OP_VFLIP: *dx = x; *dy = h - 1 - y; break;
    case IK_OP_ROT180: *dx = w - 1 - x; *dy = h - 1 - y; break;
    case IK_OP_TRANSPOSE: *dx = y; *dy = x; break;
    case IK_OP_ROT90: *dx = h - 1 - y; *dy = x; break;
    case IK_OP_ROT270: *dx = y; *dy = w - 1 - x; break;
    case IK_OP_TRANSVERSE: *dx = h - 1 - y; *dy = w - 1 - x; break;
    default: *dx = x; *dy = y; break;
  }
}

static int swaps(int op) {
  return op == IK_OP_TRANSPOSE || op == IK_OP_TRANSVERSE ||
         op == IK_OP_ROT90 || op == IK_OP_ROT270;
}

static void check_transform(int w, int h, int bpp, int spad, int dpad, int op) {
  int ss, ds;
  uint8_t *src = make(w, h, bpp, spad, &ss);
  const int nw = swaps(op) ? h : w, nh = swaps(op) ? w : h;
  uint8_t *dst = make(nw, nh, bpp, dpad, &ds);
  const size_t dn = (size_t)ds * (size_t)nh;
  uint8_t *before = malloc(dn);
  memcpy(before, dst, dn);

  const int rc = ik_ops_transform(src, w, h, spad ? ss : 0, bpp, op, dst,
                                  dpad ? ds : 0);
  CHECK(rc == 0, "transform rc=%d op=%d %dx%d bpp=%d", rc, op, w, h, bpp);
  for (int y = 0; y < h; ++y) {
    for (int x = 0; x < w; ++x) {
      int dx, dy;
      map(op, w, h, x, y, &dx, &dy);
      CHECK(!memcmp(dst + (size_t)dy * ds + (size_t)dx * bpp,
                    src + (size_t)y * ss + (size_t)x * bpp, (size_t)bpp),
            "transform op=%d %dx%d bpp=%d pads=%d,%d at (%d,%d)", op, w, h,
            bpp, spad, dpad, x, y);
    }
  }
  /* Row padding of the destination is left alone. */
  for (int y = 0; y < nh; ++y) {
    CHECK(!memcmp(dst + (size_t)y * ds + (size_t)nw * bpp,
                  before + (size_t)y * ds + (size_t)nw * bpp, (size_t)dpad),
          "transform wrote row padding: op=%d %dx%d bpp=%d", op, w, h, bpp);
  }

  if (!swaps(op)) {
    /* The in-place version gives the same pixels. */
    uint8_t *copy = malloc((size_t)ss * (size_t)h);
    memcpy(copy, src, (size_t)ss * (size_t)h);
    const int rc2 = ik_ops_transform_in_place(copy, w, h, spad ? ss : 0, bpp, op);
    CHECK(rc2 == 0, "in place rc=%d op=%d", rc2, op);
    for (int y = 0; y < h; ++y) {
      CHECK(!memcmp(copy + (size_t)y * ss, dst + (size_t)y * ds,
                    (size_t)w * (size_t)bpp),
            "in place op=%d %dx%d bpp=%d row %d", op, w, h, bpp, y);
      CHECK(!memcmp(copy + (size_t)y * ss + (size_t)w * bpp,
                    src + (size_t)y * ss + (size_t)w * bpp, (size_t)spad),
            "in place wrote row padding: op=%d %dx%d bpp=%d", op, w, h, bpp);
    }
    free(copy);
  } else {
    uint8_t one[4] = {0};
    CHECK(ik_ops_transform_in_place(one, 1, 1, 0, bpp, op) == IK_OPS_EARG,
          "in place accepted op=%d", op);
  }
  free(before);
  free(dst);
  free(src);
}

static void check_crop(int w, int h, int bpp, int pad) {
  int ss;
  uint8_t *src = make(w, h, bpp, pad, &ss);
  const int rects[][4] = {
      {0, 0, w, h}, {0, 0, 1, 1}, {w - 1, h - 1, 1, 1},
      {w / 3, h / 3, w - w / 3, h - h / 3}, {0, h / 2, w, h - h / 2}};
  for (size_t i = 0; i < sizeof rects / sizeof rects[0]; ++i) {
    const int x = rects[i][0], y = rects[i][1], cw = rects[i][2], ch = rects[i][3];
    int ds;
    uint8_t *dst = make(cw, ch, bpp, pad, &ds);
    const int rc = ik_ops_crop(src, w, h, pad ? ss : 0, bpp, x, y, cw, ch, dst,
                               pad ? ds : 0);
    CHECK(rc == 0, "crop rc=%d", rc);
    for (int r = 0; r < ch; ++r) {
      CHECK(!memcmp(dst + (size_t)r * ds,
                    src + (size_t)(y + r) * ss + (size_t)x * bpp,
                    (size_t)cw * (size_t)bpp),
            "crop %dx%d bpp=%d rect %d,%d %dx%d row %d", w, h, bpp, x, y, cw, ch, r);
    }
    free(dst);
  }
  uint8_t out[64];
  CHECK(ik_ops_crop(src, w, h, pad ? ss : 0, bpp, 0, 0, w + 1, 1, out, 0) ==
            IK_OPS_EARG, "crop past the right edge accepted");
  CHECK(ik_ops_crop(src, w, h, pad ? ss : 0, bpp, 0, 1, 1, h, out, 0) ==
            IK_OPS_EARG, "crop past the bottom edge accepted");
  CHECK(ik_ops_crop(src, w, h, pad ? ss : 0, bpp, -1, 0, 1, 1, out, 0) ==
            IK_OPS_EARG, "crop at a negative x accepted");
  CHECK(ik_ops_crop(src, w, h, pad ? ss : 0, bpp, 0, 0, 0, 1, out, 0) ==
            IK_OPS_EARG, "empty crop accepted");
  CHECK(ik_ops_crop(src, w, h, pad ? ss : 0, bpp, 0x7FFFFFFF, 0, 2, 1, out, 0) ==
            IK_OPS_EARG, "crop with an overflowing x accepted");
  free(src);
}

static const int formats[] = {IK_PF_GRAY, IK_PF_RGB, IK_PF_RGBA, IK_PF_BGRA,
                              IK_PF_ARGB, IK_PF_RGBX};
static const int filters[] = {IK_FILTER_AUTO,     IK_FILTER_NEAREST,
                              IK_FILTER_BOX,      IK_FILTER_BILINEAR,
                              IK_FILTER_BICUBIC,  IK_FILTER_MITCHELL};

static void check_resize(int sw, int sh, int dw, int dh) {
  for (size_t f = 0; f < sizeof formats / sizeof formats[0]; ++f) {
    const int pf = formats[f], bpp = ik_pf_bpp(pf);
    for (size_t k = 0; k < sizeof filters / sizeof filters[0]; ++k) {
      for (int flags = 0; flags < 8; ++flags) {
        /* A flat colour stays that colour, and row padding is untouched. */
        const int pad = 5;
        const int ss = sw * bpp + pad, ds = dw * bpp + pad;
        uint8_t *src = malloc((size_t)ss * (size_t)sh);
        uint8_t *dst = malloc((size_t)ds * (size_t)dh);
        /* flags bit 2 here: a translucent colour. An opaque picture is
         * resized without alpha weights, a translucent one with them. */
        const uint8_t colour[4] = {200, 31, 7, (flags & 4) ? 128 : 255};
        for (int y = 0; y < sh; ++y) {
          for (int x = 0; x < sw; ++x) {
            memcpy(src + (size_t)y * ss + (size_t)x * bpp, colour, (size_t)bpp);
          }
          memset(src + (size_t)y * ss + (size_t)sw * bpp, 0xEE, pad);
        }
        memset(dst, 0x5A, (size_t)ds * (size_t)dh);
        const int rc = ik_ops_resize(src, sw, sh, ss, dst, dw, dh, ds, pf,
                                     filters[k], flags & 3);
        CHECK(rc == 0, "resize rc=%d pf=%d filter=%d", rc, pf, filters[k]);
        for (int y = 0; y < dh; ++y) {
          for (int x = 0; x < dw; ++x) {
            CHECK(!memcmp(dst + (size_t)y * ds + (size_t)x * bpp, colour,
                          (size_t)bpp),
                  "resize changed a flat colour: %dx%d -> %dx%d pf=%d "
                  "filter=%d flags=%d at (%d,%d)",
                  sw, sh, dw, dh, pf, filters[k], flags, x, y);
          }
          for (int i = 0; i < pad; ++i) {
            CHECK(dst[(size_t)y * ds + (size_t)dw * bpp + i] == 0x5A,
                  "resize wrote row padding: pf=%d filter=%d", pf, filters[k]);
          }
        }
        free(dst);
        free(src);
      }
    }
  }
}

static void check_resize_identity(void) {
  int ss, ds;
  uint8_t *src = make(37, 23, 4, 3, &ss);
  uint8_t *dst = make(37, 23, 4, 0, &ds);
  for (size_t k = 0; k < sizeof filters / sizeof filters[0]; ++k) {
    CHECK(ik_ops_resize(src, 37, 23, ss, dst, 37, 23, 0, IK_PF_RGBA, filters[k],
                        0) == 0, "identity resize failed");
    for (int y = 0; y < 23; ++y) {
      CHECK(!memcmp(dst + (size_t)y * ds, src + (size_t)y * ss, 37 * 4),
            "identity resize changed pixels, filter=%d", filters[k]);
    }
  }
  free(dst);
  free(src);
}

/* AUTO shrinks a side to a quarter or less in two passes. On a smooth
 * picture that has to give nearly what one Mitchell pass gives. */
static void check_resize_two_passes(int sw, int sh, int dw, int dh) {
  const int pfs[] = {IK_PF_GRAY, IK_PF_RGB, IK_PF_RGBA};
  for (size_t f = 0; f < 3; ++f) {
    const int pf = pfs[f], bpp = ik_pf_bpp(pf);
    const int pad = 3, ss = sw * bpp + pad, ds = dw * bpp + pad;
    uint8_t *src = malloc((size_t)ss * (size_t)sh);
    uint8_t *one = malloc((size_t)ds * (size_t)dh);
    uint8_t *two = malloc((size_t)ds * (size_t)dh);
    for (int y = 0; y < sh; ++y) {
      for (int x = 0; x < sw; ++x) {
        uint8_t *p = src + (size_t)y * ss + (size_t)x * bpp;
        for (int c = 0; c < bpp; ++c) {
          /* Ramps and a slow wave; the fourth channel, alpha, from 55 up. */
          const int v = c == 0   ? x * 255 / (sw > 1 ? sw - 1 : 1)
                        : c == 1 ? y * 255 / (sh > 1 ? sh - 1 : 1)
                        : c == 2 ? (x * 3 + y * 5) / 8 % 256
                                 : 55 + (x + y) * 200 / (sw + sh);
          p[c] = (uint8_t)v;
        }
      }
      memset(src + (size_t)y * ss + (size_t)sw * bpp, 0xEE, pad);
    }
    memset(one, 0x5A, (size_t)ds * (size_t)dh);
    memset(two, 0x5A, (size_t)ds * (size_t)dh);
    CHECK(ik_ops_resize(src, sw, sh, ss, one, dw, dh, ds, pf, IK_FILTER_MITCHELL,
                        0) == 0, "one pass failed");
    CHECK(ik_ops_resize(src, sw, sh, ss, two, dw, dh, ds, pf, IK_FILTER_AUTO,
                        0) == 0, "two passes failed");
    double error = 0;
    int worst = 0;
    for (int y = 0; y < dh; ++y) {
      for (int i = 0; i < dw * bpp; ++i) {
        const int d = abs(one[(size_t)y * ds + i] - two[(size_t)y * ds + i]);
        error += d * d;
        if (d > worst) worst = d;
      }
      for (int i = 0; i < pad; ++i) {
        CHECK(two[(size_t)y * ds + (size_t)dw * bpp + i] == 0x5A,
              "two passes wrote row padding, pf=%d", pf);
      }
    }
    error /= (double)dw * dh * bpp;
    /* 2.0 is a PSNR of 45 dB. The blue ramp wraps around, a hard edge that
     * the two filters round differently: hence the looser worst case. */
    CHECK(error <= 2.0 && worst <= 40,
          "two passes are far from one: %dx%d -> %dx%d pf=%d mse=%.2f worst=%d",
          sw, sh, dw, dh, pf, error, worst);
    free(two);
    free(one);
    free(src);
  }
}

/* An opaque picture is resized without alpha weights. That must be what the
 * flag gives, leave every pixel opaque, and be within one level of what the
 * weights give. */
static void check_resize_opaque(int filter) {
  enum { W = 64, H = 48, DW = 20, DH = 15 };
  int ss;
  uint8_t *src = make(W, H, 4, 0, &ss);
  uint8_t plain[DW * DH * 4], flagged[DW * DH * 4], weighted[DW * DH * 4];
  for (int i = 0; i < W * H; ++i) src[i * 4 + 3] = 255;
  CHECK(ik_ops_resize(src, W, H, 0, plain, DW, DH, 0, IK_PF_RGBA, filter, 0) == 0,
        "opaque resize failed");
  CHECK(ik_ops_resize(src, W, H, 0, flagged, DW, DH, 0, IK_PF_RGBA, filter,
                      IK_RESIZE_NO_ALPHA_WEIGHT) == 0, "flagged resize failed");
  CHECK(!memcmp(plain, flagged, sizeof plain),
        "an opaque picture is not resized as with the flag, filter=%d", filter);
  for (int i = 0; i < DW * DH; ++i) {
    CHECK(plain[i * 4 + 3] == 255, "opaque came out as alpha %d, filter=%d",
          plain[i * 4 + 3], filter);
  }
  /* One translucent pixel in the last corner brings the weights back; away
   * from that corner the picture is the same one. */
  src[(W * H - 1) * 4 + 3] = 254;
  CHECK(ik_ops_resize(src, W, H, 0, weighted, DW, DH, 0, IK_PF_RGBA, filter,
                      0) == 0, "weighted resize failed");
  for (int y = 0; y < DH - 4; ++y) {
    for (int i = 0; i < (DW - 4) * 4; ++i) {
      const int d = abs(plain[y * DW * 4 + i] - weighted[y * DW * 4 + i]);
      CHECK(d <= 1, "weights change an opaque picture by %d, filter=%d", d,
            filter);
    }
  }
  free(src);
}

/* A transparent pixel's colour must not leak into its opaque neighbours. */
static void check_resize_alpha(void) {
  enum { W = 64, H = 64 };
  uint8_t *src = malloc(W * H * 4), dst[16 * 16 * 4];
  for (int i = 0; i < W * H; ++i) {
    const int left = (i % W) < W / 2;
    const uint8_t px[4] = {left ? 255 : 255, left ? 0 : 255, left ? 0 : 255,
                           left ? 0 : 255}; /* clear red | opaque white */
    memcpy(src + i * 4, px, 4);
  }
  CHECK(ik_ops_resize(src, W, H, 0, dst, 16, 16, 0, IK_PF_RGBA, IK_FILTER_AUTO,
                      0) == 0, "alpha resize failed");
  for (int i = 0; i < 16 * 16; ++i) {
    const uint8_t *p = dst + i * 4;
    if (p[3] == 0) continue;
    CHECK(p[1] >= 250 && p[2] >= 250,
          "transparent red bled into pixel %d: %d,%d,%d,%d", i, p[0], p[1],
          p[2], p[3]);
  }
  free(src);
}

/* The same with clear pixels only in the last rows of a picture whose rows
 * are far apart: the look for transparency must walk the rows by the stride,
 * or it stops before it reaches them. */
static void check_resize_alpha_padded(int filter) {
  enum { W = 64, H = 64, STRIDE = W * 8 };
  uint8_t *src = malloc((size_t)STRIDE * H), dst[16 * 16 * 4];
  memset(src, 0xFF, (size_t)STRIDE * H); /* opaque white, padding included */
  for (int y = H * 3 / 4; y < H; ++y) {
    for (int x = 0; x < W; ++x) {
      const uint8_t clear_red[4] = {255, 0, 0, 0};
      memcpy(src + (size_t)y * STRIDE + (size_t)x * 4, clear_red, 4);
    }
  }
  CHECK(ik_ops_resize(src, W, H, STRIDE, dst, 16, 16, 0, IK_PF_RGBA, filter,
                      0) == 0, "padded alpha resize failed");
  for (int i = 0; i < 16 * 16; ++i) {
    const uint8_t *p = dst + i * 4;
    if (p[3] == 0) continue;
    CHECK(p[1] >= 250 && p[2] >= 250,
          "transparent red bled into pixel %d: %d,%d,%d,%d, filter=%d", i, p[0],
          p[1], p[2], p[3], filter);
  }
  free(src);
}

static const int all_formats[] = {IK_PF_RGB,  IK_PF_BGR,  IK_PF_RGBX, IK_PF_BGRX,
                                  IK_PF_XBGR, IK_PF_XRGB, IK_PF_GRAY, IK_PF_RGBA,
                                  IK_PF_BGRA, IK_PF_ABGR, IK_PF_ARGB};
enum { FORMATS = sizeof all_formats / sizeof all_formats[0] };

static uint8_t over(uint8_t c, uint8_t a, uint8_t bg) {
  return (uint8_t)((c * a + bg * (255 - a) + 127) / 255);
}

/* Every pair of formats, with and without flattening, against ik_read_px
 * and ik_write_px one pixel at a time. */
static void check_convert(int w, int h, int pad) {
  const uint32_t background = 0x20C0F0;
  for (int a = 0; a < FORMATS; ++a) {
    for (int b = 0; b < FORMATS; ++b) {
      for (int flatten = 0; flatten < 2; ++flatten) {
        const int spf = all_formats[a], dpf = all_formats[b];
        const int sb = ik_pf_bpp(spf), db = ik_pf_bpp(dpf);
        int ss, ds;
        uint8_t *src = make(w, h, sb, pad, &ss);
        uint8_t *dst = make(w, h, db, pad, &ds);
        uint8_t *before = malloc((size_t)ds * (size_t)h);
        memcpy(before, dst, (size_t)ds * (size_t)h);
        const int rc = ik_ops_convert(src, w, h, pad ? ss : 0, spf, dst,
                                      pad ? ds : 0, dpf, background,
                                      flatten ? IK_CONVERT_FLATTEN : 0);
        CHECK(rc == 0, "convert rc=%d %d -> %d", rc, spf, dpf);
        for (int y = 0; y < h; ++y) {
          for (int x = 0; x < w; ++x) {
            uint8_t px[4], want[4] = {0}, got[4] = {0};
            ik_read_px(src + (size_t)y * ss + (size_t)x * sb, spf, px);
            if (flatten && ik_pf_has_alpha(spf)) {
              px[0] = over(px[0], px[3], 0x20);
              px[1] = over(px[1], px[3], 0xC0);
              px[2] = over(px[2], px[3], 0xF0);
              px[3] = 255;
            }
            ik_write_px(want, dpf, px);
            if (spf == dpf && !(flatten && ik_pf_has_alpha(spf))) {
              /* The same format is a plain copy, padding byte included. */
              memcpy(want, src + (size_t)y * ss + (size_t)x * sb, (size_t)sb);
            }
            memcpy(got, dst + (size_t)y * ds + (size_t)x * db, (size_t)db);
            CHECK(!memcmp(want, got, 4),
                  "convert %d -> %d flatten=%d %dx%d at (%d,%d): want "
                  "%d,%d,%d,%d got %d,%d,%d,%d",
                  spf, dpf, flatten, w, h, x, y, want[0], want[1], want[2],
                  want[3], got[0], got[1], got[2], got[3]);
          }
          CHECK(!memcmp(dst + (size_t)y * ds + (size_t)w * db,
                        before + (size_t)y * ds + (size_t)w * db, (size_t)pad),
                "convert wrote row padding: %d -> %d", spf, dpf);
        }
        free(before);
        free(dst);
        free(src);
      }
    }
  }
}

static void check_desaturate(int w, int h, int pad) {
  for (int a = 0; a < FORMATS; ++a) {
    const int pf = all_formats[a], bpp = ik_pf_bpp(pf);
    int stride;
    uint8_t *px = make(w, h, bpp, pad, &stride);
    uint8_t *before = malloc((size_t)stride * (size_t)h);
    memcpy(before, px, (size_t)stride * (size_t)h);
    CHECK(ik_ops_desaturate(px, w, h, pad ? stride : 0, pf) == 0,
          "desaturate failed for %d", pf);
    for (int y = 0; y < h; ++y) {
      for (int x = 0; x < w; ++x) {
        uint8_t in[4], out[4];
        ik_read_px(before + (size_t)y * stride + (size_t)x * bpp, pf, in);
        ik_read_px(px + (size_t)y * stride + (size_t)x * bpp, pf, out);
        const uint8_t luma = ik_luma(in[0], in[1], in[2]);
        CHECK(out[0] == luma && out[1] == luma && out[2] == luma &&
                  out[3] == in[3],
              "desaturate format %d at (%d,%d)", pf, x, y);
      }
      CHECK(!memcmp(px + (size_t)y * stride + (size_t)w * bpp,
                    before + (size_t)y * stride + (size_t)w * bpp, (size_t)pad),
            "desaturate wrote row padding: format %d", pf);
    }
    free(before);
    free(px);
  }
}

static void check_is_opaque(int w, int h, int pad) {
  for (int a = 0; a < FORMATS; ++a) {
    const int pf = all_formats[a], bpp = ik_pf_bpp(pf);
    int stride;
    uint8_t *px = make(w, h, bpp, pad, &stride);
    const int s = pad ? stride : 0;
    if (!ik_pf_has_alpha(pf)) {
      CHECK(ik_ops_is_opaque(px, w, h, s, pf) == 1, "format %d has no alpha", pf);
      free(px);
      continue;
    }
    const int at = (pf == IK_PF_RGBA || pf == IK_PF_BGRA) ? 3 : 0;
    for (int y = 0; y < h; ++y) {
      for (int x = 0; x < w; ++x) px[(size_t)y * stride + (size_t)x * 4 + at] = 255;
    }
    CHECK(ik_ops_is_opaque(px, w, h, s, pf) == 1, "opaque image, format %d", pf);
    /* One transparent pixel anywhere is found: first, last, middle. */
    const int spots[][2] = {{0, 0}, {w - 1, h - 1}, {w / 2, h / 2}};
    for (int i = 0; i < 3; ++i) {
      uint8_t *alpha =
          px + (size_t)spots[i][1] * stride + (size_t)spots[i][0] * 4 + at;
      *alpha = 254;
      CHECK(ik_ops_is_opaque(px, w, h, s, pf) == 0,
            "missed a transparent pixel, format %d", pf);
      *alpha = 255;
    }
    free(px);
  }
}

/* ---- EXIF orientation ---- */

/* A growing byte string. */
typedef struct {
  uint8_t b[512];
  size_t n;
} bytes;

static void put(bytes *o, const void *p, size_t n) {
  memcpy(o->b + o->n, p, n);
  o->n += n;
}

static void put16(bytes *o, unsigned v, int big) {
  const uint8_t b[2] = {(uint8_t)(big ? v >> 8 : v), (uint8_t)(big ? v : v >> 8)};
  put(o, b, 2);
}

static void put32(bytes *o, unsigned v, int big) {
  const uint8_t le[4] = {(uint8_t)v, (uint8_t)(v >> 8), (uint8_t)(v >> 16),
                         (uint8_t)(v >> 24)};
  const uint8_t be[4] = {le[3], le[2], le[1], le[0]};
  put(o, big ? be : le, 4);
}

/* A TIFF structure: one directory with a width entry and the orientation. */
static bytes exif_block(unsigned orientation, int big, unsigned type) {
  bytes o = {{0}, 0};
  put(&o, big ? "MM" : "II", 2);
  put16(&o, 42, big);
  put32(&o, 8, big);
  put16(&o, 2, big);
  put16(&o, 0x0100, big); /* ImageWidth, SHORT, 1, 64 */
  put16(&o, 3, big);
  put32(&o, 1, big);
  put16(&o, 64, big);
  put16(&o, 0, big);
  put16(&o, 0x0112, big); /* Orientation */
  put16(&o, type, big);
  put32(&o, 1, big);
  if (type == 4) {
    put32(&o, orientation, big);
  } else {
    put16(&o, orientation, big);
    put16(&o, 0, big);
  }
  put32(&o, 0, big); /* no next directory */
  return o;
}

/* The skeleton of a file of [kind] (0 JPEG, 1 PNG, 2 WebP) around [exif]. */
static bytes file_with(int kind, const bytes *exif) {
  bytes o = {{0}, 0};
  if (kind == 0) {
    put(&o, "\xFF\xD8", 2);
    put(&o, "\xFF\xE0\x00\x10JFIF\0\x01\x01\0\0\x01\0\x01\0\0", 18);
    put(&o, "\xFF\xFF\xFF\xE1", 4); /* two fill bytes, then APP1 */
    put16(&o, (unsigned)(exif->n + 8), 1);
    put(&o, "Exif\0\0", 6);
    put(&o, exif->b, exif->n);
    put(&o, "\xFF\xDA\x00\x02\xFF\xD9", 6);
  } else if (kind == 1) {
    put(&o, "\x89PNG\r\n\x1a\n", 8);
    put32(&o, 13, 1);
    put(&o, "IHDR\0\0\0\1\0\0\0\1\x08\0\0\0\0", 17);
    put32(&o, 0, 1); /* the checksums are not looked at */
    put32(&o, (unsigned)exif->n, 1);
    put(&o, "eXIf", 4);
    put(&o, exif->b, exif->n);
    put32(&o, 0, 1);
    put32(&o, 0, 1);
    put(&o, "IEND", 4);
    put32(&o, 0, 1);
  } else {
    put(&o, "RIFF\0\0\0\0WEBP", 12);
    put(&o, "VP8X", 4);
    put32(&o, 10, 0);
    put(&o, "\x08\0\0\0\0\0\0\0\0\0", 10);
    put(&o, "ODD!", 4); /* a chunk of odd length, with its padding byte */
    put32(&o, 3, 0);
    put(&o, "abc\0", 4);
    put(&o, "EXIF", 4);
    put32(&o, (unsigned)exif->n, 0);
    put(&o, exif->b, exif->n);
    const unsigned riff = (unsigned)(o.n - 8);
    o.b[4] = (uint8_t)riff;
    o.b[5] = (uint8_t)(riff >> 8);
  }
  return o;
}

/* The parser on a copy of exactly [n] bytes, so that a read past the end
 * lands outside the allocation. */
static int orientation_of(const uint8_t *data, size_t n) {
  uint8_t *copy = malloc(n ? n : 1);
  memcpy(copy, data, n);
  const int got = ik_ops_exif_orientation(copy, (int)n);
  free(copy);
  return got;
}

static void check_orientation(void) {
  static const char *const kinds[] = {"jpeg", "png", "webp"};
  for (int kind = 0; kind < 3; ++kind) {
    for (int big = 0; big <= 1; ++big) {
      for (unsigned type = 3; type <= 4; ++type) {
        for (unsigned v = 0; v <= 9; ++v) {
          const bytes exif = exif_block(v, big, type);
          const bytes file = file_with(kind, &exif);
          const int want = v >= 1 && v <= 8 ? (int)v : 1;
          const int got = orientation_of(file.b, file.n);
          CHECK(got == want, "%s orientation %u (big=%d type=%u) read as %d",
                kinds[kind], v, big, type, got);
        }
      }
    }
    /* Every beginning of a file: upright until the tag is all there. */
    const bytes exif = exif_block(6, 1, 3);
    const bytes file = file_with(kind, &exif);
    int seen = 0;
    for (size_t n = 0; n <= file.n; ++n) {
      const int got = orientation_of(file.b, n);
      CHECK(got == 1 || got == 6, "%s cut at %zu read as %d", kinds[kind], n, got);
      CHECK(!(seen && got == 1), "%s cut at %zu lost the tag", kinds[kind], n);
      if (got == 6) seen = 1;
    }
    CHECK(seen, "%s: the tag was never found", kinds[kind]);
    /* Damaged files: one to three bytes replaced, some also cut short. The
     * answer may be anything from 1 to 8; reads must stay inside. */
    for (int round = 0; round < 4000; ++round) {
      bytes bad = file;
      const int changes = 1 + rnd() % 3;
      for (int c = 0; c < changes; ++c) {
        const size_t at = ((size_t)rnd() << 8 | rnd()) % bad.n;
        bad.b[at] = (round & 1) ? rnd() : (uint8_t)(rnd() & 1 ? 0xFF : 0x00);
      }
      if (round % 5 == 0) bad.n = 12 + ((size_t)rnd() << 8 | rnd()) % (bad.n - 12);
      const int got = orientation_of(bad.b, bad.n);
      CHECK(got >= 1 && got <= 8, "%s damaged file read as %d", kinds[kind], got);
    }
  }
  /* A directory that claims more entries than there are bytes, an offset
   * past the end, a wrong count, a wrong type, another format. */
  bytes exif = exif_block(6, 0, 3);
  exif.b[8] = 0xFF;
  exif.b[9] = 0xFF;
  bytes file = file_with(0, &exif);
  CHECK(orientation_of(file.b, file.n) == 6, "a long entry count hides the tag");
  exif = exif_block(6, 0, 3);
  exif.b[4] = 0xF0;
  exif.b[7] = 0xFF;
  file = file_with(1, &exif);
  CHECK(orientation_of(file.b, file.n) == 1, "directory offset past the end");
  exif = exif_block(6, 0, 3);
  exif.n = 9; /* the directory starts at the last byte */
  file = file_with(2, &exif);
  CHECK(orientation_of(file.b, file.n) == 1, "directory cut after one byte");
  exif = exif_block(6, 0, 3);
  exif.b[26] = 2; /* count 2 */
  file = file_with(0, &exif);
  CHECK(orientation_of(file.b, file.n) == 1, "a count of two is not a tag");
  exif = exif_block(6, 0, 3);
  exif.b[24] = 2; /* ASCII */
  file = file_with(0, &exif);
  CHECK(orientation_of(file.b, file.n) == 1, "an ASCII orientation");
  /* A block behind the start of the image data, or behind the end marker,
   * is not looked for, even where the bytes between read as a length. */
  exif = exif_block(6, 1, 3);
  for (int end = 0; end <= 1; ++end) {
    bytes late = {{0}, 0};
    put(&late, end ? "\xFF\xD8\xFF\xD9\x00\x02" : "\xFF\xD8\xFF\xDA\x00\x02", 6);
    put(&late, "\xFF\xE1", 2);
    put16(&late, (unsigned)(exif.n + 8), 1);
    put(&late, "Exif\0\0", 6);
    put(&late, exif.b, exif.n);
    put(&late, "\xFF\xD9", 2);
    CHECK(orientation_of(late.b, late.n) == 1, "a block after the image %s",
          end ? "ended" : "data began");
  }
  CHECK(ik_ops_exif_orientation(NULL, 100) == 1, "null data");
  CHECK(ik_ops_exif_orientation(file.b, 0) == 1, "no bytes");
  CHECK(ik_ops_exif_orientation(file.b, -5) == 1, "negative length");
  const uint8_t other[16] = "GIF89a";
  CHECK(ik_ops_exif_orientation(other, 16) == 1, "another format");
}

static void check_arguments(void) {
  uint8_t a[64] = {0}, b[64] = {0};
  CHECK(ik_ops_transform(NULL, 2, 2, 0, 4, IK_OP_HFLIP, b, 0) == IK_OPS_EARG, "null src");
  CHECK(ik_ops_transform(a, 2, 2, 0, 4, IK_OP_HFLIP, NULL, 0) == IK_OPS_EARG, "null dst");
  CHECK(ik_ops_transform(a, 0, 2, 0, 4, IK_OP_HFLIP, b, 0) == IK_OPS_EARG, "zero width");
  CHECK(ik_ops_transform(a, 2, -1, 0, 4, IK_OP_HFLIP, b, 0) == IK_OPS_EARG, "negative height");
  CHECK(ik_ops_transform(a, 2, 2, 0, 2, IK_OP_HFLIP, b, 0) == IK_OPS_EARG, "bpp 2");
  CHECK(ik_ops_transform(a, 2, 2, 7, 4, IK_OP_HFLIP, b, 0) == IK_OPS_EARG, "short src stride");
  CHECK(ik_ops_transform(a, 2, 3, 0, 4, IK_OP_ROT90, b, 8) == IK_OPS_EARG, "short dst stride");
  CHECK(ik_ops_transform(a, 2, 2, 0, 4, 8, b, 0) == IK_OPS_EARG, "op 8");
  CHECK(ik_ops_transform(a, 2, 2, 0, 4, -1, b, 0) == IK_OPS_EARG, "op -1");
  CHECK(ik_ops_transform(a, 65536, 65536, 0, 4, IK_OP_NONE, b, 0) == IK_OPS_EARG, "too large");
  CHECK(ik_ops_resize(a, 2, 2, 0, b, 0, 2, 0, IK_PF_RGBA, 0, 0) == IK_OPS_EARG, "zero dst width");
  CHECK(ik_ops_resize(a, 2, 2, 0, b, 2, 2, 0, IK_PF_CMYK, 0, 0) == IK_OPS_EARG, "cmyk");
  CHECK(ik_ops_resize(a, 2, 2, 0, b, 2, 2, 0, IK_PF_RGBA, 99, 0) == IK_OPS_EARG, "filter 99");
  CHECK(ik_ops_resize(a, 2, 2, 0, b, 65536, 65536, 0, IK_PF_RGBA, 0, 0) == IK_OPS_EARG, "dst too large");
  CHECK(ik_ops_convert(a, 2, 2, 0, IK_PF_CMYK, b, 0, IK_PF_RGBA, 0, 0) == IK_OPS_EARG, "convert from cmyk");
  CHECK(ik_ops_convert(a, 2, 2, 0, IK_PF_RGBA, b, 0, 12, 0, 0) == IK_OPS_EARG, "convert to format 12");
  CHECK(ik_ops_convert(a, 2, 2, 7, IK_PF_RGBA, b, 0, IK_PF_RGB, 0, 0) == IK_OPS_EARG, "convert short src stride");
  CHECK(ik_ops_convert(a, 2, 2, 0, IK_PF_RGBA, b, 5, IK_PF_RGB, 0, 0) == IK_OPS_EARG, "convert short dst stride");
  CHECK(ik_ops_desaturate(a, 2, 2, 0, IK_PF_CMYK) == IK_OPS_EARG, "desaturate cmyk");
  CHECK(ik_ops_is_opaque(NULL, 2, 2, 0, IK_PF_RGBA) == IK_OPS_EARG, "is_opaque null");
}

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (double)t.tv_sec + (double)t.tv_nsec * 1e-9;
}

static int cmp_double(const void *a, const void *b) {
  const double x = *(const double *)a, y = *(const double *)b;
  return x < y ? -1 : x > y;
}

#define TIME(label, body)                                \
  do {                                                   \
    double t[15];                                        \
    for (int i = 0; i < 15; ++i) {                       \
      const double s = now();                            \
      body;                                              \
      t[i] = now() - s;                                  \
    }                                                    \
    qsort(t, 15, sizeof t[0], cmp_double);               \
    printf("%-34s %8.2f ms\n", label, t[7] * 1e3);       \
  } while (0)

static void bench(int w, int h) {
  int ss, ds;
  printf("%dx%d (%.1f MP), median of 15\n", w, h, w * (double)h / 1e6);
  for (int bpp = 4; bpp >= 3; --bpp) {
    uint8_t *src = make(w, h, bpp, 0, &ss);
    uint8_t *dst = make(w, h, bpp, 0, &ds);
    const int pf = bpp == 4 ? IK_PF_RGBA : IK_PF_RGB;
    char label[64];
    printf("-- %d bytes per pixel\n", bpp);
    TIME("copy (op none)", ik_ops_transform(src, w, h, 0, bpp, IK_OP_NONE, dst, 0));
    TIME("rot90", ik_ops_transform(src, w, h, 0, bpp, IK_OP_ROT90, dst, 0));
    TIME("rot270", ik_ops_transform(src, w, h, 0, bpp, IK_OP_ROT270, dst, 0));
    TIME("transpose", ik_ops_transform(src, w, h, 0, bpp, IK_OP_TRANSPOSE, dst, 0));
    TIME("hflip", ik_ops_transform(src, w, h, 0, bpp, IK_OP_HFLIP, dst, 0));
    TIME("rot180", ik_ops_transform(src, w, h, 0, bpp, IK_OP_ROT180, dst, 0));
    TIME("hflip in place", ik_ops_transform_in_place(src, w, h, 0, bpp, IK_OP_HFLIP));
    TIME("vflip in place", ik_ops_transform_in_place(src, w, h, 0, bpp, IK_OP_VFLIP));
    TIME("rot180 in place", ik_ops_transform_in_place(src, w, h, 0, bpp, IK_OP_ROT180));
    const int sizes[] = {2048, 1024, 512, 128};
    for (size_t i = 0; i < sizeof sizes / sizeof sizes[0]; ++i) {
      const int dw = sizes[i], dh = (int)((int64_t)h * dw / w);
      snprintf(label, sizeof label, "resize to %dx%d", dw, dh);
      TIME(label, ik_ops_resize(src, w, h, 0, dst, dw, dh, 0, pf, IK_FILTER_AUTO, 0));
      if (bpp == 4) {
        snprintf(label, sizeof label, "resize to %dx%d, no alpha weight", dw, dh);
        TIME(label, ik_ops_resize(src, w, h, 0, dst, dw, dh, 0, pf, IK_FILTER_AUTO,
                                  IK_RESIZE_NO_ALPHA_WEIGHT));
      }
    }
    snprintf(label, sizeof label, "resize to 512, bilinear");
    TIME(label, ik_ops_resize(src, w, h, 0, dst, 512, (int)((int64_t)h * 512 / w), 0,
                              pf, IK_FILTER_BILINEAR, IK_RESIZE_NO_ALPHA_WEIGHT));
    snprintf(label, sizeof label, "resize to 512, box");
    TIME(label, ik_ops_resize(src, w, h, 0, dst, 512, (int)((int64_t)h * 512 / w), 0,
                              pf, IK_FILTER_BOX, IK_RESIZE_NO_ALPHA_WEIGHT));
    snprintf(label, sizeof label, "resize to 512, nearest");
    TIME(label, ik_ops_resize(src, w, h, 0, dst, 512, (int)((int64_t)h * 512 / w), 0,
                              pf, IK_FILTER_NEAREST, IK_RESIZE_NO_ALPHA_WEIGHT));
    free(dst);
    free(src);
  }
}

int main(int argc, char **argv) {
  if (argc > 1 && !strcmp(argv[1], "bench")) {
    bench(argc > 3 ? atoi(argv[2]) : 4000, argc > 3 ? atoi(argv[3]) : 3000);
    return 0;
  }
  const int sizes[][2] = {{1, 1},   {1, 7},   {7, 1},    {2, 2},   {3, 5},
                          {64, 48}, {65, 63}, {257, 131}, {16, 300}, {300, 16}};
  const int bpps[] = {1, 3, 4};
  for (size_t s = 0; s < sizeof sizes / sizeof sizes[0]; ++s) {
    for (size_t b = 0; b < 3; ++b) {
      for (int op = IK_OP_NONE; op <= IK_OP_ROT270; ++op) {
        check_transform(sizes[s][0], sizes[s][1], bpps[b], 0, 0, op);
        check_transform(sizes[s][0], sizes[s][1], bpps[b], 5, 0, op);
        check_transform(sizes[s][0], sizes[s][1], bpps[b], 0, 7, op);
        check_transform(sizes[s][0], sizes[s][1], bpps[b], 3, 9, op);
      }
      check_crop(sizes[s][0], sizes[s][1], bpps[b], 0);
      check_crop(sizes[s][0], sizes[s][1], bpps[b], 6);
    }
  }
  const int resizes[][4] = {{64, 48, 16, 12}, {16, 12, 64, 48}, {1, 1, 100, 100},
                            {4000, 1, 1, 1},  {7, 300, 300, 7}, {33, 17, 32, 17},
                            {100, 100, 99, 101}, {257, 131, 31, 17},
                            {640, 480, 64, 48}, {1000, 30, 50, 29},
                            {30, 1000, 29, 50}, {129, 65, 1, 1}};
  for (size_t r = 0; r < sizeof resizes / sizeof resizes[0]; ++r) {
    check_resize(resizes[r][0], resizes[r][1], resizes[r][2], resizes[r][3]);
  }
  /* Whole factors of 2, 3 and 5, a factor that leaves a remainder, and one
   * side only. */
  const int two_passes[][4] = {{640, 480, 160, 120}, {640, 480, 100, 75},
                               {641, 479, 64, 48},   {1001, 333, 77, 31},
                               {1200, 90, 100, 80},  {90, 1200, 80, 100}};
  for (size_t r = 0; r < sizeof two_passes / sizeof two_passes[0]; ++r) {
    check_resize_two_passes(two_passes[r][0], two_passes[r][1], two_passes[r][2],
                            two_passes[r][3]);
  }
  for (size_t k = 0; k < sizeof filters / sizeof filters[0]; ++k) {
    check_resize_opaque(filters[k]);
  }
  check_resize_identity();
  check_resize_alpha();
  check_resize_alpha_padded(IK_FILTER_AUTO);
  check_resize_alpha_padded(IK_FILTER_MITCHELL);
  check_resize_alpha_padded(IK_FILTER_BILINEAR);
  const int shapes[][2] = {{1, 1}, {3, 5}, {255, 2}, {256, 2}, {257, 3}, {600, 2}};
  for (size_t i = 0; i < sizeof shapes / sizeof shapes[0]; ++i) {
    for (int pad = 0; pad <= 5; pad += 5) {
      check_convert(shapes[i][0], shapes[i][1], pad);
      check_desaturate(shapes[i][0], shapes[i][1], pad);
      check_is_opaque(shapes[i][0], shapes[i][1], pad);
    }
  }
  check_orientation();
  check_arguments();
  if (failures) {
    printf("%d failure(s)\n", failures);
    return 1;
  }
  printf("ops harness: all checks passed\n");
  return 0;
}
