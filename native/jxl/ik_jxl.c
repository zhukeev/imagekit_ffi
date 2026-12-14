/* JPEG XL codec for imagekit_ffi, on top of libjxl. */
#include "ik_jxl.h"

#include <stdlib.h>
#include <string.h>

#include "jxl/decode.h"
#include "jxl/encode.h"
#include "jxl/thread_parallel_runner.h"

#define IK_JXL_MAX_FRAMES 10000
#define IK_JXL_MAX_THREADS 16

/* ------------------------------------------------------------------ helpers */

static void *make_runner(int threads) {
  if (threads == 1) return NULL;
  size_t n = threads > 0 ? (size_t)threads
                         : JxlThreadParallelRunnerDefaultNumWorkerThreads();
  if (n > IK_JXL_MAX_THREADS) n = IK_JXL_MAX_THREADS;
  if (n < 2) return NULL;
  return JxlThreadParallelRunnerCreate(NULL, n);
}

static const char *enc_error(JxlEncoder *enc) {
  switch (JxlEncoderGetError(enc)) {
    case JXL_ENC_ERR_OOM: return "out of memory";
    case JXL_ENC_ERR_JBRD: return "JPEG cannot be recompressed losslessly";
    case JXL_ENC_ERR_BAD_INPUT: return "bad input";
    case JXL_ENC_ERR_NOT_SUPPORTED: return "not supported";
    case JXL_ENC_ERR_API_USAGE: return "API usage error";
    default: return "encoder error";
  }
}

static void set_enc_err(char *err, int err_cap, JxlEncoder *enc) {
  if (!err || err_cap <= 0) return;
  snprintf(err, (size_t)err_cap, "JPEG XL encode failed: %s", enc_error(enc));
}

/* Drains the encoder into a malloc'd buffer. */
static int drain(JxlEncoder *enc, uint8_t **out, int64_t *out_len, char *err,
                 int err_cap) {
  size_t cap = 64 * 1024;
  uint8_t *buf = (uint8_t *)malloc(cap);
  if (!buf) {
    ik_set_err(err, err_cap, "Out of memory");
    return -7;
  }
  uint8_t *next = buf;
  size_t avail = cap;
  JxlEncoderStatus st;
  while ((st = JxlEncoderProcessOutput(enc, &next, &avail)) ==
         JXL_ENC_NEED_MORE_OUTPUT) {
    const size_t used = (size_t)(next - buf);
    cap *= 2;
    uint8_t *nb = (uint8_t *)realloc(buf, cap);
    if (!nb) {
      free(buf);
      ik_set_err(err, err_cap, "Out of memory");
      return -7;
    }
    buf = nb;
    next = buf + used;
    avail = cap - used;
  }
  if (st != JXL_ENC_SUCCESS) {
    free(buf);
    set_enc_err(err, err_cap, enc);
    return -6;
  }
  *out = buf;
  *out_len = (int64_t)(next - buf);
  return 0;
}

static int all_opaque(const uint8_t *px, int w, int h, int stride, int pf) {
  if (!ik_pf_has_alpha(pf)) return 1;
  const int ai = (pf == IK_PF_ARGB || pf == IK_PF_ABGR) ? 0 : 3;
  for (int y = 0; y < h; y++) {
    const uint8_t *s = px + (size_t)y * stride + ai;
    for (int x = 0; x < w; x++, s += 4)
      if (*s != 255) return 0;
  }
  return 1;
}

