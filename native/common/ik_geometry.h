/*
 * Rotate, flip and crop on raw pixels, shared by the glue libraries that
 * need them: ops (which exports them to Dart), PNG and WebP (whose
 * `transform` decodes, calls these and encodes again).
 *
 * Header-only, like ik_pixel.h: every function is static inline, so each
 * library gets its own copy and nothing is exported.
 *
 * Nothing is checked here. The caller guarantees: [bpp] (bytes per pixel) is
 * 1, 3 or 4, the sizes are positive, every stride is at least a row long,
 * and source and destination do not overlap. Bytes between the end of a row
 * and the next row are never read and never written.
 */
#ifndef IK_GEOMETRY_H
#define IK_GEOMETRY_H

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#if defined(_MSC_VER)
#define IK_INLINE static __forceinline
#else
#define IK_INLINE static inline __attribute__((always_inline))
#endif

/* Transforms. The ids match the Dart `TransformOp` enum (and TJXOP_*).
 * ROT90 is clockwise. */
enum {
  IK_OP_NONE = 0,
  IK_OP_HFLIP = 1,
  IK_OP_VFLIP = 2,
  IK_OP_TRANSPOSE = 3,
  IK_OP_TRANSVERSE = 4,
  IK_OP_ROT90 = 5,
  IK_OP_ROT180 = 6,
  IK_OP_ROT270 = 7,
};

/* Whether [op] turns a w x h image into an h x w one. */
static inline int ik_geom_swaps_sides(int op) {
  return op == IK_OP_TRANSPOSE || op == IK_OP_TRANSVERSE ||
         op == IK_OP_ROT90 || op == IK_OP_ROT270;
}

/* ---- whole pixels, with a bpp the compiler knows ---- */

IK_INLINE void ik_geom__copy_px(uint8_t *d, const uint8_t *s, const int bpp) {
  memcpy(d, s, (size_t)bpp);
}

/* dst = src with the pixel order reversed; the two rows must not overlap. */
IK_INLINE void ik_geom__reverse_row(uint8_t *d, const uint8_t *s, int w, const int bpp) {
  for (int x = 0; x < w; ++x) {
    ik_geom__copy_px(d + (size_t)x * bpp, s + (size_t)(w - 1 - x) * bpp, bpp);
  }
}

/* Reverses the pixel order of a row in place. */
IK_INLINE void ik_geom__reverse_row_in_place(uint8_t *p, int w, const int bpp) {
  uint8_t t[4];
  for (int x = 0; x < w / 2; ++x) {
    uint8_t *a = p + (size_t)x * bpp, *b = p + (size_t)(w - 1 - x) * bpp;
    ik_geom__copy_px(t, a, bpp);
    ik_geom__copy_px(a, b, bpp);
    ik_geom__copy_px(b, t, bpp);
  }
}

/* a = reversed b and b = reversed a, for two rows that do not overlap. */
IK_INLINE void ik_geom__swap_rows_reversed(uint8_t *a, uint8_t *b, int w, const int bpp) {
  uint8_t t[4];
  for (int x = 0; x < w; ++x) {
    uint8_t *p = a + (size_t)x * bpp, *r = b + (size_t)(w - 1 - x) * bpp;
    ik_geom__copy_px(t, p, bpp);
    ik_geom__copy_px(p, r, bpp);
    ik_geom__copy_px(r, t, bpp);
  }
}

static void ik_geom__swap_rows(uint8_t *a, uint8_t *b, size_t n) {
  uint8_t t[1024];
  while (n > 0) {
    const size_t m = n < sizeof t ? n : sizeof t;
    memcpy(t, a, m);
    memcpy(a, b, m);
    memcpy(b, t, m);
    a += m;
    b += m;
    n -= m;
  }
}

/*
 * The four transforms that swap width and height, as one loop:
 *
 *   dst[dy][dx] = *(src0 + dx * row_step + dy * col_step)
 *
 * where [dst] is [nw] x [nh]. Walking down a source column touches a new
 * cache line for every pixel, and when the row stride is a multiple of the
 * page size (a 4096-pixel-wide RGBA image) those lines also fight for the
 * same cache set: a plain row-by-row loop over a 16 MP image then runs 5
 * times slower than it should. So the image is done in square tiles small
 * enough for both the source and the destination part to stay in the L1
 * cache: 64 bytes of a row, one cache line.
 */
IK_INLINE void ik_geom__transpose_tiled(const uint8_t *src0, ptrdiff_t row_step,
                               ptrdiff_t col_step, uint8_t *dst, int nw, int nh,
                               ptrdiff_t dst_stride, const int bpp) {
  const int tile = 64 / bpp;
  const int bands = (nh + tile - 1) / tile;
  for (int band = 0; band < bands; ++band) {
    /* With a negative column step, start from the last band: the source is
     * then read at rising addresses, which the prefetcher follows better. */
    const int ty = (col_step < 0 ? bands - 1 - band : band) * tile;
    const int ye = nh - ty < tile ? nh : ty + tile;
    for (int tx = 0; tx < nw; tx += tile) {
      const int xe = nw - tx < tile ? nw : tx + tile;
      for (int dy = ty; dy < ye; ++dy) {
        uint8_t *o = dst + dy * dst_stride;
        const uint8_t *c = src0 + dy * col_step;
        for (int dx = tx; dx < xe; ++dx) {
          ik_geom__copy_px(o + (ptrdiff_t)dx * bpp, c + dx * row_step, bpp);
        }
      }
    }
  }
}

