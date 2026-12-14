/* TIFF codec for imagekit_ffi, on top of libtiff (memory I/O only). */
#include "ik_tiff.h"

#include <stdarg.h>
#include <stdlib.h>
#include <string.h>

#include "tiffio.h"

/* Largest single allocation libtiff may make while decoding a hostile
 * file. A strip/tile of the biggest image we accept stays below it. */
#define IK_TIFF_MAX_ALLOC ((tmsize_t)1 << 30)

/* ---------------------------------------------------------------- memory io */

typedef struct {
  const uint8_t *rdata; /* decode: the caller's bytes */
  uint8_t *wdata;       /* encode: our growing buffer */
  uint64_t size, cap, pos;
} ik_mem;

typedef struct {
  char *err;
  int cap;
  int set;
} ik_errsink;

static tmsize_t mem_read(thandle_t h, void *buf, tmsize_t n) {
  ik_mem *m = (ik_mem *)h;
  const uint8_t *src = m->rdata ? m->rdata : m->wdata;
  if (n <= 0 || m->pos >= m->size) return 0;
  uint64_t avail = m->size - m->pos;
  if ((uint64_t)n > avail) n = (tmsize_t)avail;
  memcpy(buf, src + m->pos, (size_t)n);
  m->pos += (uint64_t)n;
  return n;
}

static tmsize_t mem_write(thandle_t h, void *buf, tmsize_t n) {
  ik_mem *m = (ik_mem *)h;
  if (m->rdata || n < 0) return -1;
  const uint64_t end = m->pos + (uint64_t)n;
  if (end > m->cap) {
    uint64_t cap = m->cap ? m->cap : 64 * 1024;
    while (cap < end) cap *= 2;
    uint8_t *p = (uint8_t *)realloc(m->wdata, (size_t)cap);
    if (!p) return -1;
    m->wdata = p;
    m->cap = cap;
  }
  if (m->pos > m->size) memset(m->wdata + m->size, 0, (size_t)(m->pos - m->size));
  memcpy(m->wdata + m->pos, buf, (size_t)n);
  m->pos = end;
  if (end > m->size) m->size = end;
  return n;
}

static toff_t mem_seek(thandle_t h, toff_t off, int whence) {
  ik_mem *m = (ik_mem *)h;
  int64_t base;
  switch (whence) {
    case SEEK_SET: base = 0; break;
    case SEEK_CUR: base = (int64_t)m->pos; break;
    case SEEK_END: base = (int64_t)m->size; break;
    default: return (toff_t)-1;
  }
  const int64_t np = base + (int64_t)off;
  if (np < 0) return (toff_t)-1;
  m->pos = (uint64_t)np;
  return (toff_t)m->pos;
}

static int mem_close(thandle_t h) {
  (void)h;
  return 0;
}

static toff_t mem_size(thandle_t h) { return (toff_t)((ik_mem *)h)->size; }

static int mem_map(thandle_t h, void **base, toff_t *size) {
  (void)h; (void)base; (void)size;
  return 0;
}

static void mem_unmap(thandle_t h, void *base, toff_t size) {
  (void)h; (void)base; (void)size;
}

static int on_error(TIFF *tif, void *user, const char *module, const char *fmt,
                    va_list ap) {
  (void)tif; (void)module;
  ik_errsink *s = (ik_errsink *)user;
  if (s && !s->set && s->err && s->cap > 0) {
    vsnprintf(s->err, (size_t)s->cap, fmt, ap);
    s->set = 1;
  }
  return 1; /* handled: keep libtiff off stderr */
}

static int on_warning(TIFF *tif, void *user, const char *module,
                      const char *fmt, va_list ap) {
  (void)tif; (void)user; (void)module; (void)fmt; (void)ap;
  return 1;
}