/* Packs [px] into tight 1 (gray), 3 (RGB) or 4 (RGBA) channel rows. */
static void pack(const uint8_t *px, int w, int h, int stride, int pf,
                 int channels, uint8_t *dst) {
  const int bpp = ik_pf_bpp(pf);
  uint8_t rgba[4];
  for (int y = 0; y < h; y++) {
    const uint8_t *s = px + (size_t)y * stride;
    uint8_t *d = dst + (size_t)y * w * channels;
    if ((channels == 4 && pf == IK_PF_RGBA) ||
        (channels == 3 && pf == IK_PF_RGB) ||
        (channels == 1 && pf == IK_PF_GRAY)) {
      memcpy(d, s, (size_t)w * channels);
      continue;
    }
    for (int x = 0; x < w; x++, d += channels) {
      ik_read_px(s + (size_t)x * bpp, pf, rgba);
      if (channels == 1) {
        d[0] = rgba[0];
      } else {
        d[0] = rgba[0];
        d[1] = rgba[1];
        d[2] = rgba[2];
        if (channels == 4) d[3] = rgba[3];
      }
    }
  }
}

/* Sets up basic info + colour + frame settings shared by still/animation. */
static JxlEncoderFrameSettings *setup_encoder(JxlEncoder *enc, int w, int h,
                                              int channels, int quality,
                                              int effort, int animated,
                                              int loop_count) {
  const int lossless = quality >= 100;
  JxlBasicInfo info;
  JxlEncoderInitBasicInfo(&info);
  info.xsize = (uint32_t)w;
  info.ysize = (uint32_t)h;
  info.bits_per_sample = 8;
  info.exponent_bits_per_sample = 0;
  info.num_color_channels = channels >= 3 ? 3 : 1;
  info.alpha_bits = (channels == 4) ? 8 : 0;
  info.num_extra_channels = (channels == 4) ? 1 : 0;
  info.uses_original_profile = lossless ? JXL_TRUE : JXL_FALSE;
  if (animated) {
    info.have_animation = JXL_TRUE;
    info.animation.tps_numerator = 1000; /* ticks are milliseconds */
    info.animation.tps_denominator = 1;
    info.animation.num_loops = loop_count > 0 ? (uint32_t)loop_count : 0;
  }
  if (JxlEncoderSetBasicInfo(enc, &info) != JXL_ENC_SUCCESS) return NULL;

  JxlColorEncoding color;
  JxlColorEncodingSetToSRGB(&color, channels < 3 ? JXL_TRUE : JXL_FALSE);
  if (JxlEncoderSetColorEncoding(enc, &color) != JXL_ENC_SUCCESS) return NULL;

  JxlEncoderFrameSettings *fs = JxlEncoderFrameSettingsCreate(enc, NULL);
  if (!fs) return NULL;
  if (effort > 0) {
    if (effort > 10) effort = 10;
    JxlEncoderFrameSettingsSetOption(fs, JXL_ENC_FRAME_SETTING_EFFORT, effort);
  }
  if (lossless) {
    JxlEncoderSetFrameDistance(fs, 0.0f);
    if (JxlEncoderSetFrameLossless(fs, JXL_TRUE) != JXL_ENC_SUCCESS)
      return NULL;
  } else {
    if (quality < 0) quality = 0;
    JxlEncoderSetFrameDistance(fs, JxlEncoderDistanceFromQuality((float)quality));
  }
  return fs;
}

/* ------------------------------------------------------------------ decoder */

enum { MODE_INFO, MODE_FIRST, MODE_ALL };

typedef struct {
  int mode;
  int w, h;
  uint8_t *first; /* MODE_FIRST: caller's RGBA buffer */
  /* MODE_ALL */
  uint8_t *frames;
  int32_t *durs;
  int count, cap;
  uint32_t tps_num, tps_den, loops;
  uint32_t pending_ms;
} dec_ctx;

