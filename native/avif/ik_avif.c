/* AVIF codec for imagekit_ffi, on top of libavif + libaom. */
#include "ik_avif.h"

#include <stdlib.h>
#include <string.h>

#include "avif/avif.h"

#if defined(_WIN32)
#include <windows.h>
#else
#include <unistd.h>
#endif

#define IK_AVIF_DEFAULT_SPEED 6
#define IK_AVIF_MAX_FRAMES 10000

static int cpu_count(void) {
#if defined(_WIN32)
  SYSTEM_INFO si;
  GetSystemInfo(&si);
  int n = (int)si.dwNumberOfProcessors;
#else
  long n = sysconf(_SC_NPROCESSORS_ONLN);
#endif
  if (n < 1) return 1;
  return n > 16 ? 16 : (int)n;
}

static void set_avif_err(char *err, int err_cap, const char *what,
                         avifResult r, const avifDiagnostics *diag) {
  if (!err || err_cap <= 0) return;
  if (diag && diag->error[0]) {
    snprintf(err, (size_t)err_cap, "%s: %s (%s)", what, avifResultToString(r),
             diag->error);
  } else {
    snprintf(err, (size_t)err_cap, "%s: %s", what, avifResultToString(r));
  }
}

int ik_avif_version_str(uint8_t *out, int out_cap) {
  if (!out || out_cap <= 0) return -1;
  char codecs[256];
  avifCodecVersions(codecs);
  snprintf((char *)out, (size_t)out_cap, "libavif %s [%s]", avifVersion(),
           codecs);
  return 0;
}

/* Creates a decoder with limits for untrusted input and parses [d]. */
static avifDecoder *open_decoder(const uint8_t *d, int len, char *err,
                                 int err_cap, int *rc) {
  if (!d || len < 12) {
    ik_set_err(err, err_cap, "AVIF too small");
    *rc = -1;
    return NULL;
  }
  avifDecoder *dec = avifDecoderCreate();
  if (!dec) {
    ik_set_err(err, err_cap, "Out of memory");
    *rc = -7;
    return NULL;
  }
  dec->maxThreads = cpu_count();
  dec->imageSizeLimit = (uint32_t)IK_MAX_PIXELS;
  dec->imageCountLimit = IK_AVIF_MAX_FRAMES;
  dec->ignoreExif = AVIF_TRUE;
  dec->ignoreXMP = AVIF_TRUE;
  /* Real-world files often miss optional boxes (e.g. pixi). */
  dec->strictFlags = AVIF_STRICT_DISABLED;
  avifResult r = avifDecoderSetIOMemory(dec, d, (size_t)len);
  if (r == AVIF_RESULT_OK) r = avifDecoderParse(dec);
  if (r != AVIF_RESULT_OK) {
    set_avif_err(err, err_cap, "Not a valid AVIF", r, &dec->diag);
    avifDecoderDestroy(dec);
    *rc = -2;
    return NULL;
  }
  const avifImage *im = dec->image;
  if (im->width > 0x7FFFFFFF || im->height > 0x7FFFFFFF ||
      ik_check_dims((int)im->width, (int)im->height, err, err_cap)) {
    ik_set_err(err, err_cap, "Invalid AVIF dimensions");
    avifDecoderDestroy(dec);
    *rc = -3;
    return NULL;
  }
  *rc = 0;
  return dec;
}

int ik_avif_get_info(const uint8_t *d, int len, int *out_w, int *out_h,
                     char *err, int err_cap) {
  int rc;
  avifDecoder *dec = open_decoder(d, len, err, err_cap, &rc);
  if (!dec) return rc;
  if (out_w) *out_w = (int)dec->image->width;
  if (out_h) *out_h = (int)dec->image->height;
  avifDecoderDestroy(dec);
  return 0;
}

/* Converts the decoder's current image to tight 8-bit RGBA at [dst]. */
static int to_rgba(avifDecoder *dec, uint8_t *dst, int stride, char *err,
                   int err_cap) {
  avifRGBImage rgb;
  avifRGBImageSetDefaults(&rgb, dec->image);
  rgb.depth = 8;
  rgb.format = AVIF_RGB_FORMAT_RGBA;
  rgb.maxThreads = dec->maxThreads;
  rgb.pixels = dst;
  rgb.rowBytes = (uint32_t)stride;
  avifResult r = avifImageYUVToRGB(dec->image, &rgb);
  if (r != AVIF_RESULT_OK) {
    set_avif_err(err, err_cap, "AVIF color conversion failed", r, NULL);
    return -6;
  }
  return 0;
}

