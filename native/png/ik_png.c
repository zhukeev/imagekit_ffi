#include "ik_png.h"
#include "../common/ik_pixel.h"
#include <png.h>
#include <zlib.h> /* Z_* strategies */
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

/* --- small helpers ------------------------------------------------------ */

/* growable memory sink for png_set_write_fn */
struct MemW
{
  png_bytep buf;
  size_t size;
  size_t cap;
  int count_only; /* add up the size, keep nothing */
  int oom;        /* set when the buffer could not grow */
};

static void mem_write_data(png_structp png_ptr, png_bytep data, size_t length)
{
  struct MemW *o = (struct MemW *)png_get_io_ptr(png_ptr);
  if (!o)
    png_error(png_ptr, "no io_ptr");

  if (o->count_only)
  {
    o->size += length;
    return;
  }

  /* ensure capacity */
  if (o->size + length > o->cap)
  {
    size_t ncap = o->cap ? o->cap * 2u : 65536u;
    while (ncap < o->size + length)
      ncap *= 2u;
    png_bytep nbuf = (png_bytep)realloc(o->buf, ncap);
    if (!nbuf)
    {
      o->oom = 1;
      png_error(png_ptr, "oom");
    }
    o->buf = nbuf;
    o->cap = ncap;
  }

  memcpy(o->buf + o->size, data, length);
  o->size += length;
}

static void mem_flush(png_structp png_ptr)
{
  (void)png_ptr; /* nothing */
}

/* PixelFormat -> bytes-per-pixel */
static int bpp_for_pf(int pf)
{
  switch (pf)
  {
  case 0: /* rgb   */
    return 3;
  case 1: /* bgr   */
    return 3;
  case 2: /* rgbx  */
    return 4;
  case 3: /* bgrx  */
    return 4;
  case 4: /* xbgr  */
    return 4;
  case 5: /* xrgb  */
    return 4;
  case 6: /* gray  */
    return 1;
  case 7: /* rgba  */
    return 4;
  case 8: /* bgra  */
    return 4;
  case 9: /* abgr  */
    return 4;
  case 10: /* argb  */
    return 4;
  case 11:    /* cmyk  */
    return 4; /* not supported; just for size calc if ever needed */
  default:
    return 0;
  }
}

/* Swizzles from source PF -> RGBA32 into dst. */
static void swizzle_to_rgba(const uint8_t *src, uint8_t *dst_rgba, int pf, int pixels)
{
  switch (pf)
  {
  case 7: /* RGBA -> RGBA */
    memcpy(dst_rgba, src, (size_t)pixels * 4);
    break;
  case 0: /* RGB -> RGBA */
    for (int i = 0; i < pixels; ++i)
    {
      dst_rgba[4 * i + 0] = src[3 * i + 0];
      dst_rgba[4 * i + 1] = src[3 * i + 1];
      dst_rgba[4 * i + 2] = src[3 * i + 2];
      dst_rgba[4 * i + 3] = 0xFF;
    }
    break;
  case 1: /* BGR -> RGBA */
    for (int i = 0; i < pixels; ++i)
    {
      dst_rgba[4 * i + 0] = src[3 * i + 2];
      dst_rgba[4 * i + 1] = src[3 * i + 1];
      dst_rgba[4 * i + 2] = src[3 * i + 0];
      dst_rgba[4 * i + 3] = 0xFF;
    }
    break;
  case 2: /* RGBX -> RGBA (drop X) */
    for (int i = 0; i < pixels; ++i)
    {
      dst_rgba[4 * i + 0] = src[4 * i + 0];
      dst_rgba[4 * i + 1] = src[4 * i + 1];
      dst_rgba[4 * i + 2] = src[4 * i + 2];
      dst_rgba[4 * i + 3] = 0xFF;
    }
    break;
  case 5: /* XRGB -> RGBA (drop X) */
    for (int i = 0; i < pixels; ++i)
    {
      dst_rgba[4 * i + 0] = src[4 * i + 1];
      dst_rgba[4 * i + 1] = src[4 * i + 2];
      dst_rgba[4 * i + 2] = src[4 * i + 3];
      dst_rgba[4 * i + 3] = 0xFF;
    }
    break;
  case 3: /* BGRX -> RGBA (drop X) */
    for (int i = 0; i < pixels; ++i)
    {
      dst_rgba[4 * i + 0] = src[4 * i + 2];
      dst_rgba[4 * i + 1] = src[4 * i + 1];
      dst_rgba[4 * i + 2] = src[4 * i + 0];
      dst_rgba[4 * i + 3] = 0xFF;
    }
    break;
  case 4: /* XBGR -> RGBA (drop X) */
    for (int i = 0; i < pixels; ++i)
    {
      dst_rgba[4 * i + 0] = src[4 * i + 3];
      dst_rgba[4 * i + 1] = src[4 * i + 2];
      dst_rgba[4 * i + 2] = src[4 * i + 1];
      dst_rgba[4 * i + 3] = 0xFF;
    }
    break;
  case 8: /* BGRA -> RGBA */
    for (int i = 0; i < pixels; ++i)
    {
      dst_rgba[4 * i + 0] = src[4 * i + 2];
      dst_rgba[4 * i + 1] = src[4 * i + 1];
      dst_rgba[4 * i + 2] = src[4 * i + 0];
      dst_rgba[4 * i + 3] = src[4 * i + 3];
    }
    break;
  case 9: /* ABGR -> RGBA */
    for (int i = 0; i < pixels; ++i)
    {
      dst_rgba[4 * i + 3] = src[4 * i + 0];
      dst_rgba[4 * i + 2] = src[4 * i + 1];
      dst_rgba[4 * i + 1] = src[4 * i + 2];
      dst_rgba[4 * i + 0] = src[4 * i + 3];
    }
    break;
  case 10: /* ARGB -> RGBA */
    for (int i = 0; i < pixels; ++i)
    {
      dst_rgba[4 * i + 3] = src[4 * i + 0];
      dst_rgba[4 * i + 0] = src[4 * i + 1];
      dst_rgba[4 * i + 1] = src[4 * i + 2];
      dst_rgba[4 * i + 2] = src[4 * i + 3];
    }
    break;
  case 6: /* GRAY -> RGBA */
    for (int i = 0; i < pixels; ++i)
    {
      uint8_t g = src[i];
      dst_rgba[4 * i + 0] = g;
      dst_rgba[4 * i + 1] = g;
      dst_rgba[4 * i + 2] = g;
      dst_rgba[4 * i + 3] = 0xFF;
    }
    break;
  default:
    /* CMYK or unknown: leave undefined; caller shouldn't get here. */
    break;
  }
}