static int run_decoder(const uint8_t *d, int len, dec_ctx *c, int threads,
                       char *err, int err_cap) {
  if (!d || len < 2) {
    ik_set_err(err, err_cap, "JPEG XL too small");
    return -1;
  }
  const JxlSignature sig = JxlSignatureCheck(d, (size_t)len);
  if (sig != JXL_SIG_CODESTREAM && sig != JXL_SIG_CONTAINER) {
    ik_set_err(err, err_cap, "Not a JPEG XL image");
    return -2;
  }
  JxlDecoder *dec = JxlDecoderCreate(NULL);
  if (!dec) {
    ik_set_err(err, err_cap, "Out of memory");
    return -7;
  }
  void *runner = c->mode == MODE_INFO ? NULL : make_runner(threads);
  if (runner) JxlDecoderSetParallelRunner(dec, JxlThreadParallelRunner, runner);

  int events = JXL_DEC_BASIC_INFO;
  if (c->mode != MODE_INFO) events |= JXL_DEC_COLOR_ENCODING | JXL_DEC_FULL_IMAGE;
  if (c->mode == MODE_ALL) events |= JXL_DEC_FRAME;
  int rc = 0;
  if (JxlDecoderSubscribeEvents(dec, events) != JXL_DEC_SUCCESS ||
      JxlDecoderSetUnpremultiplyAlpha(dec, JXL_TRUE) != JXL_DEC_SUCCESS ||
      JxlDecoderSetInput(dec, d, (size_t)len) != JXL_DEC_SUCCESS) {
    ik_set_err(err, err_cap, "JPEG XL decoder setup failed");
    rc = -6;
    goto done;
  }
  JxlDecoderCloseInput(dec);

  const JxlPixelFormat fmt = {4, JXL_TYPE_UINT8, JXL_NATIVE_ENDIAN, 0};
  JxlBasicInfo info;
  for (;;) {
    const JxlDecoderStatus st = JxlDecoderProcessInput(dec);
    if (st == JXL_DEC_ERROR) {
      ik_set_err(err, err_cap, "Invalid JPEG XL data");
      rc = -6;
      goto done;
    }
    if (st == JXL_DEC_NEED_MORE_INPUT) {
      ik_set_err(err, err_cap, "Truncated JPEG XL data");
      rc = -6;
      goto done;
    }
    if (st == JXL_DEC_SUCCESS) break;
    if (st == JXL_DEC_BASIC_INFO) {
      if (JxlDecoderGetBasicInfo(dec, &info) != JXL_DEC_SUCCESS ||
          info.xsize > 0x7FFFFFFF || info.ysize > 0x7FFFFFFF ||
          ik_check_dims((int)info.xsize, (int)info.ysize, err, err_cap)) {
        ik_set_err(err, err_cap, "Invalid JPEG XL dimensions");
        rc = -3;
        goto done;
      }
      if (c->mode == MODE_FIRST &&
          ((int)info.xsize != c->w || (int)info.ysize != c->h)) {
        ik_set_err(err, err_cap, "Output size does not match the JPEG XL header");
        rc = -5;
        goto done;
      }
      c->w = (int)info.xsize;
      c->h = (int)info.ysize;
      if (info.have_animation) {
        c->tps_num = info.animation.tps_numerator;
        c->tps_den = info.animation.tps_denominator;
        c->loops = info.animation.num_loops;
      }
      if (c->mode == MODE_INFO) break;
    } else if (st == JXL_DEC_COLOR_ENCODING) {
      /* Lossy images are stored as XYB: ask for sRGB pixels. */
      if (!info.uses_original_profile) {
        JxlColorEncoding srgb;
        JxlColorEncodingSetToSRGB(&srgb, info.num_color_channels == 1);
        JxlDecoderSetPreferredColorProfile(dec, &srgb);
      }
    } else if (st == JXL_DEC_FRAME) {
      JxlFrameHeader fh;
      c->pending_ms = 0;
      if (JxlDecoderGetFrameHeader(dec, &fh) == JXL_DEC_SUCCESS &&
          c->tps_num > 0) {
        const double ms =
            (double)fh.duration * 1000.0 * c->tps_den / c->tps_num;
        c->pending_ms = ms > 2147483647.0 ? 2147483647u : (uint32_t)(ms + 0.5);
      }
    } else if (st == JXL_DEC_NEED_IMAGE_OUT_BUFFER) {
      size_t need = 0;
      const size_t frame = (size_t)c->w * (size_t)c->h * 4;
      if (JxlDecoderImageOutBufferSize(dec, &fmt, &need) != JXL_DEC_SUCCESS ||
          need != frame) {
        ik_set_err(err, err_cap, "Unexpected JPEG XL output size");
        rc = -6;
        goto done;
      }
      uint8_t *dst;
      if (c->mode == MODE_FIRST) {
        dst = c->first;
      } else {
        if (c->count >= IK_JXL_MAX_FRAMES ||
            (uint64_t)(c->count + 1) * c->w * c->h > IK_MAX_PIXELS) {
          ik_set_err(err, err_cap, "Animation too large");
          rc = -3;
          goto done;
        }
        if (c->count == c->cap) {
          const int ncap = c->cap ? c->cap * 2 : 8;
          uint8_t *nf = (uint8_t *)realloc(c->frames, frame * (size_t)ncap);
          if (!nf) {
            ik_set_err(err, err_cap, "Out of memory");
            rc = -7;
            goto done;
          }
          c->frames = nf;
          int32_t *nd = (int32_t *)realloc(c->durs, sizeof(int32_t) * (size_t)ncap);
          if (!nd) {
            ik_set_err(err, err_cap, "Out of memory");
            rc = -7;
            goto done;
          }
          c->durs = nd;
          c->cap = ncap;
        }
        dst = c->frames + frame * (size_t)c->count;
      }
      if (JxlDecoderSetImageOutBuffer(dec, &fmt, dst, frame) != JXL_DEC_SUCCESS) {
        ik_set_err(err, err_cap, "JPEG XL decoder rejected the output buffer");
        rc = -6;
        goto done;
      }
    } else if (st == JXL_DEC_FULL_IMAGE) {
      if (c->mode == MODE_FIRST) break;
      c->durs[c->count++] = (int32_t)c->pending_ms;
    }
  }
done:
  JxlDecoderDestroy(dec);
  if (runner) JxlThreadParallelRunnerDestroy(runner);
  return rc;
}

