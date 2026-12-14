/* BMP codec for imagekit_ffi. Self-contained: no third-party library. */
#include "ik_bmp.h"

#include <stdlib.h>
#include <string.h>

enum {
  BI_RGB = 0,
  BI_RLE8 = 1,
  BI_RLE4 = 2,
  BI_BITFIELDS = 3,
  BI_ALPHABITFIELDS = 6,
};

static uint16_t rd16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static uint32_t rd32(const uint8_t *p) {
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
         ((uint32_t)p[3] << 24);
}
static void wr16(uint8_t *p, uint16_t v) {
  p[0] = (uint8_t)v;
  p[1] = (uint8_t)(v >> 8);
}
static void wr32(uint8_t *p, uint32_t v) {
  p[0] = (uint8_t)v;
  p[1] = (uint8_t)(v >> 8);
  p[2] = (uint8_t)(v >> 16);
  p[3] = (uint8_t)(v >> 24);
}

/* One channel described by a bit mask. */
typedef struct {
  uint32_t mask;
  int shift;
  uint32_t max; /* (1 << bits) - 1 */
} chan_t;

static chan_t chan_of(uint32_t mask) {
  chan_t c = {mask, 0, 0};
  if (!mask) return c;
  while (!((mask >> c.shift) & 1u)) c.shift++;
  uint32_t m = mask >> c.shift;
  int bits = 0;
  while (m & 1u) {
    bits++;
    m >>= 1;
  }
  c.max = bits >= 32 ? 0xFFFFFFFFu : ((1u << bits) - 1u);
  return c;
}

static uint8_t chan_get(const chan_t *c, uint32_t px, uint8_t if_absent) {
  if (!c->mask) return if_absent;
  uint32_t v = (px & c->mask) >> c->shift;
  if (c->max == 255) return (uint8_t)v;
  return (uint8_t)(((uint64_t)v * 255u + c->max / 2) / c->max);
}

typedef struct {
  int width, height; /* height > 0 */
  int top_down;
  int bpp;
  uint32_t compression;
  uint32_t pixel_offset;
  uint32_t masks[4]; /* r, g, b, a */
  int palette_count;
  int palette_entry; /* 3 (core header) or 4 bytes */
  const uint8_t *palette;
} bmp_info;