IK_INLINE void ik_geom__transform_bpp(const uint8_t *src, int w, int h, ptrdiff_t ss,
                             int op, uint8_t *dst, ptrdiff_t ds, const int bpp) {
  const size_t row = (size_t)w * (size_t)bpp;
  const uint8_t *last_row = src + (ptrdiff_t)(h - 1) * ss;
  const ptrdiff_t last_col = (ptrdiff_t)(w - 1) * bpp;
  switch (op) {
    case IK_OP_NONE:
      for (int y = 0; y < h; ++y) memcpy(dst + y * ds, src + y * ss, row);
      break;
    case IK_OP_VFLIP:
      for (int y = 0; y < h; ++y) memcpy(dst + y * ds, last_row - y * ss, row);
      break;
    case IK_OP_HFLIP:
      for (int y = 0; y < h; ++y) ik_geom__reverse_row(dst + y * ds, src + y * ss, w, bpp);
      break;
    case IK_OP_ROT180:
      for (int y = 0; y < h; ++y) {
        ik_geom__reverse_row(dst + y * ds, last_row - y * ss, w, bpp);
      }
      break;
    case IK_OP_TRANSPOSE: /* dst[dy][dx] = src[dx][dy] */
      ik_geom__transpose_tiled(src, ss, bpp, dst, h, w, ds, bpp);
      break;
    case IK_OP_ROT90: /* dst[dy][dx] = src[h-1-dx][dy] */
      ik_geom__transpose_tiled(last_row, -ss, bpp, dst, h, w, ds, bpp);
      break;
    case IK_OP_ROT270: /* dst[dy][dx] = src[dx][w-1-dy] */
      ik_geom__transpose_tiled(src + last_col, ss, -bpp, dst, h, w, ds, bpp);
      break;
    case IK_OP_TRANSVERSE: /* dst[dy][dx] = src[h-1-dx][w-1-dy] */
      ik_geom__transpose_tiled(last_row + last_col, -ss, -bpp, dst, h, w, ds, bpp);
      break;
    default:
      break;
  }
}

IK_INLINE void ik_geom__in_place_bpp(uint8_t *px, int w, int h, ptrdiff_t stride, int op,
                            const int bpp) {
  const size_t row = (size_t)w * (size_t)bpp;
  switch (op) {
    case IK_OP_HFLIP:
      for (int y = 0; y < h; ++y) ik_geom__reverse_row_in_place(px + y * stride, w, bpp);
      break;
    case IK_OP_VFLIP:
      for (int y = 0; y < h / 2; ++y) {
        ik_geom__swap_rows(px + y * stride, px + (ptrdiff_t)(h - 1 - y) * stride, row);
      }
      break;
    case IK_OP_ROT180:
      for (int y = 0; y < h / 2; ++y) {
        ik_geom__swap_rows_reversed(px + y * stride,
                           px + (ptrdiff_t)(h - 1 - y) * stride, w, bpp);
      }
      if (h & 1) ik_geom__reverse_row_in_place(px + (ptrdiff_t)(h / 2) * stride, w, bpp);
      break;
    default:
      break;
  }
}

/* Writes [src] transformed by [op] into [dst]. [dst] is [w] x [h] pixels, or
 * [h] x [w] when ik_geom_swaps_sides(op). An unknown [op] writes nothing. */
static inline void ik_geom_transform(const uint8_t *src, int w, int h,
                                     ptrdiff_t src_stride, int bpp, int op,
                                     uint8_t *dst, ptrdiff_t dst_stride) {
  /* One copy of the loops per pixel size, each with a constant bpp. */
  switch (bpp) {
    case 1: ik_geom__transform_bpp(src, w, h, src_stride, op, dst, dst_stride, 1); break;
    case 3: ik_geom__transform_bpp(src, w, h, src_stride, op, dst, dst_stride, 3); break;
    default: ik_geom__transform_bpp(src, w, h, src_stride, op, dst, dst_stride, 4); break;
  }
}

/* Transforms [px] in place. Only for the transforms that keep the size:
 * HFLIP, VFLIP and ROT180 (NONE does nothing). */
static inline void ik_geom_transform_in_place(uint8_t *px, int w, int h,
                                              ptrdiff_t stride, int bpp,
                                              int op) {
  switch (bpp) {
    case 1: ik_geom__in_place_bpp(px, w, h, stride, op, 1); break;
    case 3: ik_geom__in_place_bpp(px, w, h, stride, op, 3); break;
    default: ik_geom__in_place_bpp(px, w, h, stride, op, 4); break;
  }
}

/* Copies the [cw] x [ch] rectangle at ([x], [y]) of [src] into [dst]. */
static inline void ik_geom_crop(const uint8_t *src, ptrdiff_t src_stride,
                                int bpp, int x, int y, int cw, int ch,
                                uint8_t *dst, ptrdiff_t dst_stride) {
  const size_t row = (size_t)cw * (size_t)bpp;
  const uint8_t *s = src + (ptrdiff_t)y * src_stride + (ptrdiff_t)x * bpp;
  for (int r = 0; r < ch; ++r) {
    memcpy(dst + (ptrdiff_t)r * dst_stride, s + (ptrdiff_t)r * src_stride, row);
  }
}

#endif /* IK_GEOMETRY_H */