/* ------------------------------------------------------------------- public */

int ik_jxl_version_str(uint8_t *out, int out_cap) {
  if (!out || out_cap <= 0) return -1;
  const uint32_t v = JxlDecoderVersion();
  snprintf((char *)out, (size_t)out_cap, "libjxl %u.%u.%u", v / 1000000,
           (v / 1000) % 1000, v % 1000);
  return 0;
}

int ik_jxl_get_info(const uint8_t *d, int len, int *out_w, int *out_h,
                    char *err, int err_cap) {
  dec_ctx c;
  memset(&c, 0, sizeof c);
  c.mode = MODE_INFO;
  int rc = run_decoder(d, len, &c, 1, err, err_cap);
  if (rc) return rc;
  if (out_w) *out_w = c.w;
  if (out_h) *out_h = c.h;
  return 0;
}

int ik_jxl_decode(const uint8_t *d, int len, uint8_t *out, int stride, int w,
                  int h, int pf, char *err, int err_cap) {
  if (!out || !ik_pf_bpp(pf)) {
    ik_set_err(err, err_cap, "Unsupported pixel format for JPEG XL");
    return -4;
  }
  if (ik_check_dims(w, h, err, err_cap)) return -5;
  const int direct = pf == IK_PF_RGBA && (stride <= 0 || stride == w * 4);
  uint8_t *rgba = direct ? out : (uint8_t *)malloc((size_t)w * h * 4);
  if (!rgba) {
    ik_set_err(err, err_cap, "Out of memory");
    return -7;
  }
  dec_ctx c;
  memset(&c, 0, sizeof c);
  c.mode = MODE_FIRST;
  c.w = w;
  c.h = h;
  c.first = rgba;
  int rc = run_decoder(d, len, &c, 0, err, err_cap);
  if (rc == 0 && !direct) ik_rgba_to_pf(rgba, w, h, out, stride, pf);
  if (!direct) free(rgba);
  return rc;
}