/* Basic pixel transforms on RGBA buffer. All in-place where possible. */

static int clampi(int v, int lo, int hi) { return v < lo ? lo : (v > hi ? hi : v); }

static void flip_h_rgba(uint8_t *rgba, int w, int h)
{
  const int stride = w * 4;
  for (int y = 0; y < h; ++y)
  {
    uint8_t *row = rgba + y * stride;
    for (int x = 0; x < w / 2; ++x)
    {
      uint8_t *a = row + 4 * x;
      uint8_t *b = row + 4 * (w - 1 - x);
      for (int c = 0; c < 4; ++c)
      {
        uint8_t t = a[c];
        a[c] = b[c];
        b[c] = t;
      }
    }
  }
}

static void flip_v_rgba(uint8_t *rgba, int w, int h)
{
  const int stride = w * 4;
  for (int y = 0; y < h / 2; ++y)
  {
    uint8_t *a = rgba + y * stride;
    uint8_t *b = rgba + (h - 1 - y) * stride;
    for (int i = 0; i < stride; ++i)
    {
      uint8_t t = a[i];
      a[i] = b[i];
      b[i] = t;
    }
  }
}

static void transpose_rgba(uint8_t *rgba, int w, int h, uint8_t **out, int *outw, int *outh)
{
  uint8_t *dst = (uint8_t *)malloc((size_t)w * h * 4);
  if (!dst)
  {
    *out = NULL;
    return;
  }
  for (int y = 0; y < h; ++y)
  {
    for (int x = 0; x < w; ++x)
    {
      uint8_t *s = rgba + 4 * (y * w + x);
      uint8_t *d = dst + 4 * (x * h + y);
      d[0] = s[0];
      d[1] = s[1];
      d[2] = s[2];
      d[3] = s[3];
    }
  }
  *out = dst;
  *outw = h;
  *outh = w;
}

static void rotate90_rgba(uint8_t *rgba, int w, int h, uint8_t **out, int *outw, int *outh)
{
  /* rot90 = transpose + H flip on the transposed image */
  uint8_t *t = NULL;
  int tw = 0, th = 0;
  transpose_rgba(rgba, w, h, &t, &tw, &th);
  if (!t)
  {
    *out = NULL;
    return;
  }
  flip_h_rgba(t, tw, th);
  *out = t;
  *outw = tw;
  *outh = th;
}

static void rotate270_rgba(uint8_t *rgba, int w, int h, uint8_t **out, int *outw, int *outh)
{
  uint8_t *t = NULL;
  int tw = 0, th = 0;
  transpose_rgba(rgba, w, h, &t, &tw, &th);
  if (!t)
  {
    *out = NULL;
    return;
  }
  flip_v_rgba(t, tw, th);
  *out = t;
  *outw = tw;
  *outh = th;
}

static void rotate180_rgba(uint8_t *rgba, int w, int h)
{
  flip_h_rgba(rgba, w, h);
  flip_v_rgba(rgba, w, h);
}

static uint8_t *crop_rgba(uint8_t *rgba, int w, int h, int x, int y, int cw, int ch, int *outw, int *outh)
{
  x = clampi(x, 0, w);
  y = clampi(y, 0, h);
  cw = clampi(cw, 0, w - x);
  ch = clampi(ch, 0, h - y);
  if (cw <= 0 || ch <= 0)
  {
    *outw = *outh = 0;
    return NULL;
  }
  uint8_t *dst = (uint8_t *)malloc((size_t)cw * ch * 4);
  if (!dst)
  {
    *outw = *outh = 0;
    return NULL;
  }
  for (int row = 0; row < ch; ++row)
  {
    memcpy(dst + row * cw * 4, rgba + ((y + row) * w + x) * 4, (size_t)cw * 4);
  }
  *outw = cw;
  *outh = ch;
  return dst;
}