static int parse(const uint8_t *d, int len, bmp_info *bi, char *err, int cap) {
  memset(bi, 0, sizeof(*bi));
  if (!d || len < 26) {
    ik_set_err(err, cap, "BMP too small");
    return -1;
  }
  if (d[0] != 'B' || d[1] != 'M') {
    ik_set_err(err, cap, "Not a BMP (missing 'BM' signature)");
    return -2;
  }
  bi->pixel_offset = rd32(d + 10);
  const uint32_t hsize = rd32(d + 14);
  const uint8_t *h = d + 14;
  if (hsize != 12 && hsize < 40) {
    ik_set_err(err, cap, "Unsupported BMP header size");
    return -3;
  }
  if ((uint64_t)14 + hsize > (uint64_t)len) {
    ik_set_err(err, cap, "BMP header truncated");
    return -3;
  }

  int32_t w, hh;
  uint16_t planes;
  if (hsize == 12) { /* BITMAPCOREHEADER (OS/2 1.x) */
    w = rd16(h + 4);
    hh = (int16_t)rd16(h + 6);
    planes = rd16(h + 8);
    bi->bpp = rd16(h + 10);
    bi->compression = BI_RGB;
    bi->palette_entry = 3;
  } else {
    w = (int32_t)rd32(h + 4);
    hh = (int32_t)rd32(h + 8);
    planes = rd16(h + 12);
    bi->bpp = rd16(h + 14);
    bi->compression = rd32(h + 16);
    bi->palette_entry = 4;
  }
  if (planes != 1) {
    ik_set_err(err, cap, "Invalid BMP planes");
    return -4;
  }
  if (hh == INT32_MIN) {
    ik_set_err(err, cap, "Invalid BMP height");
    return -4;
  }
  bi->top_down = hh < 0;
  bi->width = w;
  bi->height = hh < 0 ? -hh : hh;
  if (ik_check_dims(bi->width, bi->height, err, cap)) return -5;

  switch (bi->bpp) {
    case 1: case 2: case 4: case 8: case 16: case 24: case 32: break;
    default:
      ik_set_err(err, cap, "Unsupported BMP bit depth");
      return -6;
  }
  switch (bi->compression) {
    case BI_RGB: break;
    case BI_RLE8:
      if (bi->bpp != 8) goto bad_comp;
      break;
    case BI_RLE4:
      if (bi->bpp != 4) goto bad_comp;
      break;
    case BI_BITFIELDS:
    case BI_ALPHABITFIELDS:
      if (bi->bpp != 16 && bi->bpp != 32) goto bad_comp;
      break;
    default:
    bad_comp:
      ik_set_err(err, cap, "Unsupported BMP compression");
      return -7;
  }

  /* Channel masks. */
  uint32_t after_header = 14 + hsize;
  if (bi->compression == BI_BITFIELDS || bi->compression == BI_ALPHABITFIELDS) {
    const int n = bi->compression == BI_ALPHABITFIELDS ? 4 : 3;
    const uint8_t *m;
    if (hsize >= 52) {
      m = h + 40; /* V2+ headers carry the masks inside the header */
    } else {
      if ((uint64_t)after_header + 4u * n > (uint64_t)len) {
        ik_set_err(err, cap, "BMP masks truncated");
        return -8;
      }
      m = d + after_header;
      after_header += 4u * n;
    }
    for (int i = 0; i < n; i++) bi->masks[i] = rd32(m + 4 * i);
    if (n == 3 && hsize >= 56) bi->masks[3] = rd32(h + 52);
  } else if (bi->bpp == 16) {
    bi->masks[0] = 0x7C00; bi->masks[1] = 0x03E0; bi->masks[2] = 0x001F;
  } else if (bi->bpp == 32) {
    bi->masks[0] = 0x00FF0000; bi->masks[1] = 0x0000FF00; bi->masks[2] = 0x000000FF;
    /* BI_RGB has no alpha by spec, but many writers store it there. Decode
     * reads it and falls back to opaque if every alpha byte is zero. */
    bi->masks[3] = 0xFF000000;
  }

  /* Palette. */
  if (bi->bpp <= 8) {
    uint32_t count = hsize >= 40 ? rd32(h + 32) : 0;
    if (count == 0 || count > (1u << bi->bpp)) count = 1u << bi->bpp;
    const uint64_t avail = bi->pixel_offset > after_header
                               ? (uint64_t)(bi->pixel_offset - after_header)
                               : 0;
    const uint64_t fits = avail / (uint64_t)bi->palette_entry;
    if (count > fits) count = (uint32_t)fits;
    if ((uint64_t)after_header + (uint64_t)count * bi->palette_entry > (uint64_t)len) {
      ik_set_err(err, cap, "BMP palette truncated");
      return -8;
    }
    if (count == 0) {
      ik_set_err(err, cap, "BMP palette missing");
      return -8;
    }
    bi->palette = d + after_header;
    bi->palette_count = (int)count;
  }

  if (bi->pixel_offset >= (uint32_t)len) {
    ik_set_err(err, cap, "BMP pixel data missing");
    return -9;
  }
  if (bi->compression == BI_RGB || bi->compression == BI_BITFIELDS ||
      bi->compression == BI_ALPHABITFIELDS) {
    const uint64_t row = (((uint64_t)bi->width * bi->bpp + 31) / 32) * 4;
    if ((uint64_t)bi->pixel_offset + row * (uint64_t)bi->height > (uint64_t)len) {
      ik_set_err(err, cap, "BMP data truncated");
      return -9;
    }
  }
  return 0;
}

static void palette_rgba(const bmp_info *bi, int idx, uint8_t *px) {
  if (idx >= bi->palette_count) idx = 0;
  const uint8_t *e = bi->palette + (size_t)idx * bi->palette_entry;
  px[0] = e[2];
  px[1] = e[1];
  px[2] = e[0];
  px[3] = 255;
}

/* RLE4/RLE8 → one palette index per pixel (bottom-up file rows → top-down). */
static int unpack_rle(const uint8_t *d, int len, const bmp_info *bi,
                      uint8_t *idx, char *err, int cap) {
  const int w = bi->width, h = bi->height;
  const uint8_t *p = d + bi->pixel_offset;
  const uint8_t *end = d + len;
  int x = 0, y = 0; /* y counts file rows (bottom-up unless top_down) */
  const int rle4 = bi->compression == BI_RLE4;
#define PUT(v)                                                           \
  do {                                                                   \
    if (x < w && y < h) {                                                \
      const int row = bi->top_down ? y : h - 1 - y;                      \
      idx[(size_t)row * w + x] = (uint8_t)(v);                           \
    }                                                                    \
    x++;                                                                 \
  } while (0)
  while (p + 1 < end && y < h) {
    const uint8_t n = p[0], v = p[1];
    p += 2;
    if (n > 0) { /* encoded run */
      for (int i = 0; i < n; i++) PUT(rle4 ? ((i & 1) ? (v & 0x0F) : (v >> 4)) : v);
      continue;
    }
    switch (v) {
      case 0: x = 0; y++; break;          /* end of line */
      case 1: return 0;                   /* end of bitmap */
      case 2:                             /* delta */
        if (p + 1 >= end) goto trunc;
        x += p[0];
        y += p[1];
        p += 2;
        break;
      default: { /* absolute run of v pixels, padded to 16 bits */
        const int bytes = rle4 ? (v + 1) / 2 : v;
        if (p + bytes > end) goto trunc;
        for (int i = 0; i < v; i++) PUT(rle4 ? ((i & 1) ? (p[i / 2] & 0x0F) : (p[i / 2] >> 4)) : p[i]);
        p += bytes + (bytes & 1);
      }
    }
  }
#undef PUT
  return 0; /* missing end-of-bitmap marker: keep what we have */
trunc:
  ik_set_err(err, cap, "BMP RLE data truncated");
  return -10;
}