int ik_jxl_encode(const uint8_t *px, int w, int h, int stride, int pf,
                  int quality, int effort, int threads, uint8_t **out,
                  int64_t *out_len, char *err, int err_cap) {
  if (!px || !out || !out_len) {
    ik_set_err(err, err_cap, "Null pointer");
    return -1;
  }
  if (ik_check_dims(w, h, err, err_cap)) return -2;
  const int bpp = ik_pf_bpp(pf);
  if (!bpp) {
    ik_set_err(err, err_cap, "Unsupported pixel format for JPEG XL");
    return -3;
  }
  if (stride <= 0) stride = w * bpp;
  const int channels = pf == IK_PF_GRAY ? 1
                       : all_opaque(px, w, h, stride, pf) ? 3
                                                           : 4;
  uint8_t *tight = (uint8_t *)malloc((size_t)w * h * channels);
  if (!tight) {
    ik_set_err(err, err_cap, "Out of memory");
    return -7;
  }
  pack(px, w, h, stride, pf, channels, tight);

  int rc = 0;
  void *runner = NULL;
  JxlEncoder *enc = JxlEncoderCreate(NULL);
  if (!enc) {
    free(tight);
    ik_set_err(err, err_cap, "Out of memory");
    return -7;
  }
  runner = make_runner(threads);
  if (runner) JxlEncoderSetParallelRunner(enc, JxlThreadParallelRunner, runner);
  JxlEncoderFrameSettings *fs =
      setup_encoder(enc, w, h, channels, quality, effort, 0, 0);
  const JxlPixelFormat fmt = {(uint32_t)channels, JXL_TYPE_UINT8,
                              JXL_NATIVE_ENDIAN, 0};
  if (!fs || JxlEncoderAddImageFrame(fs, &fmt, tight,
                                     (size_t)w * h * channels) !=
                 JXL_ENC_SUCCESS) {
    set_enc_err(err, err_cap, enc);
    rc = -6;
  } else {
    JxlEncoderCloseInput(enc);
    rc = drain(enc, out, out_len, err, err_cap);
  }
  JxlEncoderDestroy(enc);
  if (runner) JxlThreadParallelRunnerDestroy(runner);
  free(tight);
  return rc;
}

int ik_jxl_anim_decode(const uint8_t *d, int len, uint8_t **out_frames,
                       int32_t **out_durations, int *out_count, int *out_w,
                       int *out_h, int *out_loop, char *err, int err_cap) {
  if (!out_frames || !out_durations || !out_count || !out_w || !out_h ||
      !out_loop) {
    ik_set_err(err, err_cap, "Null pointer");
    return -1;
  }
  dec_ctx c;
  memset(&c, 0, sizeof c);
  c.mode = MODE_ALL;
  int rc = run_decoder(d, len, &c, 0, err, err_cap);
  if (rc == 0 && c.count == 0) {
    ik_set_err(err, err_cap, "JPEG XL has no frames");
    rc = -6;
  }
  if (rc) {
    free(c.frames);
    free(c.durs);
    return rc;
  }
  *out_frames = c.frames;
  *out_durations = c.durs;
  *out_count = c.count;
  *out_w = c.w;
  *out_h = c.h;
  *out_loop = c.loops > 0x7FFFFFFF ? 0 : (int)c.loops;
  return 0;
}