static TIFF *open_mem(ik_mem *m, const char *mode, ik_errsink *sink) {
  TIFFOpenOptions *opts = TIFFOpenOptionsAlloc();
  if (!opts) return NULL;
  TIFFOpenOptionsSetMaxSingleMemAlloc(opts, IK_TIFF_MAX_ALLOC);
  TIFFOpenOptionsSetMaxCumulatedMemAlloc(opts, IK_TIFF_MAX_ALLOC * 2);
  TIFFOpenOptionsSetErrorHandlerExtR(opts, on_error, sink);
  TIFFOpenOptionsSetWarningHandlerExtR(opts, on_warning, NULL);
  TIFF *tif = TIFFClientOpenExt("memory", mode, (thandle_t)m, mem_read,
                                mem_write, mem_seek, mem_close, mem_size,
                                mem_map, mem_unmap, opts);
  TIFFOpenOptionsFree(opts);
  return tif;
}

static TIFF *open_read(const uint8_t *d, int len, ik_mem *m, ik_errsink *sink,
                       char *err, int err_cap) {
  if (!d || len < 8) {
    ik_set_err(err, err_cap, "TIFF too small");
    return NULL;
  }
  if (!((d[0] == 'I' && d[1] == 'I') || (d[0] == 'M' && d[1] == 'M'))) {
    ik_set_err(err, err_cap, "Not a TIFF image (missing II/MM byte order)");
    return NULL;
  }
  memset(m, 0, sizeof(*m));
  m->rdata = d;
  m->size = (uint64_t)len;
  sink->err = err;
  sink->cap = err_cap;
  sink->set = 0;
  /* 'm' disables memory mapping, 'h' would skip the first IFD. */
  TIFF *tif = open_mem(m, "rm", sink);
  if (!tif && !sink->set) ik_set_err(err, err_cap, "Cannot open TIFF");
  return tif;
}

/* ------------------------------------------------------------------ public */

int ik_tiff_version_str(uint8_t *out, int out_cap) {
  if (!out || out_cap <= 0) return -1;
  /* TIFFGetVersion() is multi-line; keep the first line. */
  const char *v = TIFFGetVersion();
  int n = 0;
  while (v[n] && v[n] != '\n') n++;
  snprintf((char *)out, (size_t)out_cap, "%.*s", n, v);
  return 0;
}

static int dims_of(TIFF *tif, int *w, int *h, char *err, int err_cap) {
  uint32_t tw = 0, th = 0;
  if (!TIFFGetField(tif, TIFFTAG_IMAGEWIDTH, &tw) ||
      !TIFFGetField(tif, TIFFTAG_IMAGELENGTH, &th) || tw > 0x7FFFFFFF ||
      th > 0x7FFFFFFF || ik_check_dims((int)tw, (int)th, err, err_cap)) {
    ik_set_err(err, err_cap, "Invalid TIFF dimensions");
    return -3;
  }
  *w = (int)tw;
  *h = (int)th;
  return 0;
}

int ik_tiff_get_info(const uint8_t *d, int len, int *out_w, int *out_h,
                     char *err, int err_cap) {
  ik_mem m;
  ik_errsink sink;
  TIFF *tif = open_read(d, len, &m, &sink, err, err_cap);
  if (!tif) return -2;
  int w, h;
  int rc = dims_of(tif, &w, &h, err, err_cap);
  TIFFClose(tif);
  if (rc) return rc;
  if (out_w) *out_w = w;
  if (out_h) *out_h = h;
  return 0;
}

int ik_tiff_page_count(const uint8_t *d, int len, int *out_count, char *err,
                       int err_cap) {
  ik_mem m;
  ik_errsink sink;
  TIFF *tif = open_read(d, len, &m, &sink, err, err_cap);
  if (!tif) return -2;
  int n = TIFFNumberOfDirectories(tif);
  TIFFClose(tif);
  if (out_count) *out_count = n;
  return 0;
}

static inline uint8_t unpremul(uint8_t c, uint8_t a) {
  if (a == 0) return 0;
  if (a == 255) return c;
  unsigned v = ((unsigned)c * 255u + a / 2u) / a;
  return (uint8_t)(v > 255 ? 255 : v);
}

/* Exact path: 8-bit, contiguous, strip-organized, top-left gray/RGB with an
 * optional alpha sample. Returns 1 when handled, 0 to fall back, <0 on error. */