/* Optional grayscale conversion (XformOptions.gray). */
static void rgba_to_gray_inplace(uint8_t *rgba, int pixels)
{
  for (int i = 0; i < pixels; i++)
  {
    uint8_t r = rgba[4 * i + 0], g = rgba[4 * i + 1], b = rgba[4 * i + 2];
    uint8_t y = (uint8_t)((299 * r + 587 * g + 114 * b) / 1000);
    rgba[4 * i + 0] = y;
    rgba[4 * i + 1] = y;
    rgba[4 * i + 2] = y; /* keep alpha */
  }
}

/* ================= version/info ================= */

int32_t ik_png_version_str(char *out, int32_t out_len)
{
  if (!out || out_len <= 0)
    return -1;
  const char *v = PNG_LIBPNG_VER_STRING;
  snprintf(out, (size_t)out_len, "%s", v);
  out[out_len - 1] = '\0';
  return 0;
}

int32_t ik_png_get_info(
    const uint8_t *png_bytes, int32_t len,
    int32_t *out_w, int32_t *out_h,
    char *err, int32_t err_len)
{
  if (!png_bytes || len <= 0 || !out_w || !out_h)
  {
    ik_set_err(err, err_len, "invalid arguments");
    return -1;
  }

  png_image image;
  memset(&image, 0, sizeof(image));
  image.version = PNG_IMAGE_VERSION;

  if (!png_image_begin_read_from_memory(&image, png_bytes, (size_t)len))
  {
    ik_set_err(err, err_len, image.message[0] ? image.message : "png begin read failed");
    return -2;
  }

  /* PNG dimensions fit in 31 bits. */
  const int w = (int)image.width, h = (int)image.height;
  png_image_free(&image);
  /* Callers size their buffers from this, so an absurd header stops here. */
  if (ik_check_dims(w, h, err, err_len))
    return -6;
  *out_w = w;
  *out_h = h;
  ik_set_err(err, err_len, NULL);
  return 0;
}

/* ================= decode ================= */

/* A 16-bit file with no gAMA or sRGB chunk is read as sRGB, the way browsers
 * and most decoders read it. libpng's default takes such samples as linear
 * light and brightens the picture when it brings it down to 8 bits. */
#define IK_PNG_READ_FLAGS PNG_IMAGE_FLAG_16BIT_sRGB

/* How a layout comes out of libpng's simplified API.
 *
 * libpng reads straight into the caller's buffer wherever it would neither
 * composite nor re-weight the picture:
 *   - the 4-byte layouts are read as RGBA, with straight alpha (255 if the
 *     file has none), and reordered in place;
 *   - rgb and bgr, when the file has no transparency. With transparency
 *     libpng flattens the picture onto a background colour (onto the output
 *     buffer's old contents if none is given);
 *   - gray, when the file is grayscale without transparency. libpng turns
 *     colour into gray by weighting linear light; the other codecs use
 *     BT.601 luma.
 * The rest is read into a temporary image and converted with the shared
 * helpers, which keep each pixel's colour and drop its alpha, like the
 * other codecs. */
enum
{
  READ_RGBA_IN_PLACE, /* 4-byte layouts */
  READ_DIRECT,        /* libpng has the layout itself */
  READ_VIA_RGBA,      /* file with transparency -> rgb, bgr, gray */
  READ_VIA_RGB        /* opaque colour file -> gray */
};

static int read_plan(int pf, png_uint_32 file_format, png_uint_32 *fmt)
{
  const int has_alpha = (file_format & PNG_FORMAT_FLAG_ALPHA) != 0;
  const int has_color = (file_format & PNG_FORMAT_FLAG_COLOR) != 0;
  *fmt = PNG_FORMAT_RGBA;
  if (ik_pf_bpp(pf) == 4)
    return READ_RGBA_IN_PLACE;
  if (has_alpha)
    return READ_VIA_RGBA;
  if (pf == IK_PF_GRAY)
  {
    *fmt = has_color ? PNG_FORMAT_RGB : PNG_FORMAT_GRAY;
    return has_color ? READ_VIA_RGB : READ_DIRECT;
  }
  *fmt = pf == IK_PF_BGR ? PNG_FORMAT_BGR : PNG_FORMAT_RGB;
  return READ_DIRECT;
}