int ik_avif_decode(const uint8_t *d, int len, uint8_t *out, int stride, int w,
                   int h, int pf, char *err, int err_cap) {
  if (!out || !ik_pf_bpp(pf)) {
    ik_set_err(err, err_cap, "Unsupported pixel format for AVIF");
    return -4;
  }
  int rc;
  avifDecoder *dec = open_decoder(d, len, err, err_cap, &rc);
  if (!dec) return rc;
  if ((int)dec->image->width != w || (int)dec->image->height != h) {
    ik_set_err(err, err_cap, "Output size does not match the AVIF header");
    avifDecoderDestroy(dec);
    return -5;
  }
  avifResult r = avifDecoderNextImage(dec);
  if (r != AVIF_RESULT_OK) {
    set_avif_err(err, err_cap, "AVIF decode failed", r, &dec->diag);
    avifDecoderDestroy(dec);
    return -6;
  }
  const int direct = pf == IK_PF_RGBA && (stride <= 0 || stride == w * 4);
  uint8_t *rgba = direct ? out : (uint8_t *)malloc((size_t)w * h * 4);
  if (!rgba) {
    ik_set_err(err, err_cap, "Out of memory");
    avifDecoderDestroy(dec);
    return -7;
  }
  rc = to_rgba(dec, rgba, w * 4, err, err_cap);
  if (rc == 0 && !direct) ik_rgba_to_pf(rgba, w, h, out, stride, pf);
  if (!direct) free(rgba);
  avifDecoderDestroy(dec);
  return rc;
}

/* Whether every pixel of [px] (format [pf], which has alpha) is opaque. */
static int all_opaque(const uint8_t *px, int w, int h, int stride, int pf) {
  const int ai = (pf == IK_PF_ARGB || pf == IK_PF_ABGR) ? 0 : 3;
  for (int y = 0; y < h; y++) {
    const uint8_t *s = px + (size_t)y * stride + ai;
    for (int x = 0; x < w; x++, s += 4)
      if (*s != 255) return 0;
  }
  return 1;
}

/* Fills [im] (already created with the right format) from [px]. An alpha
 * plane is written when [want_alpha] is 1; -1 decides from the pixels (only
 * when some pixel is not opaque). */
static avifResult load_pixels(avifImage *im, const uint8_t *px, int stride,
                              int pf, int want_alpha, uint8_t **scratch) {
  const int w = (int)im->width, h = (int)im->height;
  const int alpha =
      ik_pf_has_alpha(pf) &&
      (want_alpha < 0 ? !all_opaque(px, w, h, stride, pf) : want_alpha);
  avifRGBImage rgb;
  avifRGBImageSetDefaults(&rgb, im);
  rgb.depth = 8;
  rgb.ignoreAlpha = alpha ? AVIF_FALSE : AVIF_TRUE;
  if ((pf == IK_PF_RGBA || pf == IK_PF_RGB) || pf == IK_PF_BGRA ||
      pf == IK_PF_BGR || pf == IK_PF_ARGB || pf == IK_PF_ABGR) {
    switch (pf) {
      case IK_PF_RGBA: rgb.format = AVIF_RGB_FORMAT_RGBA; break;
      case IK_PF_RGB: rgb.format = AVIF_RGB_FORMAT_RGB; break;
      case IK_PF_BGRA: rgb.format = AVIF_RGB_FORMAT_BGRA; break;
      case IK_PF_BGR: rgb.format = AVIF_RGB_FORMAT_BGR; break;
      case IK_PF_ARGB: rgb.format = AVIF_RGB_FORMAT_ARGB; break;
      case IK_PF_ABGR: rgb.format = AVIF_RGB_FORMAT_ABGR; break;
    }
    rgb.pixels = (uint8_t *)px;
    rgb.rowBytes = (uint32_t)stride;
  } else {
    /* X formats and gray: expand to RGBA (alpha 255, ignored). */
    *scratch = (uint8_t *)malloc((size_t)w * h * 4);
    if (!*scratch) return AVIF_RESULT_OUT_OF_MEMORY;
    ik_pf_to_rgba(px, w, h, stride, pf, *scratch);
    rgb.format = AVIF_RGB_FORMAT_RGBA;
    rgb.pixels = *scratch;
    rgb.rowBytes = (uint32_t)w * 4;
  }
  return avifImageRGBToYUV(im, &rgb);
}