static int decode_direct(TIFF *tif, int w, int h, uint8_t *rgba, char *err,
                         int err_cap) {
  uint16_t bps = 0, spp = 0, photo = 0, planar = PLANARCONFIG_CONTIG;
  uint16_t orient = ORIENTATION_TOPLEFT;
  if (TIFFIsTiled(tif)) return 0;
  TIFFGetFieldDefaulted(tif, TIFFTAG_BITSPERSAMPLE, &bps);
  TIFFGetFieldDefaulted(tif, TIFFTAG_SAMPLESPERPIXEL, &spp);
  TIFFGetFieldDefaulted(tif, TIFFTAG_PLANARCONFIG, &planar);
  TIFFGetFieldDefaulted(tif, TIFFTAG_ORIENTATION, &orient);
  if (!TIFFGetField(tif, TIFFTAG_PHOTOMETRIC, &photo)) return 0;
  if (bps != 8 || planar != PLANARCONFIG_CONTIG ||
      orient != ORIENTATION_TOPLEFT)
    return 0;

  int color;
  if (photo == PHOTOMETRIC_MINISBLACK && (spp == 1 || spp == 2)) {
    color = 1;
  } else if (photo == PHOTOMETRIC_RGB && (spp == 3 || spp == 4)) {
    color = 3;
  } else {
    return 0;
  }
  const int has_alpha = spp == color + 1;
  int assoc = 0;
  if (has_alpha) {
    uint16_t n = 0;
    uint16_t *kinds = NULL;
    TIFFGetFieldDefaulted(tif, TIFFTAG_EXTRASAMPLES, &n, &kinds);
    if (n != 1) return 0;
    assoc = kinds[0] == EXTRASAMPLE_ASSOCALPHA;
  }

  const tmsize_t line = TIFFScanlineSize(tif);
  if (line < (tmsize_t)w * spp) return 0;
  uint8_t *row = (uint8_t *)_TIFFmalloc(line);
  if (!row) {
    ik_set_err(err, err_cap, "Out of memory");
    return -7;
  }
  for (int y = 0; y < h; y++) {
    if (TIFFReadScanline(tif, row, (uint32_t)y, 0) < 0) {
      _TIFFfree(row);
      if (!err || !err[0]) ik_set_err(err, err_cap, "TIFF read failed");
      return -6;
    }
    uint8_t *o = rgba + (size_t)y * (size_t)w * 4;
    const uint8_t *s = row;
    for (int x = 0; x < w; x++, o += 4, s += spp) {
      if (color == 1) {
        o[0] = o[1] = o[2] = s[0];
      } else {
        o[0] = s[0];
        o[1] = s[1];
        o[2] = s[2];
      }
      const uint8_t a = has_alpha ? s[color] : 255;
      o[3] = a;
      if (assoc && a != 255) {
        o[0] = unpremul(o[0], a);
        o[1] = unpremul(o[1], a);
        o[2] = unpremul(o[2], a);
      }
    }
  }
  _TIFFfree(row);
  return 1;
}

/* Anything else: libtiff's RGBA reader (premultiplies alpha, so undo it). */
static int decode_rgba(TIFF *tif, int w, int h, uint8_t *rgba, char *err,
                       int err_cap) {
  char emsg[1024] = {0};
  if (!TIFFRGBAImageOK(tif, emsg)) {
    ik_set_err(err, err_cap, emsg[0] ? emsg : "Unsupported TIFF layout");
    return -8;
  }
  uint16_t n = 0;
  uint16_t *kinds = NULL;
  TIFFGetFieldDefaulted(tif, TIFFTAG_EXTRASAMPLES, &n, &kinds);
  const int has_alpha = n > 0 && kinds &&
                        (kinds[0] == EXTRASAMPLE_ASSOCALPHA ||
                         kinds[0] == EXTRASAMPLE_UNASSALPHA);

  uint32_t *raster = (uint32_t *)rgba; /* same size: w*h*4 */
  if (!TIFFReadRGBAImageOriented(tif, (uint32_t)w, (uint32_t)h, raster,
                                 ORIENTATION_TOPLEFT, 0)) {
    if (!err || !err[0]) ik_set_err(err, err_cap, "TIFF decode failed");
    return -6;
  }
  const size_t count = (size_t)w * (size_t)h;
  for (size_t i = 0; i < count; i++) {
    const uint32_t p = raster[i];
    uint8_t *o = rgba + i * 4;
    const uint8_t a = (uint8_t)TIFFGetA(p);
    o[0] = (uint8_t)TIFFGetR(p);
    o[1] = (uint8_t)TIFFGetG(p);
    o[2] = (uint8_t)TIFFGetB(p);
    o[3] = a;
    if (has_alpha && a != 255) {
      o[0] = unpremul(o[0], a);
      o[1] = unpremul(o[1], a);
      o[2] = unpremul(o[2], a);
    }
  }
  return 0;
}