int32_t ik_png_decode_to_pixels(
    const uint8_t *png_bytes, int32_t len,
    uint8_t *out_pixels, int32_t out_pitch,
    int32_t out_w, int32_t out_h, int32_t out_pf,
    char *err, int32_t err_len)
{
  if (!png_bytes || len <= 0 || !out_pixels || out_w <= 0 || out_h <= 0)
  {
    ik_set_err(err, err_len, "invalid arguments");
    return -1;
  }
  if (ik_check_dims(out_w, out_h, err, err_len))
    return -6;

  const int bpp = ik_pf_bpp(out_pf);
  if (bpp == 0)
  {
    ik_set_err(err, err_len, "pixel format not supported");
    return -5;
  }
  if (out_pitch != 0 && out_pitch < out_w * bpp)
  {
    ik_set_err(err, err_len, "pitch is shorter than a row");
    return -1;
  }
  const int stride = out_pitch > 0 ? out_pitch : out_w * bpp;

  png_image image;
  memset(&image, 0, sizeof(image));
  image.version = PNG_IMAGE_VERSION;
  if (!png_image_begin_read_from_memory(&image, png_bytes, (size_t)len))
  {
    ik_set_err(err, err_len, image.message[0] ? image.message : "png begin read failed");
    return -2;
  }

  if ((int32_t)image.width != out_w || (int32_t)image.height != out_h)
  {
    png_image_free(&image);
    ik_set_err(err, err_len, "dimension mismatch");
    return -3;
  }

  const int has_alpha = (image.format & PNG_FORMAT_FLAG_ALPHA) != 0;
  png_uint_32 fmt = PNG_FORMAT_RGBA;
  const int plan = read_plan(out_pf, image.format, &fmt);
  image.format = fmt;
  image.flags |= IK_PNG_READ_FLAGS;

  /* A background is never needed: no path below composites, so the output
   * buffer's old contents are never read. */
  if (plan == READ_RGBA_IN_PLACE || plan == READ_DIRECT)
  {
    const int ok = png_image_finish_read(&image, NULL, out_pixels, stride, NULL);
    png_image_free(&image);
    if (!ok)
    {
      ik_set_err(err, err_len, image.message[0] ? image.message : "png finish read failed");
      return -2;
    }
    /* RGBA is done, and so is RGBX when libpng filled the fourth byte. */
    if (plan == READ_RGBA_IN_PLACE && out_pf != IK_PF_RGBA &&
        !(out_pf == IK_PF_RGBX && !has_alpha))
    {
      for (int y = 0; y < out_h; ++y)
        ik_row_rgba_in_place(out_pixels + (size_t)y * (size_t)stride, out_w, out_pf);
    }
    ik_set_err(err, err_len, NULL);
    return 0;
  }

  const int tmp_bpp = plan == READ_VIA_RGBA ? 4 : 3;
  uint8_t *tmp = (uint8_t *)malloc((size_t)out_w * (size_t)out_h * (size_t)tmp_bpp);
  if (!tmp)
  {
    png_image_free(&image);
    ik_set_err(err, err_len, "oom");
    return -3;
  }

  const int ok = png_image_finish_read(&image, NULL, tmp, 0, NULL);
  png_image_free(&image);
  if (!ok)
  {
    free(tmp);
    ik_set_err(err, err_len, image.message[0] ? image.message : "png finish read failed");
    return -2;
  }

  if (plan == READ_VIA_RGBA)
  {
    ik_rgba_to_pf(tmp, out_w, out_h, out_pixels, stride, out_pf);
  }
  else
  {
    for (int y = 0; y < out_h; ++y)
    {
      const uint8_t *s = tmp + (size_t)y * (size_t)out_w * 3;
      uint8_t *d = out_pixels + (size_t)y * (size_t)stride;
      for (int x = 0; x < out_w; ++x, s += 3)
        d[x] = ik_luma(s[0], s[1], s[2]);
    }
  }

  free(tmp);
  ik_set_err(err, err_len, NULL);
  return 0;
}

/* ================= encode ================= */

/* The pixels to encode: rows of `channels` 8-bit samples, `pitch` bytes apart. */
struct Picture
{
  const uint8_t *pixels;
  int width, height;
  size_t pitch;
  int channels;
  int color_type;
};

/* WriteOpts.strategy when libpng is left to pick one, as it did before the
   strategy could be set: Z_FILTERED with row filters, the default without. */
#define IK_STRATEGY_LIBPNG (-1)

struct WriteOpts
{
  int level;     /* zlib 0..9 */
  int strategy;  /* zlib Z_* strategy, or IK_STRATEGY_LIBPNG */
  int filters;   /* libpng PNG_FILTER_* mask */
  int interlace; /* Adam7 */
  int srgb;      /* write an sRGB chunk */
};

/* libpng's own handlers print to stderr; these keep the message instead. */
struct WriteErr
{
  char msg[96];
};

static void write_error_fn(png_structp png, png_const_charp msg)
{
  struct WriteErr *e = (struct WriteErr *)png_get_error_ptr(png);
  if (e)
    snprintf(e->msg, sizeof e->msg, "%s", msg ? msg : "libpng error");
  png_longjmp(png, 1);
}

static void write_warning_fn(png_structp png, png_const_charp msg)
{
  (void)png;
  (void)msg;
}

/* Writes `n` rows of `width` pixels as one PNG into `sink`.
   Returns 0, -2 (out of memory), -3 or -4 (libpng could not start) or -5
   (libpng error, message in `e`). */
static int32_t write_rows(const uint8_t *const *rows, int n, int width,
                          int color_type, const struct WriteOpts *o,
                          struct MemW *sink, struct WriteErr *e)
{
  png_structp png = png_create_write_struct(PNG_LIBPNG_VER_STRING, e,
                                            write_error_fn, write_warning_fn);
  if (!png)
    return -3;
  png_infop info = png_create_info_struct(png);
  if (!info)
  {
    png_destroy_write_struct(&png, NULL);
    return -4;
  }
  if (setjmp(png_jmpbuf(png)))
  {
    png_destroy_write_struct(&png, &info);
    return sink->oom ? -2 : -5;
  }