static avifImage *make_image(int w, int h, int pf, int quality,
                             int subsampling) {
  const int lossless = quality >= 100;
  avifPixelFormat fmt;
  if (pf == IK_PF_GRAY) {
    fmt = AVIF_PIXEL_FORMAT_YUV400;
  } else if (lossless) {
    fmt = AVIF_PIXEL_FORMAT_YUV444;
  } else {
    switch (subsampling) {
      case 1: fmt = AVIF_PIXEL_FORMAT_YUV422; break;
      case 2: fmt = AVIF_PIXEL_FORMAT_YUV420; break;
      default: fmt = AVIF_PIXEL_FORMAT_YUV444; break;
    }
  }
  avifImage *im = avifImageCreate((uint32_t)w, (uint32_t)h, 8, fmt);
  if (!im) return NULL;
  im->yuvRange = AVIF_RANGE_FULL;
  im->colorPrimaries = AVIF_COLOR_PRIMARIES_BT709;
  im->transferCharacteristics = AVIF_TRANSFER_CHARACTERISTICS_SRGB;
  im->matrixCoefficients = (lossless && fmt == AVIF_PIXEL_FORMAT_YUV444)
                               ? AVIF_MATRIX_COEFFICIENTS_IDENTITY
                               : AVIF_MATRIX_COEFFICIENTS_BT601;
  return im;
}

static avifEncoder *make_encoder(int quality, int speed, int threads) {
  avifEncoder *enc = avifEncoderCreate();
  if (!enc) return NULL;
  if (quality < 0) quality = 0;
  if (quality > 100) quality = 100;
  enc->quality = quality;
  enc->qualityAlpha = quality;
  enc->speed = speed < 0 ? IK_AVIF_DEFAULT_SPEED : (speed > 10 ? 10 : speed);
  enc->maxThreads = threads > 0 ? threads : cpu_count();
  enc->codecChoice = AVIF_CODEC_CHOICE_AOM;
  return enc;
}

static int finish(avifEncoder *enc, uint8_t **out, int64_t *out_len,
                  char *err, int err_cap) {
  avifRWData raw = AVIF_DATA_EMPTY;
  avifResult r = avifEncoderFinish(enc, &raw);
  if (r != AVIF_RESULT_OK) {
    set_avif_err(err, err_cap, "AVIF encode failed", r, &enc->diag);
    avifRWDataFree(&raw);
    return -6;
  }
  uint8_t *buf = (uint8_t *)malloc(raw.size ? raw.size : 1);
  if (!buf) {
    avifRWDataFree(&raw);
    ik_set_err(err, err_cap, "Out of memory");
    return -7;
  }
  memcpy(buf, raw.data, raw.size);
  *out = buf;
  *out_len = (int64_t)raw.size;
  avifRWDataFree(&raw);
  return 0;
}

int ik_avif_encode(const uint8_t *px, int w, int h, int stride, int pf,
                   int quality, int subsampling, int speed, int threads,
                   uint8_t **out, int64_t *out_len, char *err, int err_cap) {
  if (!px || !out || !out_len) {
    ik_set_err(err, err_cap, "Null pointer");
    return -1;
  }
  if (ik_check_dims(w, h, err, err_cap)) return -2;
  const int bpp = ik_pf_bpp(pf);
  if (!bpp) {
    ik_set_err(err, err_cap, "Unsupported pixel format for AVIF");
    return -3;
  }
  if (stride <= 0) stride = w * bpp;

  int rc = 0;
  uint8_t *scratch = NULL;
  avifEncoder *enc = NULL;
  avifImage *im = make_image(w, h, pf, quality, subsampling);
  if (!im) {
    ik_set_err(err, err_cap, "Out of memory");
    return -7;
  }
  avifResult r = load_pixels(im, px, stride, pf, -1, &scratch);
  if (r != AVIF_RESULT_OK) {
    set_avif_err(err, err_cap, "AVIF color conversion failed", r, NULL);
    rc = -6;
    goto done;
  }
  enc = make_encoder(quality, speed, threads);
  if (!enc) {
    ik_set_err(err, err_cap, "Out of memory");
    rc = -7;
    goto done;
  }
  r = avifEncoderAddImage(enc, im, 1, AVIF_ADD_IMAGE_FLAG_SINGLE);
  if (r != AVIF_RESULT_OK) {
    set_avif_err(err, err_cap, "AVIF encode failed", r, &enc->diag);
    rc = -6;
    goto done;
  }
  rc = finish(enc, out, out_len, err, err_cap);
done:
  if (enc) avifEncoderDestroy(enc);
  avifImageDestroy(im);
  free(scratch);
  return rc;
}