int ik_tiff_decode(const uint8_t *d, int len, uint8_t *out, int stride, int w,
                   int h, int pf, char *err, int err_cap) {
  if (!out || !ik_pf_bpp(pf)) {
    ik_set_err(err, err_cap, "Unsupported pixel format for TIFF");
    return -4;
  }
  if (err && err_cap > 0) err[0] = 0;
  ik_mem m;
  ik_errsink sink;
  TIFF *tif = open_read(d, len, &m, &sink, err, err_cap);
  if (!tif) return -2;
  int iw, ih;
  int rc = dims_of(tif, &iw, &ih, err, err_cap);
  if (rc) goto done;
  if (iw != w || ih != h) {
    ik_set_err(err, err_cap, "Output size does not match the TIFF header");
    rc = -5;
    goto done;
  }
  const int direct_rgba =
      pf == IK_PF_RGBA && (stride <= 0 || stride == w * 4);
  uint8_t *rgba = direct_rgba ? out : (uint8_t *)malloc((size_t)w * h * 4);
  if (!rgba) {
    ik_set_err(err, err_cap, "Out of memory");
    rc = -7;
    goto done;
  }
  rc = decode_direct(tif, w, h, rgba, err, err_cap);
  if (rc == 0) {
    rc = decode_rgba(tif, w, h, rgba, err, err_cap);
  } else if (rc == 1) {
    rc = 0;
  }
  if (rc == 0 && !direct_rgba) ik_rgba_to_pf(rgba, w, h, out, stride, pf);
  if (!direct_rgba) free(rgba);
done:
  TIFFClose(tif);
  return rc;
}

