/* GIF codec for imagekit_ffi, on top of giflib (MIT). */
#include "ik_gif.h"

#include <stdlib.h>
#include <string.h>

#include "gif_lib.h"

/* Declared in giflib's getarg.h (a utility header), defined in quantize.c. */
int GifQuantizeBuffer(unsigned int Width, unsigned int Height,
                      int *ColorMapSize, GifByteType *RedInput,
                      GifByteType *GreenInput, GifByteType *BlueInput,
                      GifByteType *OutputBuffer, GifColorType *OutputColorMap);

#define IK_ANIM_MAX_BYTES ((uint64_t)1 << 30)

/* ------------------------------------------------------------ I/O ---- */

typedef struct {
  const uint8_t *d;
  size_t len, pos;
} mem_in;

static int read_cb(GifFileType *g, GifByteType *buf, int n) {
  mem_in *m = (mem_in *)g->UserData;
  const size_t left = m->len - m->pos;
  if ((size_t)n > left) n = (int)left;
  memcpy(buf, m->d + m->pos, (size_t)n);
  m->pos += (size_t)n;
  return n;
}

typedef struct {
  uint8_t *d;
  size_t len, cap;
  int oom;
} mem_out;

static int write_cb(GifFileType *g, const GifByteType *buf, int n) {
  mem_out *m = (mem_out *)g->UserData;
  if (m->len + (size_t)n > m->cap) {
    size_t cap = m->cap ? m->cap * 2 : 4096;
    while (cap < m->len + (size_t)n) cap *= 2;
    uint8_t *d = (uint8_t *)realloc(m->d, cap);
    if (!d) {
      m->oom = 1;
      return 0;
    }
    m->d = d;
    m->cap = cap;
  }
  memcpy(m->d + m->len, buf, (size_t)n);
  m->len += (size_t)n;
  return n;
}

/* --------------------------------------------------------- decode ---- */

/* Opens and slurps a GIF. A truncated file keeps the frames that were read
 * completely (the last, partial one is dropped), like browsers do. */
static GifFileType *slurp(const uint8_t *d, int len, mem_in *m, char *err,
                          int cap) {
  int e = 0;
  m->d = d;
  m->len = (size_t)len;
  m->pos = 0;
  GifFileType *g = DGifOpen(m, read_cb, &e);
  if (!g) {
    ik_set_err(err, cap, GifErrorString(e));
    return NULL;
  }
  if (ik_check_dims(g->SWidth, g->SHeight, err, cap)) {
    DGifCloseFile(g, &e);
    return NULL;
  }
  if (DGifSlurp(g) == GIF_ERROR) {
    if (g->ImageCount > 1) {
      /* Drop the partial frame; free it here because DGifCloseFile only
       * frees the first ImageCount images. */
      SavedImage *last = &g->SavedImages[g->ImageCount - 1];
      free(last->RasterBits);
      last->RasterBits = NULL;
      if (last->ImageDesc.ColorMap) GifFreeMapObject(last->ImageDesc.ColorMap);
      last->ImageDesc.ColorMap = NULL;
      GifFreeExtensions(&last->ExtensionBlockCount, &last->ExtensionBlocks);
      g->ImageCount -= 1;
    } else {
      ik_set_err(err, cap, GifErrorString(g->Error));
      DGifCloseFile(g, &e);
      return NULL;
    }
  }
  if (g->ImageCount < 1) {
    ik_set_err(err, cap, "GIF has no frames");
    DGifCloseFile(g, &e);
    return NULL;
  }
  return g;
}

/* NETSCAPE2.0 repeat count → total plays (0 = forever, 1 = once). */
static int loop_of(const GifFileType *g) {
  for (int i = 0; i < g->ImageCount; i++) {
    const SavedImage *si = &g->SavedImages[i];
    if (!si->ExtensionBlocks) continue;
    for (int k = 0; k + 1 < si->ExtensionBlockCount; k++) {
      const ExtensionBlock *b = &si->ExtensionBlocks[k];
      const ExtensionBlock *n = &si->ExtensionBlocks[k + 1];
      if (b->Bytes && n->Bytes && b->Function == APPLICATION_EXT_FUNC_CODE &&
          b->ByteCount == 11 &&
          (!memcmp(b->Bytes, "NETSCAPE2.0", 11) || !memcmp(b->Bytes, "ANIMEXTS1.0", 11)) &&
          n->Function == CONTINUE_EXT_FUNC_CODE && n->ByteCount >= 3 &&
          n->Bytes[0] == 1) {
        const int repeats = n->Bytes[1] | (n->Bytes[2] << 8);
        return repeats == 0 ? 0 : repeats + 1;
      }
    }
  }
  return 1;
}

/* Composites up to [max_frames] frames into [frames] (RGBA, one canvas
 * each). Returns the number of frames written. */