int ik_jxl_anim_encode(const uint8_t *frames, int w, int h, int count,
                       const int32_t *durations_ms, int loop_count,
                       int quality, int effort, int threads, uint8_t **out,
                       int64_t *out_len, char *err, int err_cap) {
  if (!frames || !durations_ms || !out || !out_len) {
    ik_set_err(err, err_cap, "Null pointer");
    return -1;
  }
  if (ik_check_dims(w, h, err, err_cap)) return -2;
  if (count <= 0 || count > IK_JXL_MAX_FRAMES) {
    ik_set_err(err, err_cap, "Invalid frame count");
    return -2;
  }
  const size_t frame = (size_t)w * (size_t)h * 4;
  int channels = 3;
  for (int i = 0; i < count && channels == 3; i++)
    if (!all_opaque(frames + frame * (size_t)i, w, h, w * 4, IK_PF_RGBA))
      channels = 4;

  JxlEncoder *enc = JxlEncoderCreate(NULL);
  uint8_t *tight = (uint8_t *)malloc((size_t)w * h * channels);
  if (!enc || !tight) {
    if (enc) JxlEncoderDestroy(enc);
    free(tight);
    ik_set_err(err, err_cap, "Out of memory");
    return -7;
  }
  void *runner = make_runner(threads);
  if (runner) JxlEncoderSetParallelRunner(enc, JxlThreadParallelRunner, runner);
  int rc = 0;
  JxlEncoderFrameSettings *fs =
      setup_encoder(enc, w, h, channels, quality, effort, 1, loop_count);
  if (!fs) {
    set_enc_err(err, err_cap, enc);
    rc = -6;
  }
  const JxlPixelFormat fmt = {(uint32_t)channels, JXL_TYPE_UINT8,
                              JXL_NATIVE_ENDIAN, 0};
  for (int i = 0; i < count && rc == 0; i++) {
    JxlFrameHeader fh;
    JxlEncoderInitFrameHeader(&fh);
    fh.duration = durations_ms[i] > 0 ? (uint32_t)durations_ms[i] : 0;
    pack(frames + frame * (size_t)i, w, h, w * 4, IK_PF_RGBA, channels, tight);
    if (JxlEncoderSetFrameHeader(fs, &fh) != JXL_ENC_SUCCESS ||
        JxlEncoderAddImageFrame(fs, &fmt, tight, (size_t)w * h * channels) !=
            JXL_ENC_SUCCESS) {
      set_enc_err(err, err_cap, enc);
      rc = -6;
    }
  }
  if (rc == 0) {
    JxlEncoderCloseInput(enc);
    rc = drain(enc, out, out_len, err, err_cap);
  }
  JxlEncoderDestroy(enc);
  if (runner) JxlThreadParallelRunnerDestroy(runner);
  free(tight);
  return rc;
}

int ik_jxl_from_jpeg(const uint8_t *jpeg, int jpeg_len, int effort,
                     int threads, uint8_t **out, int64_t *out_len, char *err,
                     int err_cap) {
  if (!jpeg || jpeg_len < 4 || !out || !out_len) {
    ik_set_err(err, err_cap, "Null pointer or empty input");
    return -1;
  }
  if (jpeg[0] != 0xFF || jpeg[1] != 0xD8) {
    ik_set_err(err, err_cap, "Not a JPEG");
    return -2;
  }
  JxlEncoder *enc = JxlEncoderCreate(NULL);
  if (!enc) {
    ik_set_err(err, err_cap, "Out of memory");
    return -7;
  }
  void *runner = make_runner(threads);
  if (runner) JxlEncoderSetParallelRunner(enc, JxlThreadParallelRunner, runner);
  int rc = 0;
  JxlEncoderFrameSettings *fs = JxlEncoderFrameSettingsCreate(enc, NULL);
  if (fs && effort > 0)
    JxlEncoderFrameSettingsSetOption(fs, JXL_ENC_FRAME_SETTING_EFFORT,
                                     effort > 10 ? 10 : effort);
  if (!fs || JxlEncoderStoreJPEGMetadata(enc, JXL_TRUE) != JXL_ENC_SUCCESS ||
      JxlEncoderAddJPEGFrame(fs, jpeg, (size_t)jpeg_len) != JXL_ENC_SUCCESS) {
    set_enc_err(err, err_cap, enc);
    rc = -6;
  } else {
    JxlEncoderCloseInput(enc);
    rc = drain(enc, out, out_len, err, err_cap);
  }
  JxlEncoderDestroy(enc);
  if (runner) JxlThreadParallelRunnerDestroy(runner);
  return rc;
}