  png_set_write_fn(png, sink, mem_write_data, mem_flush);
  png_set_IHDR(png, info, (png_uint_32)width, (png_uint_32)n, 8, color_type,
               o->interlace ? PNG_INTERLACE_ADAM7 : PNG_INTERLACE_NONE,
               PNG_COMPRESSION_TYPE_BASE, PNG_FILTER_TYPE_BASE);
  if (o->srgb)
    png_set_sRGB(png, info, PNG_sRGB_INTENT_PERCEPTUAL);
  png_set_compression_level(png, o->level);
  if (o->strategy != IK_STRATEGY_LIBPNG)
    png_set_compression_strategy(png, o->strategy);
  png_set_filter(png, PNG_FILTER_TYPE_BASE, o->filters);

  png_write_info(png, info);
  const int passes = png_set_interlace_handling(png); /* 1 unless Adam7 */
  for (int p = 0; p < passes; ++p)
    for (int i = 0; i < n; ++i)
      png_write_row(png, rows[i]);
  png_write_end(png, info);
  png_destroy_write_struct(&png, &info);
  return 0;
}

/* --- automatic level and strategy --------------------------------------- */

#define IK_AUTO_LEVEL 4      /* for a picture whose samples allow it */
#define IK_SAFE_LEVEL 6      /* zlib's own default, where 4 would cost size */
#define IK_AUTO_MIN_SIDE 128 /* smaller pictures are not sampled */

/* zlib looks back 32 KB. With rows shorter than this that is over 32 rows,
   far more than the samples for the strategy see. */
#define IK_AUTO_LONG_ROW 1024

/* What a PNG adds around the compressed rows: signature, IHDR, the IDAT
   chunk's own 12 bytes, IEND. Taken off a sample's size, because on a narrow
   sample it would hide the difference being measured. */
#define IK_PNG_FRAMING 57

/* Bytes of compressed rows in the PNG that `n` rows of `width` pixels make
   at `level` with `strategy`, or 0 if it could not be written. Nothing is
   stored. */
static uint64_t sample_size(const uint8_t *const *rows, int n, int width,
                            int color_type, const struct WriteOpts *o,
                            int level, int strategy)
{
  struct MemW counter = {0};
  struct WriteErr e;
  struct WriteOpts s = *o;
  counter.count_only = 1;
  s.level = level;
  s.strategy = strategy;
  s.interlace = 0;
  s.srgb = 0;
  if (write_rows(rows, n, width, color_type, &s, &counter, &e) != 0)
    return 0;
  return counter.size > IK_PNG_FRAMING ? counter.size - IK_PNG_FRAMING : 1;
}

/* `runs` runs of `k` consecutive rows, one from the middle of each of `runs`
   equal slices of the picture. Returns the number of rows. */
static int sample_rows(const struct Picture *im, int runs, int k, const uint8_t **rows)
{
  int n = 0;
  for (int b = 0; b < runs; ++b)
  {
    const int y = (int)((int64_t)(im->height - k) * (2 * b + 1) / (2 * runs));
    for (int r = 0; r < k; ++r)
      rows[n++] = im->pixels + (size_t)(y + r) * im->pitch;
  }
  return n;
}

/* Fills in the zlib level and strategy the caller left open.
 *
 * The best settings depend on the picture. On photographs, Huffman-only or
 * RLE coding of the filtered rows is both smaller and several times faster
 * than deflate. On graphics deflate is far smaller, and on smooth shading
 * level 4 in place of 6 can double the file. So parts of the picture are
 * encoded with the real filters and coder, and the sizes of those samples
 * decide:
 *
 *   1. Four pairs of rows at level 4. A sample under 1/64 of its raw size
 *      means level 6: nothing here is worth more sampling.
 *   2. If that sample is under a third of its raw size, deflate has a lot
 *      to find and level 6 may find much more of it. Two runs of
 *      consecutive rows show whether it does: level 4 stays unless it is
 *      over 12 % larger there. Pairs of rows will not do for this, since
 *      the gain comes from rows further up.
 *   3. At level 4, more pairs of rows are tried with deflate and with RLE;
 *      deflate stays unless RLE is no larger.
 *   4. Pairs of rows cannot show repeats from further up the picture, which
 *      deflate uses and RLE cannot. Narrow strips of consecutive rows can:
 *      RLE more than 10 % larger there keeps deflate.
 *   5. Huffman-only replaces RLE where it is no larger.
 *
 * Steps 3 to 5 are skipped, and deflate kept, for a picture that went
 * through step 2 and has rows under IK_AUTO_LONG_ROW bytes. There deflate
 * gains the most from rows far up, and the samples reach the least of them:
 * they have rated RLE 9 % smaller on a picture where it came out 15 % larger.
 *
 * A picture under IK_AUTO_MIN_SIDE pixels on a side, or an interlaced one,
 * is not sampled and gets level 6. A sample that cannot be written counts
 * for the slower, safer choice.
 */