static int composite(const GifFileType *g, int max_frames, uint8_t *frames,
                     int32_t *durs) {
  const int W = g->SWidth, H = g->SHeight;
  const size_t fb = (size_t)W * H * 4;
  uint8_t *canvas = (uint8_t *)calloc(fb, 1);
  uint8_t *saved = NULL;
  if (!canvas) return -1;

  int n = 0;
  for (int i = 0; i < g->ImageCount && n < max_frames; i++) {
    const SavedImage *si = &g->SavedImages[i];
    const GifImageDesc *id = &si->ImageDesc;
    const ColorMapObject *cm = id->ColorMap ? id->ColorMap : g->SColorMap;
    GraphicsControlBlock gcb = {DISPOSAL_UNSPECIFIED, false, 0, NO_TRANSPARENT_COLOR};
    DGifSavedExtensionToGCB((GifFileType *)g, i, &gcb);

    if (gcb.DisposalMode == DISPOSE_PREVIOUS) {
      if (!saved) saved = (uint8_t *)malloc(fb);
      if (saved) memcpy(saved, canvas, fb);
    }

    /* Clip the frame rectangle to the canvas. */
    const int x0 = id->Left < 0 ? 0 : id->Left;
    const int y0 = id->Top < 0 ? 0 : id->Top;
    int x1 = id->Left + id->Width, y1 = id->Top + id->Height;
    if (x1 > W) x1 = W;
    if (y1 > H) y1 = H;
    /* A frame entirely outside the canvas draws and clears nothing. */
    if (x1 < x0) x1 = x0;
    if (y1 < y0) y1 = y0;

    if (cm && si->RasterBits) {
      for (int y = y0; y < y1; y++) {
        const GifByteType *row = si->RasterBits + (size_t)(y - id->Top) * id->Width;
        uint8_t *o = canvas + ((size_t)y * W) * 4;
        for (int x = x0; x < x1; x++) {
          const int idx = row[x - id->Left];
          if (idx == gcb.TransparentColor || idx >= cm->ColorCount) continue;
          const GifColorType c = cm->Colors[idx];
          uint8_t *p = o + (size_t)x * 4;
          p[0] = c.Red;
          p[1] = c.Green;
          p[2] = c.Blue;
          p[3] = 255;
        }
      }
    }

    memcpy(frames + fb * n, canvas, fb);
    if (durs) durs[n] = gcb.DelayTime * 10;
    n++;

    if (gcb.DisposalMode == DISPOSE_BACKGROUND) {
      /* Browsers clear to transparent, not to the background colour. */
      for (int y = y0; y < y1; y++)
        memset(canvas + ((size_t)y * W + x0) * 4, 0, (size_t)(x1 - x0) * 4);
    } else if (gcb.DisposalMode == DISPOSE_PREVIOUS && saved) {
      memcpy(canvas, saved, fb);
    }
  }
  free(saved);
  free(canvas);
  return n;
}

int ik_gif_version_str(uint8_t *out, int out_cap) {
  if (!out || out_cap <= 0) return -1;
  snprintf((char *)out, (size_t)out_cap, "giflib %d.%d.%d", GIFLIB_MAJOR,
           GIFLIB_MINOR, GIFLIB_RELEASE);
  return 0;
}

int ik_gif_get_info(const uint8_t *d, int len, int *out_w, int *out_h,
                    char *err, int err_cap) {
  if (!d || len < 13 || (memcmp(d, "GIF87a", 6) && memcmp(d, "GIF89a", 6))) {
    ik_set_err(err, err_cap, "Not a GIF");
    return -1;
  }
  const int w = d[6] | (d[7] << 8), h = d[8] | (d[9] << 8);
  if (ik_check_dims(w, h, err, err_cap)) return -2;
  if (out_w) *out_w = w;
  if (out_h) *out_h = h;
  return 0;
}

int ik_gif_decode(const uint8_t *d, int len, uint8_t *out, int stride, int w,
                  int h, int pf, char *err, int err_cap) {
  if (!out || !ik_pf_bpp(pf)) {
    ik_set_err(err, err_cap, "Unsupported pixel format for GIF");
    return -1;
  }
  mem_in m;
  GifFileType *g = slurp(d, len, &m, err, err_cap);
  if (!g) return -2;
  int e = 0, rc = 0;
  if (g->SWidth != w || g->SHeight != h) {
    ik_set_err(err, err_cap, "Output size does not match the GIF header");
    rc = -3;
  } else {
    uint8_t *rgba = (uint8_t *)malloc((size_t)w * h * 4);
    if (!rgba || composite(g, 1, rgba, NULL) != 1) {
      ik_set_err(err, err_cap, "Out of memory");
      rc = -4;
    } else {
      ik_rgba_to_pf(rgba, w, h, out, stride, pf);
    }
    free(rgba);
  }
  DGifCloseFile(g, &e);
  return rc;
}