/* Decodes into tight RGBA. */
static int decode_rgba(const uint8_t *d, int len, const bmp_info *bi,
                       uint8_t *rgba, char *err, int cap) {
  const int w = bi->width, h = bi->height;

  if (bi->compression == BI_RLE4 || bi->compression == BI_RLE8) {
    uint8_t *idx = (uint8_t *)calloc((size_t)w * h, 1);
    if (!idx) {
      ik_set_err(err, cap, "Out of memory");
      return -11;
    }
    int rc = unpack_rle(d, len, bi, idx, err, cap);
    if (rc == 0) {
      for (size_t i = 0; i < (size_t)w * h; i++) palette_rgba(bi, idx[i], rgba + i * 4);
    }
    free(idx);
    return rc;
  }

  const size_t row_bytes = (((size_t)w * bi->bpp + 31) / 32) * 4;
  const uint8_t *base = d + bi->pixel_offset;
  chan_t c[4];
  for (int i = 0; i < 4; i++) c[i] = chan_of(bi->masks[i]);
  int any_alpha = 0;

  for (int y = 0; y < h; y++) {
    const uint8_t *s = base + (size_t)(bi->top_down ? y : h - 1 - y) * row_bytes;
    uint8_t *o = rgba + (size_t)y * w * 4;
    for (int x = 0; x < w; x++, o += 4) {
      switch (bi->bpp) {
        case 1: palette_rgba(bi, (s[x >> 3] >> (7 - (x & 7))) & 1, o); break;
        case 2: palette_rgba(bi, (s[x >> 2] >> (6 - 2 * (x & 3))) & 3, o); break;
        case 4: palette_rgba(bi, (s[x >> 1] >> ((x & 1) ? 0 : 4)) & 15, o); break;
        case 8: palette_rgba(bi, s[x], o); break;
        case 24:
          o[0] = s[x * 3 + 2];
          o[1] = s[x * 3 + 1];
          o[2] = s[x * 3];
          o[3] = 255;
          break;
        default: { /* 16 or 32 with masks */
          const uint32_t px = bi->bpp == 16 ? rd16(s + x * 2) : rd32(s + x * 4);
          o[0] = chan_get(&c[0], px, 0);
          o[1] = chan_get(&c[1], px, 0);
          o[2] = chan_get(&c[2], px, 0);
          o[3] = chan_get(&c[3], px, 255);
          any_alpha |= o[3];
        }
      }
    }
  }
  /* 32-bit BI_RGB whose "alpha" byte is all zero is really opaque. */
  if (bi->bpp == 32 && bi->compression == BI_RGB && !any_alpha) {
    for (size_t i = 3; i < (size_t)w * h * 4; i += 4) rgba[i] = 255;
  }
  return 0;
}

int ik_bmp_version_str(uint8_t *out, int out_cap) {
  if (!out || out_cap <= 0) return -1;
  snprintf((char *)out, (size_t)out_cap, "%s", "imagekit bmp 1.0");
  return 0;
}

int ik_bmp_get_info(const uint8_t *data, int data_len, int *out_w, int *out_h,
                    char *err, int err_cap) {
  bmp_info bi;
  const int rc = parse(data, data_len, &bi, err, err_cap);
  if (rc) return rc;
  if (out_w) *out_w = bi.width;
  if (out_h) *out_h = bi.height;
  return 0;
}