static void choose_compression(const struct Picture *im, struct WriteOpts *o,
                               int auto_strategy)
{
  const int w = im->width, h = im->height;
  const int ct = im->color_type;
  const int base = auto_strategy ? Z_DEFAULT_STRATEGY : o->strategy;
  const uint8_t *rows[64];   /* 32 pairs of rows */
  const uint8_t *strip[128]; /* 4 strips of 32 rows */

  o->level = IK_SAFE_LEVEL;
  o->strategy = base;
  if (base == Z_RLE || base == Z_HUFFMAN_ONLY)
    return; /* these two ignore the level */
  if (o->interlace || w < IK_AUTO_MIN_SIDE || h < IK_AUTO_MIN_SIDE)
    return;

  /* 1. Is there anything to decide? */
  int n = sample_rows(im, 4, 2, rows);
  const uint64_t raw = (uint64_t)n * ((uint64_t)w * (uint64_t)im->channels + 1);
  const uint64_t pre = sample_size(rows, n, w, ct, o, IK_AUTO_LEVEL, base);
  if (pre == 0 || pre * 64 <= raw)
    return;

  /* 2. Is level 4 affordable? */
  const int compressible = pre * 3 <= raw;
  if (compressible)
  {
    n = sample_rows(im, 2, clampi(h / 32, 4, 8), rows);
    const uint64_t at4 = sample_size(rows, n, w, ct, o, IK_AUTO_LEVEL, base);
    const uint64_t at6 = sample_size(rows, n, w, ct, o, IK_SAFE_LEVEL, base);
    if (at4 == 0 || at6 == 0 || at4 * 100 > at6 * 112)
      return;
  }
  o->level = IK_AUTO_LEVEL;
  if (!auto_strategy)
    return;
  if (compressible && (int64_t)w * im->channels + 1 < IK_AUTO_LONG_ROW)
    return;

  /* 3. Deflate or RLE? */
  n = sample_rows(im, clampi(h / 48, 8, 32), 2, rows);
  const uint64_t dfl = sample_size(rows, n, w, ct, o, IK_AUTO_LEVEL, Z_DEFAULT_STRATEGY);
  const uint64_t rle = sample_size(rows, n, w, ct, o, IK_AUTO_LEVEL, Z_RLE);
  if (dfl == 0 || rle == 0 || rle > dfl)
    return;

  /* 4. Do repeats from rows further up pay? */
  const int sw = w < 64 ? w : 64;
  const int count = clampi(w / 256, 1, 4);
  const int tall = clampi(h / 24, 4, 32);
  int m = 0;
  for (int i = 0; i < count; ++i)
  {
    /* spread across the width, and the other way down the height */
    const int x = (int)((int64_t)(w - sw) * (2 * i + 1) / (2 * count));
    const int y = (int)((int64_t)(h - tall) * (2 * (count - 1 - i) + 1) / (2 * count));
    for (int r = 0; r < tall; ++r)
      strip[m++] = im->pixels + (size_t)(y + r) * im->pitch + (size_t)x * (size_t)im->channels;
  }
  const uint64_t sd = sample_size(strip, m, sw, ct, o, IK_AUTO_LEVEL, Z_DEFAULT_STRATEGY);
  const uint64_t sr = sample_size(strip, m, sw, ct, o, IK_AUTO_LEVEL, Z_RLE);
  if (sd == 0 || sr == 0 || sr * 10 > sd * 11)
    return;

  /* 5. RLE, or Huffman-only if that is no larger. */
  o->strategy = Z_RLE;
  const uint64_t huf = sample_size(rows, n, w, ct, o, IK_AUTO_LEVEL, Z_HUFFMAN_ONLY);
  if (huf != 0 && huf <= rle)
    o->strategy = Z_HUFFMAN_ONLY;
}

/* Encodes `im`. With `auto_level` the level, and with `auto_strategy` too the
   strategy, are chosen from the picture. On success *out_png is a malloc'ed
   PNG of *out_len bytes. Return codes as write_rows. */
static int32_t encode_picture(const struct Picture *im, struct WriteOpts o,
                              int auto_level, int auto_strategy,
                              uint8_t **out_png, int64_t *out_len,
                              char *err, int32_t err_len)
{
  const uint8_t **rows = (const uint8_t **)malloc(sizeof(*rows) * (size_t)im->height);
  if (!rows)
  {
    ik_set_err(err, err_len, "oom");
    return -2;
  }
  for (int y = 0; y < im->height; ++y)
    rows[y] = im->pixels + (size_t)y * im->pitch;

  if (auto_level)
    choose_compression(im, &o, auto_strategy);

  struct MemW sink = {0};
  struct WriteErr e = {{0}};
  const int32_t rc = write_rows(rows, im->height, im->width, im->color_type, &o, &sink, &e);
  free(rows);
  if (rc != 0)
  {
    free(sink.buf);
    ik_set_err(err, err_len, rc == -2 ? "oom" : (e.msg[0] ? e.msg : "libpng could not start"));
    return rc;
  }

  *out_png = sink.buf;
  *out_len = (int64_t)sink.size;
  ik_set_err(err, err_len, NULL);
  return 0;
}