int ik_jxl_to_jpeg(const uint8_t *d, int len, uint8_t **out, int64_t *out_len,
                   char *err, int err_cap) {
  if (!d || len < 2 || !out || !out_len) {
    ik_set_err(err, err_cap, "Null pointer or empty input");
    return -1;
  }
  const JxlSignature sig = JxlSignatureCheck(d, (size_t)len);
  if (sig != JXL_SIG_CODESTREAM && sig != JXL_SIG_CONTAINER) {
    ik_set_err(err, err_cap, "Not a JPEG XL image");
    return -2;
  }
  JxlDecoder *dec = JxlDecoderCreate(NULL);
  if (!dec) {
    ik_set_err(err, err_cap, "Out of memory");
    return -7;
  }
  int rc = 0, have_jpeg = 0;
  size_t cap = 64 * 1024, used = 0, chunk = 0;
  uint8_t *buf = NULL;
  if (JxlDecoderSubscribeEvents(dec, JXL_DEC_JPEG_RECONSTRUCTION |
                                         JXL_DEC_FULL_IMAGE) !=
          JXL_DEC_SUCCESS ||
      JxlDecoderSetInput(dec, d, (size_t)len) != JXL_DEC_SUCCESS) {
    ik_set_err(err, err_cap, "JPEG XL decoder setup failed");
    rc = -6;
    goto done;
  }
  JxlDecoderCloseInput(dec);
  for (;;) {
    const JxlDecoderStatus st = JxlDecoderProcessInput(dec);
    if (st == JXL_DEC_ERROR || st == JXL_DEC_NEED_MORE_INPUT) {
      ik_set_err(err, err_cap, st == JXL_DEC_ERROR ? "Invalid JPEG XL data"
                                                   : "Truncated JPEG XL data");
      rc = -6;
      goto done;
    }
    if (st == JXL_DEC_JPEG_RECONSTRUCTION) {
      have_jpeg = 1;
      buf = (uint8_t *)malloc(cap);
      if (!buf) {
        ik_set_err(err, err_cap, "Out of memory");
        rc = -7;
        goto done;
      }
      chunk = cap;
      JxlDecoderSetJPEGBuffer(dec, buf, chunk);
    } else if (st == JXL_DEC_JPEG_NEED_MORE_OUTPUT) {
      used += chunk - JxlDecoderReleaseJPEGBuffer(dec);
      if (cap > (size_t)1 << 30) {
        ik_set_err(err, err_cap, "Reconstructed JPEG too large");
        rc = -6;
        goto done;
      }
      cap *= 2;
      uint8_t *nb = (uint8_t *)realloc(buf, cap);
      if (!nb) {
        ik_set_err(err, err_cap, "Out of memory");
        rc = -7;
        goto done;
      }
      buf = nb;
      chunk = cap - used;
      JxlDecoderSetJPEGBuffer(dec, buf + used, chunk);
    } else if (st == JXL_DEC_NEED_IMAGE_OUT_BUFFER ||
               (st == JXL_DEC_FULL_IMAGE && !have_jpeg)) {
      ik_set_err(err, err_cap,
                 "Not a recompressed JPEG (no JPEG reconstruction data)");
      rc = -8;
      goto done;
    } else if (st == JXL_DEC_FULL_IMAGE || st == JXL_DEC_SUCCESS) {
      if (!have_jpeg) {
        ik_set_err(err, err_cap,
                   "Not a recompressed JPEG (no JPEG reconstruction data)");
        rc = -8;
        goto done;
      }
      used += chunk - JxlDecoderReleaseJPEGBuffer(dec);
      break;
    }
  }
  *out = buf;
  *out_len = (int64_t)used;
  buf = NULL;
done:
  free(buf);
  JxlDecoderDestroy(dec);
  return rc;
}

void ik_jxl_free(void *p) { free(p); }