int ik_gif_anim_decode(const uint8_t *d, int len, uint8_t **out_frames,
                       int32_t **out_durations, int *out_count, int *out_w,
                       int *out_h, int *out_loop, char *err, int err_cap) {
  if (!out_frames || !out_durations || !out_count || !out_w || !out_h || !out_loop) {
    ik_set_err(err, err_cap, "Null pointer");
    return -1;
  }
  mem_in m;
  GifFileType *g = slurp(d, len, &m, err, err_cap);
  if (!g) return -2;
  int e = 0;
  const size_t fb = (size_t)g->SWidth * g->SHeight * 4;
  if ((uint64_t)fb * g->ImageCount > IK_ANIM_MAX_BYTES) {
    DGifCloseFile(g, &e);
    ik_set_err(err, err_cap, "Animation too large");
    return -3;
  }
  uint8_t *frames = (uint8_t *)malloc(fb * g->ImageCount);
  int32_t *durs = (int32_t *)malloc(sizeof(int32_t) * g->ImageCount);
  const int n = frames && durs ? composite(g, g->ImageCount, frames, durs) : -1;
  if (n <= 0) {
    free(frames);
    free(durs);
    DGifCloseFile(g, &e);
    ik_set_err(err, err_cap, "Out of memory");
    return -4;
  }
  *out_frames = frames;
  *out_durations = durs;
  *out_count = n;
  *out_w = g->SWidth;
  *out_h = g->SHeight;
  *out_loop = loop_of(g);
  DGifCloseFile(g, &e);
  return 0;
}

/* --------------------------------------------------------- encode ---- */

/* Maps one RGBA frame to palette indices. Exact palette when there are at
 * most 256 colours (255 + transparent), otherwise median cut. Returns the
 * colour map (power-of-two size, as GIF requires) and the transparent index
 * (or -1). */
static ColorMapObject *quantize(const uint8_t *rgba, int w, int h,
                                GifByteType *idx, int *transparent) {
  const size_t n = (size_t)w * h;
  int has_alpha = 0;
  for (size_t i = 0; i < n; i++) {
    if (rgba[i * 4 + 3] < 128) {
      has_alpha = 1;
      break;
    }
  }
  const int max_colors = has_alpha ? 255 : 256;
  GifColorType colors[256];
  int count = 0;

  /* Exact palette: small open-addressing table keyed by 0xRRGGBB. */
  enum { TABLE = 1024 };
  uint32_t keys[TABLE];
  int16_t vals[TABLE];
  memset(vals, -1, sizeof(vals));
  int exact = 1;
  for (size_t i = 0; i < n && exact; i++) {
    const uint8_t *p = rgba + i * 4;
    if (p[3] < 128) continue;
    const uint32_t key = ((uint32_t)p[0] << 16) | ((uint32_t)p[1] << 8) | p[2];
    uint32_t s = (key * 2654435761u) & (TABLE - 1);
    while (vals[s] >= 0 && keys[s] != key) s = (s + 1) & (TABLE - 1);
    if (vals[s] < 0) {
      if (count == max_colors) {
        exact = 0;
        break;
      }
      keys[s] = key;
      vals[s] = (int16_t)count;
      colors[count].Red = p[0];
      colors[count].Green = p[1];
      colors[count].Blue = p[2];
      count++;
    }
    idx[i] = (GifByteType)vals[s];
  }

  if (!exact) {
    GifByteType *r = (GifByteType *)malloc(n), *g = (GifByteType *)malloc(n),
                *b = (GifByteType *)malloc(n);
    if (!r || !g || !b) {
      free(r);
      free(g);
      free(b);
      return NULL;
    }
    for (size_t i = 0; i < n; i++) {
      r[i] = rgba[i * 4];
      g[i] = rgba[i * 4 + 1];
      b[i] = rgba[i * 4 + 2];
    }
    count = max_colors;
    const int ok = GifQuantizeBuffer((unsigned)w, (unsigned)h, &count, r, g, b,
                                     idx, colors) == GIF_OK;
    free(r);
    free(g);
    free(b);
    if (!ok) return NULL;
  }

  *transparent = -1;
  if (has_alpha) {
    *transparent = count;
    colors[count].Red = colors[count].Green = colors[count].Blue = 0;
    count++;
    for (size_t i = 0; i < n; i++)
      if (rgba[i * 4 + 3] < 128) idx[i] = (GifByteType)*transparent;
  }
  int size = 2;
  while (size < count) size <<= 1;
  for (int i = count; i < size; i++) colors[i] = colors[0];
  return GifMakeMapObject(size, colors);
}