int ik_tiff_encode(const uint8_t *px, int w, int h, int stride, int pf,
                   int compression, int deflate_level, uint8_t **out,
                   int64_t *out_len, char *err, int err_cap) {
  if (!px || !out || !out_len) {
    ik_set_err(err, err_cap, "Null pointer");
    return -1;
  }
  if (ik_check_dims(w, h, err, err_cap)) return -2;
  const int bpp = ik_pf_bpp(pf);
  if (!bpp) {
    ik_set_err(err, err_cap, "Unsupported pixel format for TIFF");
    return -3;
  }
  if (stride <= 0) stride = w * bpp;

  uint16_t comp;
  switch (compression) {
    case IK_TIFF_NONE: comp = COMPRESSION_NONE; break;
    case IK_TIFF_LZW: comp = COMPRESSION_LZW; break;
    case IK_TIFF_DEFLATE: comp = COMPRESSION_ADOBE_DEFLATE; break;
    case IK_TIFF_PACKBITS: comp = COMPRESSION_PACKBITS; break;
    default:
      ik_set_err(err, err_cap, "Unknown TIFF compression");
      return -3;
  }

  const int gray = pf == IK_PF_GRAY;
  const int alpha = ik_pf_has_alpha(pf);
  const int spp = gray ? 1 : (alpha ? 4 : 3);

  ik_mem m;
  memset(&m, 0, sizeof(m));
  ik_errsink sink = {err, err_cap, 0};
  if (err && err_cap > 0) err[0] = 0;
  TIFF *tif = open_mem(&m, "w", &sink);
  if (!tif) {
    free(m.wdata);
    if (!sink.set) ik_set_err(err, err_cap, "Cannot create TIFF");
    return -4;
  }

  int rc = 0;
  uint8_t *row = NULL;
  TIFFSetField(tif, TIFFTAG_IMAGEWIDTH, (uint32_t)w);
  TIFFSetField(tif, TIFFTAG_IMAGELENGTH, (uint32_t)h);
  TIFFSetField(tif, TIFFTAG_BITSPERSAMPLE, 8);
  TIFFSetField(tif, TIFFTAG_SAMPLESPERPIXEL, spp);
  TIFFSetField(tif, TIFFTAG_PLANARCONFIG, PLANARCONFIG_CONTIG);
  TIFFSetField(tif, TIFFTAG_PHOTOMETRIC,
               gray ? PHOTOMETRIC_MINISBLACK : PHOTOMETRIC_RGB);
  TIFFSetField(tif, TIFFTAG_ORIENTATION, ORIENTATION_TOPLEFT);
  if (alpha) {
    uint16_t extra = EXTRASAMPLE_UNASSALPHA;
    TIFFSetField(tif, TIFFTAG_EXTRASAMPLES, 1, &extra);
  }
  TIFFSetField(tif, TIFFTAG_COMPRESSION, comp);
  if (comp == COMPRESSION_LZW || comp == COMPRESSION_ADOBE_DEFLATE) {
    TIFFSetField(tif, TIFFTAG_PREDICTOR, PREDICTOR_HORIZONTAL);
  }
  if (comp == COMPRESSION_ADOBE_DEFLATE) {
    int lvl = deflate_level < 1 ? 6 : (deflate_level > 9 ? 9 : deflate_level);
    TIFFSetField(tif, TIFFTAG_ZIPQUALITY, lvl);
  }
  /* ~256 KiB strips: big enough for good compression, small enough for
   * readers that load whole strips. */
  const uint32_t line = (uint32_t)w * (uint32_t)spp;
  uint32_t rps = line ? (uint32_t)(256 * 1024 / line) : 1;
  if (rps < 1) rps = 1;
  if (rps > (uint32_t)h) rps = (uint32_t)h;
  TIFFSetField(tif, TIFFTAG_ROWSPERSTRIP, rps);
  TIFFSetField(tif, TIFFTAG_SOFTWARE, "imagekit_ffi");

  /* TIFFWriteScanline may modify its buffer (predictor), so always copy. */
  row = (uint8_t *)malloc((size_t)line);
  if (!row) {
    ik_set_err(err, err_cap, "Out of memory");
    rc = -5;
    goto fail;
  }
  for (int y = 0; y < h; y++) {
    const uint8_t *s = px + (size_t)y * stride;
    if ((pf == IK_PF_RGB || pf == IK_PF_RGBA || pf == IK_PF_GRAY)) {
      memcpy(row, s, (size_t)line);
    } else {
      uint8_t rgba[4];
      uint8_t *o = row;
      for (int x = 0; x < w; x++, o += spp) {
        ik_read_px(s + (size_t)x * bpp, pf, rgba);
        o[0] = rgba[0];
        o[1] = rgba[1];
        o[2] = rgba[2];
        if (spp == 4) o[3] = rgba[3];
      }
    }
    if (TIFFWriteScanline(tif, row, (uint32_t)y, 0) < 0) {
      if (!sink.set) ik_set_err(err, err_cap, "TIFF write failed");
      rc = -6;
      goto fail;
    }
  }
  free(row);
  row = NULL;
  if (!TIFFWriteDirectory(tif)) {
    if (!sink.set) ik_set_err(err, err_cap, "TIFF write failed");
    rc = -6;
    goto fail;
  }
  TIFFClose(tif);
  *out = m.wdata;
  *out_len = (int64_t)m.size;
  return 0;

fail:
  free(row);
  TIFFClose(tif);
  free(m.wdata);
  return rc;
}

void ik_tiff_free(void *p) { free(p); }