/* ================= transform (decode -> pixel op -> encode) ================= */

int32_t ik_png_transform_simple(
    const uint8_t *in_png, int32_t in_len,
    int32_t op,
    int32_t options,
    int32_t crop_x, int32_t crop_y, int32_t crop_w, int32_t crop_h,
    uint8_t **out_png, int64_t *out_len,
    int32_t flags,
    char *err, int32_t err_len)
{
  (void)flags; /* PNG ignores JPEG flags; kept for symmetry. */

  if (!in_png || in_len <= 0 || !out_png || !out_len)
  {
    ik_set_err(err, err_len, "invalid arguments");
    return -1;
  }

  /* Fast path: noOutput option -> just echo the input */
  if (options & (1 << 4) /* noOutput */)
  {
    uint8_t *buf = (uint8_t *)malloc((size_t)in_len);
    if (!buf)
    {
      ik_set_err(err, err_len, "oom");
      return -3;
    }
    memcpy(buf, in_png, (size_t)in_len);
    *out_png = buf;
    *out_len = in_len;
    ik_set_err(err, err_len, NULL);
    return 0;
  }

  /* 1) Decode to RGBA (tight). */
  png_image image;
  memset(&image, 0, sizeof(image));
  image.version = PNG_IMAGE_VERSION;
  if (!png_image_begin_read_from_memory(&image, in_png, (size_t)in_len))
  {
    ik_set_err(err, err_len, image.message[0] ? image.message : "png begin read failed");
    return -2;
  }
  if (ik_check_dims((int)image.width, (int)image.height, err, err_len))
  {
    png_image_free(&image);
    return -6;
  }
  image.format = PNG_FORMAT_RGBA;
  image.flags |= IK_PNG_READ_FLAGS;

  int w = (int)image.width, h = (int)image.height;
  size_t sz = (size_t)w * h * 4;
  uint8_t *rgba = (uint8_t *)malloc(sz);
  if (!rgba)
  {
    png_image_free(&image);
    ik_set_err(err, err_len, "oom");
    return -3;
  }

  int ok = png_image_finish_read(&image, NULL, rgba, 0, NULL);
  png_image_free(&image);
  if (!ok)
  {
    free(rgba);
    ik_set_err(err, err_len, "png read failed");
    return -2;
  }

  /* 2) Optional crop first if requested. */
  if (options & (1 << 2) /* crop */)
  {
    int nw = 0, nh = 0;
    uint8_t *cr = crop_rgba(rgba, w, h, crop_x, crop_y, crop_w, crop_h, &nw, &nh);
    free(rgba);
    rgba = cr;
    w = nw;
    h = nh;
    if (!rgba || w <= 0 || h <= 0)
    {
      ik_set_err(err, err_len, "empty crop");
      return -4;
    }
  }

  /* 3) Transform op */
  uint8_t *tmp = NULL;
  int tw = 0, th = 0;
  switch (op)
  {
  case 0: /* none */
    break;
  case 1: /* hflip */
    flip_h_rgba(rgba, w, h);
    break;
  case 2: /* vflip */
    flip_v_rgba(rgba, w, h);
    break;
  case 3: /* transpose */
    transpose_rgba(rgba, w, h, &tmp, &tw, &th);
    if (!tmp)
    {
      free(rgba);
      ik_set_err(err, err_len, "oom");
      return -3;
    }
    free(rgba);
    rgba = tmp;
    w = tw;
    h = th;
    break;
  case 4: /* transverse = transpose + both flips?  For simplicity use: transpose + rot180. */
    transpose_rgba(rgba, w, h, &tmp, &tw, &th);
    if (!tmp)
    {
      free(rgba);
      ik_set_err(err, err_len, "oom");
      return -3;
    }
    rotate180_rgba(tmp, tw, th);
    free(rgba);
    rgba = tmp;
    w = tw;
    h = th;
    break;
  case 5: /* rot90 */
    rotate90_rgba(rgba, w, h, &tmp, &tw, &th);
    if (!tmp)
    {
      free(rgba);
      ik_set_err(err, err_len, "oom");
      return -3;
    }
    free(rgba);
    rgba = tmp;
    w = tw;
    h = th;
    break;
  case 6: /* rot180 */
    rotate180_rgba(rgba, w, h);
    break;
  case 7: /* rot270 */
    rotate270_rgba(rgba, w, h, &tmp, &tw, &th);
    if (!tmp)
    {
      free(rgba);
      ik_set_err(err, err_len, "oom");
      return -3;
    }
    free(rgba);
    rgba = tmp;
    w = tw;
    h = th;
    break;
  default: /* unknown op */
    break;
  }

  /* 4) Optional grayscale */
  if (options & (1 << 3) /* gray */)
  {
    rgba_to_gray_inplace(rgba, w * h);
  }

  /* 5) Encode from RGBA, once, with the level and strategy chosen from the
        picture. The sRGB chunk says what the decode above produced. */
  const struct Picture im = {rgba, w, h, (size_t)w * 4, 4, PNG_COLOR_TYPE_RGB_ALPHA};
  struct WriteOpts o = {0};
  o.filters = PNG_ALL_FILTERS;
  o.srgb = 1;
  const int32_t rc = encode_picture(&im, o, 1, 1, out_png, out_len, err, err_len);
  free(rgba);
  return rc;
}