static int encode_frames(const uint8_t *frames, int w, int h, int count,
                         const int32_t *durs, int loop, uint8_t **out,
                         int64_t *out_len, char *err, int cap) {
  if (!frames || !out || !out_len || count <= 0) {
    ik_set_err(err, cap, "Null pointer or no frames");
    return -1;
  }
  if (ik_check_dims(w, h, err, cap)) return -2;
  if (w > 0xFFFF || h > 0xFFFF) {
    ik_set_err(err, cap, "GIF dimensions are limited to 65535");
    return -2;
  }

  mem_out m = {NULL, 0, 0, 0};
  int e = 0;
  GifFileType *g = EGifOpen(&m, write_cb, &e);
  if (!g) {
    ik_set_err(err, cap, GifErrorString(e));
    return -3;
  }
  EGifSetGifVersion(g, true);
  int rc = 0;
  GifByteType *idx = (GifByteType *)malloc((size_t)w * h);
  if (!idx || EGifPutScreenDesc(g, w, h, 8, 0, NULL) == GIF_ERROR) rc = -4;

  if (rc == 0 && count > 1 && loop != 1) {
    /* NETSCAPE2.0 stores repeats: total plays minus one (0 = forever). */
    const int repeats = loop <= 0 ? 0 : (loop - 1 > 0xFFFF ? 0xFFFF : loop - 1);
    const GifByteType sub[3] = {1, (GifByteType)(repeats & 0xFF), (GifByteType)(repeats >> 8)};
    if (EGifPutExtensionLeader(g, APPLICATION_EXT_FUNC_CODE) == GIF_ERROR ||
        EGifPutExtensionBlock(g, 11, "NETSCAPE2.0") == GIF_ERROR ||
        EGifPutExtensionBlock(g, 3, sub) == GIF_ERROR ||
        EGifPutExtensionTrailer(g) == GIF_ERROR)
      rc = -5;
  }

  const size_t fb = (size_t)w * h * 4;
  for (int i = 0; i < count && rc == 0; i++) {
    int transparent;
    ColorMapObject *cm = quantize(frames + fb * i, w, h, idx, &transparent);
    if (!cm) {
      rc = -6;
      break;
    }
    /* Every frame is a full canvas, so clear before drawing the next one:
     * transparent pixels then really are transparent. */
    GraphicsControlBlock gcb = {count > 1 ? DISPOSE_BACKGROUND : DISPOSAL_UNSPECIFIED,
                                false, 0, transparent};
    if (durs) gcb.DelayTime = (durs[i] < 0 ? 0 : durs[i] + 5) / 10;
    GifByteType ext[4];
    const size_t ext_len = EGifGCBToExtension(&gcb, ext);
    if (EGifPutExtension(g, GRAPHICS_EXT_FUNC_CODE, (int)ext_len, ext) == GIF_ERROR ||
        EGifPutImageDesc(g, 0, 0, w, h, false, cm) == GIF_ERROR) {
      rc = -7;
    }
    for (int y = 0; y < h && rc == 0; y++)
      if (EGifPutLine(g, idx + (size_t)y * w, w) == GIF_ERROR) rc = -7;
    GifFreeMapObject(cm);
  }
  free(idx);
  const int close_ok = EGifCloseFile(g, &e) == GIF_OK;
  if (rc == 0 && (!close_ok || m.oom)) rc = -8;
  if (rc) {
    free(m.d);
    ik_set_err(err, cap, rc == -6 ? "GIF quantisation failed" : "GIF encode failed");
    return rc;
  }
  *out = m.d;
  *out_len = (int64_t)m.len;
  return 0;
}

int ik_gif_encode(const uint8_t *px, int w, int h, int stride, int pf,
                  uint8_t **out, int64_t *out_len, char *err, int err_cap) {
  if (!px) {
    ik_set_err(err, err_cap, "Null pointer");
    return -1;
  }
  if (!ik_pf_bpp(pf)) {
    ik_set_err(err, err_cap, "Unsupported pixel format for GIF");
    return -1;
  }
  if (ik_check_dims(w, h, err, err_cap)) return -2;
  uint8_t *rgba = (uint8_t *)malloc((size_t)w * h * 4);
  if (!rgba) {
    ik_set_err(err, err_cap, "Out of memory");
    return -3;
  }
  ik_pf_to_rgba(px, w, h, stride, pf, rgba);
  const int rc = encode_frames(rgba, w, h, 1, NULL, 1, out, out_len, err, err_cap);
  free(rgba);
  return rc;
}

int ik_gif_anim_encode(const uint8_t *frames, int w, int h, int count,
                       const int32_t *durs, int loop, uint8_t **out,
                       int64_t *out_len, char *err, int err_cap) {
  return encode_frames(frames, w, h, count, durs, loop, out, out_len, err, err_cap);
}

void ik_gif_free(void *p) { free(p); }