int ik_avif_anim_decode(const uint8_t *d, int len, uint8_t **out_frames,
                        int32_t **out_durations, int *out_count, int *out_w,
                        int *out_h, int *out_loop, char *err, int err_cap) {
  if (!out_frames || !out_durations || !out_count || !out_w || !out_h ||
      !out_loop) {
    ik_set_err(err, err_cap, "Null pointer");
    return -1;
  }
  int rc;
  avifDecoder *dec = open_decoder(d, len, err, err_cap, &rc);
  if (!dec) return rc;
  const int w = (int)dec->image->width, h = (int)dec->image->height;
  int n = dec->imageCount > 0 ? dec->imageCount : 1;
  const uint64_t frame = (uint64_t)w * (uint64_t)h * 4;
  if ((uint64_t)n * (uint64_t)w * (uint64_t)h > IK_MAX_PIXELS) {
    ik_set_err(err, err_cap, "Animation too large");
    avifDecoderDestroy(dec);
    return -3;
  }
  uint8_t *frames = (uint8_t *)malloc((size_t)(frame * (uint64_t)n));
  int32_t *durs = (int32_t *)malloc(sizeof(int32_t) * (size_t)n);
  if (!frames || !durs) {
    free(frames);
    free(durs);
    ik_set_err(err, err_cap, "Out of memory");
    avifDecoderDestroy(dec);
    return -7;
  }
  int got = 0;
  for (; got < n; got++) {
    avifResult r = avifDecoderNextImage(dec);
    if (r == AVIF_RESULT_NO_IMAGES_REMAINING) break;
    if (r != AVIF_RESULT_OK) {
      set_avif_err(err, err_cap, "AVIF decode failed", r, &dec->diag);
      rc = -6;
      break;
    }
    if ((int)dec->image->width != w || (int)dec->image->height != h) {
      ik_set_err(err, err_cap, "AVIF frames differ in size");
      rc = -6;
      break;
    }
    rc = to_rgba(dec, frames + frame * (uint64_t)got, w * 4, err, err_cap);
    if (rc) break;
    double ms = dec->imageTiming.duration * 1000.0;
    durs[got] = ms < 0 ? 0 : (ms > 2147483647.0 ? 2147483647 : (int32_t)(ms + 0.5));
  }
  if (rc == 0 && got == 0) {
    ik_set_err(err, err_cap, "AVIF has no frames");
    rc = -6;
  }
  if (rc) {
    free(frames);
    free(durs);
    avifDecoderDestroy(dec);
    return rc;
  }
  const int rep = dec->repetitionCount;
  *out_loop = (rep < 0 || rep >= 0x7FFFFFFF) ? 0 : rep + 1;
  *out_frames = frames;
  *out_durations = durs;
  *out_count = got;
  *out_w = w;
  *out_h = h;
  avifDecoderDestroy(dec);
  return 0;
}

int ik_avif_anim_encode(const uint8_t *frames, int w, int h, int count,
                        const int32_t *durations_ms, int loop_count,
                        int quality, int speed, int threads, uint8_t **out,
                        int64_t *out_len, char *err, int err_cap) {
  if (!frames || !durations_ms || !out || !out_len) {
    ik_set_err(err, err_cap, "Null pointer");
    return -1;
  }
  if (ik_check_dims(w, h, err, err_cap)) return -2;
  if (count <= 0 || count > IK_AVIF_MAX_FRAMES) {
    ik_set_err(err, err_cap, "Invalid frame count");
    return -2;
  }
  avifEncoder *enc = make_encoder(quality, speed, threads);
  if (!enc) {
    ik_set_err(err, err_cap, "Out of memory");
    return -7;
  }
  enc->timescale = 1000; /* durations in ms */
  enc->repetitionCount =
      loop_count <= 0 ? AVIF_REPETITION_COUNT_INFINITE : loop_count - 1;
  /* Keyframes now and then so players can seek. */
  enc->keyframeInterval = 30;

  int rc = 0;
  const size_t frame = (size_t)w * (size_t)h * 4;
  /* Every frame of a sequence must agree on having an alpha plane. */
  int alpha = 0;
  for (int i = 0; i < count && !alpha; i++)
    alpha = !all_opaque(frames + frame * (size_t)i, w, h, w * 4, IK_PF_RGBA);
  for (int i = 0; i < count && rc == 0; i++) {
    avifImage *im = make_image(w, h, IK_PF_RGBA, quality, 2);
    uint8_t *scratch = NULL;
    if (!im) {
      ik_set_err(err, err_cap, "Out of memory");
      rc = -7;
      break;
    }
    avifResult r =
        load_pixels(im, frames + frame * (size_t)i, w * 4, IK_PF_RGBA,
                    alpha, &scratch);
    if (r == AVIF_RESULT_OK) {
      const uint64_t dur = durations_ms[i] > 0 ? (uint64_t)durations_ms[i] : 1;
      r = avifEncoderAddImage(enc, im, dur, AVIF_ADD_IMAGE_FLAG_NONE);
      if (r != AVIF_RESULT_OK) {
        set_avif_err(err, err_cap, "AVIF encode failed", r, &enc->diag);
        rc = -6;
      }
    } else {
      set_avif_err(err, err_cap, "AVIF color conversion failed", r, NULL);
      rc = -6;
    }
    avifImageDestroy(im);
    free(scratch);
  }
  if (rc == 0) rc = finish(enc, out, out_len, err, err_cap);
  avifEncoderDestroy(enc);
  return rc;
}

void ik_avif_free(void *p) { free(p); }