/* map our PixelFormat enum (Dart side) to libpng color_type/channels */
static void pf_to_png(int pf, int *out_color_type, int *out_channels)
{
  int ct = PNG_COLOR_TYPE_RGB;
  int ch = 3;
  switch (pf)
  {
  case 6: /* gray  */
    ct = PNG_COLOR_TYPE_GRAY;
    ch = 1;
    break;
  case 7: /* rgba  */
    ct = PNG_COLOR_TYPE_RGBA;
    ch = 4;
    break;
  case 8: /* bgra  */
    ct = PNG_COLOR_TYPE_RGBA;
    ch = 4;
    break;
  case 9: /* abgr  */
    ct = PNG_COLOR_TYPE_RGBA;
    ch = 4;
    break;
  case 10: /* argb  */
    ct = PNG_COLOR_TYPE_RGBA;
    ch = 4;
    break;
  default: /* rgb/x */
    ct = PNG_COLOR_TYPE_RGB;
    ch = 3;
    break;
  }
  *out_color_type = ct;
  *out_channels = ch;
}

int32_t ik_png_encode_from_pixels_ex(
    const uint8_t *pixels,
    int32_t width, int32_t pitch, int32_t height,
    int32_t pf,
    int32_t compression_level, /* 0..9, or IK_PNG_LEVEL_AUTO */
    int32_t filter_mask,       /* libpng PNG_FILTER_* mask */
    int32_t interlace,         /* 0 or 1 */
    int32_t strategy,          /* IK_PNG_STRATEGY_* */
    uint8_t **out_png, int64_t *out_len,
    uint8_t *err_bytes, int32_t err_len)
{
  char *err = (char *)err_bytes;
  if (!pixels || width <= 0 || height <= 0 || pitch <= 0 || !out_png || !out_len)
  {
    ik_set_err(err, err_len, "invalid arguments");
    return -1;
  }
  if (ik_check_dims(width, height, err, err_len))
    return -6;

  if (bpp_for_pf(pf) == 0 || pf == 11 /* CMYK */)
  {
    ik_set_err(err, err_len, "pixel format not supported");
    return -1;
  }

  struct WriteOpts o = {0};
  const int auto_level = compression_level == IK_PNG_LEVEL_AUTO;
  int auto_strategy = 0;
  o.level = compression_level < 0 ? 0 : (compression_level > 9 ? 9 : compression_level);
  o.filters = (int)filter_mask;
  o.interlace = interlace != 0;
  switch (strategy)
  {
  case IK_PNG_STRATEGY_AUTO:
    auto_strategy = 1;
    o.strategy = IK_STRATEGY_LIBPNG; /* what an explicit level gets */
    break;
  case IK_PNG_STRATEGY_DEFLATE:
    o.strategy = Z_DEFAULT_STRATEGY;
    break;
  case IK_PNG_STRATEGY_FILTERED:
    o.strategy = Z_FILTERED;
    break;
  case IK_PNG_STRATEGY_RLE:
    o.strategy = Z_RLE;
    break;
  case IK_PNG_STRATEGY_HUFFMAN:
    o.strategy = Z_HUFFMAN_ONLY;
    break;
  default:
    ik_set_err(err, err_len, "invalid strategy");
    return -1;
  }

  int color_type = PNG_COLOR_TYPE_RGB;
  int channels = 3;
  pf_to_png(pf, &color_type, &channels);

  /* libpng is fed RGB, RGBA or GRAY rows: repack every other layout. */
  uint8_t *packed = NULL;
  if (pf != 0 && pf != 6 && pf != 7)
  {
    packed = (uint8_t *)malloc((size_t)width * (size_t)height * (size_t)channels);
    uint8_t *row_rgba = (uint8_t *)malloc((size_t)width * 4);
    if (!packed || !row_rgba)
    {
      free(packed);
      free(row_rgba);
      ik_set_err(err, err_len, "oom");
      return -2;
    }
    for (int32_t y = 0; y < height; ++y)
    {
      swizzle_to_rgba(pixels + (size_t)y * (size_t)pitch, row_rgba, pf, width);
      uint8_t *d = packed + (size_t)y * (size_t)width * (size_t)channels;
      if (channels == 4)
      {
        memcpy(d, row_rgba, (size_t)width * 4);
      }
      else
      {
        for (int32_t x = 0; x < width; ++x)
        {
          d[3 * x + 0] = row_rgba[4 * x + 0];
          d[3 * x + 1] = row_rgba[4 * x + 1];
          d[3 * x + 2] = row_rgba[4 * x + 2];
        }
      }
    }
    free(row_rgba);
    pixels = packed;
    pitch = width * channels;
  }

  /* rows point into the pixels, no copy */
  const struct Picture im = {pixels, width, height, (size_t)pitch, channels, color_type};
  const int32_t rc = encode_picture(&im, o, auto_level, auto_strategy,
                                    out_png, out_len, err, err_len);
  free(packed);
  return rc;
}

/* ================= free ================= */

void ik_png_free(uint8_t *p)
{
  if (p)
    free(p);
}