int ik_bmp_decode(const uint8_t *data, int data_len, uint8_t *out, int stride,
                  int w, int h, int pf, char *err, int err_cap) {
  if (!out) {
    ik_set_err(err, err_cap, "Null output buffer");
    return -1;
  }
  if (!ik_pf_bpp(pf)) {
    ik_set_err(err, err_cap, "Unsupported pixel format for BMP");
    return -1;
  }
  bmp_info bi;
  int rc = parse(data, data_len, &bi, err, err_cap);
  if (rc) return rc;
  if (bi.width != w || bi.height != h) {
    ik_set_err(err, err_cap, "Output size does not match the BMP header");
    return -2;
  }
  const int direct = pf == IK_PF_RGBA && (stride == 0 || stride == w * 4);
  uint8_t *rgba = direct ? out : (uint8_t *)malloc((size_t)w * h * 4);
  if (!rgba) {
    ik_set_err(err, err_cap, "Out of memory");
    return -11;
  }
  rc = decode_rgba(data, data_len, &bi, rgba, err, err_cap);
  if (rc == 0 && !direct) ik_rgba_to_pf(rgba, w, h, out, stride, pf);
  if (!direct) free(rgba);
  return rc;
}

int ik_bmp_encode(const uint8_t *px, int w, int h, int stride, int pf,
                  uint8_t **out, int64_t *out_len, char *err, int err_cap) {
  if (!px || !out || !out_len) {
    ik_set_err(err, err_cap, "Null pointer");
    return -1;
  }
  if (ik_check_dims(w, h, err, err_cap)) return -2;
  const int in_bpp = ik_pf_bpp(pf);
  if (!in_bpp) {
    ik_set_err(err, err_cap, "Unsupported pixel format for BMP");
    return -3;
  }
  if (stride <= 0) stride = w * in_bpp;

  const int gray = pf == IK_PF_GRAY;
  const int alpha = ik_pf_has_alpha(pf);
  const int bpp = gray ? 8 : alpha ? 32 : 24;
  /* V5 header for alpha: it carries the alpha mask, and Apple's ImageIO
   * rejects 32-bit V4 files. */
  const uint32_t hsize = alpha ? 124 : 40;
  const uint32_t palette = gray ? 256 * 4 : 0;
  const uint64_t row = (((uint64_t)w * bpp + 31) / 32) * 4;
  const uint64_t data_size = row * (uint64_t)h;
  const uint64_t offset = 14 + hsize + palette;
  const uint64_t total = offset + data_size;
  if (total > 0x7FFFFFFFu) {
    ik_set_err(err, err_cap, "Image too large for BMP");
    return -4;
  }

  uint8_t *b = (uint8_t *)calloc((size_t)total, 1);
  if (!b) {
    ik_set_err(err, err_cap, "Out of memory");
    return -5;
  }
  b[0] = 'B';
  b[1] = 'M';
  wr32(b + 2, (uint32_t)total);
  wr32(b + 10, (uint32_t)offset);

  uint8_t *hd = b + 14;
  wr32(hd + 0, hsize);
  wr32(hd + 4, (uint32_t)w);
  wr32(hd + 8, (uint32_t)h); /* positive: bottom-up, the most compatible */
  wr16(hd + 12, 1);
  wr16(hd + 14, (uint16_t)bpp);
  wr32(hd + 16, alpha ? BI_BITFIELDS : BI_RGB);
  wr32(hd + 20, (uint32_t)data_size);
  wr32(hd + 24, 2835); /* 72 DPI */
  wr32(hd + 28, 2835);
  wr32(hd + 32, gray ? 256 : 0);
  if (alpha) {
    wr32(hd + 40, 0x00FF0000);
    wr32(hd + 44, 0x0000FF00);
    wr32(hd + 48, 0x000000FF);
    wr32(hd + 52, 0xFF000000);
    wr32(hd + 56, 0x73524742); /* 'sRGB' */
    wr32(hd + 108, 4);          /* LCS_GM_IMAGES */
  }
  if (gray) {
    uint8_t *pal = b + 14 + hsize;
    for (int i = 0; i < 256; i++) pal[i * 4] = pal[i * 4 + 1] = pal[i * 4 + 2] = (uint8_t)i;
  }

  uint8_t rgba[4];
  for (int y = 0; y < h; y++) {
    const uint8_t *s = px + (size_t)y * stride;
    uint8_t *o = b + offset + (size_t)(h - 1 - y) * row;
    if (gray) {
      memcpy(o, s, (size_t)w);
      continue;
    }
    for (int x = 0; x < w; x++) {
      ik_read_px(s + (size_t)x * in_bpp, pf, rgba);
      uint8_t *q = o + (size_t)x * (alpha ? 4 : 3);
      q[0] = rgba[2];
      q[1] = rgba[1];
      q[2] = rgba[0];
      if (alpha) q[3] = rgba[3];
    }
  }

  *out = b;
  *out_len = (int64_t)total;
  return 0;
}

void ik_bmp_free(void *p) { free(p); }
