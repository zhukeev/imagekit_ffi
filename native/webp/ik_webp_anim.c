/* Animated WebP for imagekit_ffi: WebPAnimDecoder / WebPAnimEncoder. */
#include <stdlib.h>
#include <string.h>

#include "ik_webp.h"
#include "../common/ik_pixel.h"
#include "webp/demux.h"
#include "webp/encode.h"
#include "webp/mux.h"

/* Total decoded bytes across all frames are capped at 1 GiB. */
#define IK_ANIM_MAX_BYTES ((uint64_t)1 << 30)

/* First displayed frame of an animation as tight RGBA (used by the still
 * decoder, so decode() works on animated files like the other codecs). */
int ik_webp_anim_first_rgba(const uint8_t *data, int len, uint8_t *rgba,
                            int w, int h, char *err, int err_cap) {
  WebPAnimDecoderOptions opt;
  if (!WebPAnimDecoderOptionsInit(&opt)) {
    ik_set_err(err, err_cap, "libwebp version mismatch");
    return -2;
  }
  opt.color_mode = MODE_RGBA;
  opt.use_threads = 1;
  const WebPData wd = {data, (size_t)len};
  WebPAnimDecoder *dec = WebPAnimDecoderNew(&wd, &opt);
  if (!dec) {
    ik_set_err(err, err_cap, "Not a valid WebP");
    return -3;
  }
  WebPAnimInfo info;
  uint8_t *buf = NULL;
  int ts = 0;
  int rc = 0;
  if (!WebPAnimDecoderGetInfo(dec, &info) || (int)info.canvas_width != w ||
      (int)info.canvas_height != h) {
    ik_set_err(err, err_cap, "Output size does not match the WebP header");
    rc = -4;
  } else if (!WebPAnimDecoderGetNext(dec, &buf, &ts)) {
    ik_set_err(err, err_cap, "WebP animation decode failed");
    rc = -5;
  } else {
    memcpy(rgba, buf, (size_t)w * (size_t)h * 4);
  }
  WebPAnimDecoderDelete(dec);
  return rc;
}

int ik_webp_anim_decode(const uint8_t *data, int len, uint8_t **out_frames,
                        int32_t **out_durations, int *out_count, int *out_w,
                        int *out_h, int *out_loop, uint8_t *err, int err_cap) {
  char *e = (char *)err;
  if (!data || len <= 0 || !out_frames || !out_durations || !out_count ||
      !out_w || !out_h || !out_loop) {
    ik_set_err(e, err_cap, "Null pointer");
    return -1;
  }
  WebPAnimDecoderOptions opt;
  if (!WebPAnimDecoderOptionsInit(&opt)) {
    ik_set_err(e, err_cap, "libwebp version mismatch");
    return -2;
  }
  opt.color_mode = MODE_RGBA;
  opt.use_threads = 1;
  const WebPData wd = {data, (size_t)len};
  WebPAnimDecoder *dec = WebPAnimDecoderNew(&wd, &opt);
  if (!dec) {
    ik_set_err(e, err_cap, "Not a valid WebP");
    return -3;
  }
  WebPAnimInfo info;
  if (!WebPAnimDecoderGetInfo(dec, &info) || info.frame_count == 0 ||
      ik_check_dims((int)info.canvas_width, (int)info.canvas_height, e, err_cap)) {
    WebPAnimDecoderDelete(dec);
    if (e && !e[0]) ik_set_err(e, err_cap, "Invalid WebP animation");
    return -4;
  }
  const size_t frame_bytes = (size_t)info.canvas_width * info.canvas_height * 4;
  if ((uint64_t)frame_bytes * info.frame_count > IK_ANIM_MAX_BYTES) {
    WebPAnimDecoderDelete(dec);
    ik_set_err(e, err_cap, "Animation too large");
    return -5;
  }
  uint8_t *frames = (uint8_t *)malloc(frame_bytes * info.frame_count);
  int32_t *durs = (int32_t *)malloc(sizeof(int32_t) * info.frame_count);
  if (!frames || !durs) {
    free(frames);
    free(durs);
    WebPAnimDecoderDelete(dec);
    ik_set_err(e, err_cap, "Out of memory");
    return -6;
  }
  uint32_t n = 0;
  int prev_ts = 0;
  while (n < info.frame_count && WebPAnimDecoderHasMoreFrames(dec)) {
    uint8_t *buf;
    int ts;
    if (!WebPAnimDecoderGetNext(dec, &buf, &ts)) {
      free(frames);
      free(durs);
      WebPAnimDecoderDelete(dec);
      ik_set_err(e, err_cap, "WebP frame decode failed");
      return -7;
    }
    memcpy(frames + frame_bytes * n, buf, frame_bytes);
    durs[n] = ts - prev_ts; /* timestamps are frame end times */
    prev_ts = ts;
    n++;
  }
  WebPAnimDecoderDelete(dec);
  if (n == 0) {
    free(frames);
    free(durs);
    ik_set_err(e, err_cap, "No frames");
    return -7;
  }
  *out_frames = frames;
  *out_durations = durs;
  *out_count = (int)n;
  *out_w = (int)info.canvas_width;
  *out_h = (int)info.canvas_height;
  *out_loop = (int)info.loop_count;
  return 0;
}

int ik_webp_anim_encode(const uint8_t *frames, int w, int h, int count,
                        const int32_t *durations_ms, int loop_count,
                        int quality, int lossless, int method, int sharp_yuv,
                        uint8_t **out, int64_t *out_len, uint8_t *err,
                        int err_cap) {
  char *e = (char *)err;
  if (!frames || !durations_ms || !out || !out_len || count <= 0) {
    ik_set_err(e, err_cap, "Null pointer or no frames");
    return -1;
  }
  if (ik_check_dims(w, h, e, err_cap)) return -2;
  if (quality < 0 || quality > 100) {
    ik_set_err(e, err_cap, "quality must be 0..100");
    return -2;
  }

  WebPAnimEncoderOptions eo;
  WebPConfig cfg;
  if (!WebPAnimEncoderOptionsInit(&eo) || !WebPConfigInit(&cfg)) {
    ik_set_err(e, err_cap, "libwebp version mismatch");
    return -3;
  }
  eo.anim_params.loop_count = loop_count < 0 ? 0 : loop_count;
  cfg.lossless = lossless ? 1 : 0;
  cfg.exact = cfg.lossless;
  cfg.quality = lossless ? 75.f : (float)quality;
  cfg.method = method;
  cfg.use_sharp_yuv = !lossless && sharp_yuv; /* frames are ARGB: it acts */
  if (!WebPValidateConfig(&cfg)) {
    ik_set_err(e, err_cap, "invalid settings: method 0..6");
    return -2;
  }

  WebPAnimEncoder *enc = WebPAnimEncoderNew(w, h, &eo);
  if (!enc) {
    ik_set_err(e, err_cap, "WebPAnimEncoderNew failed");
    return -4;
  }
  const size_t frame_bytes = (size_t)w * h * 4;
  int ts = 0, rc = 0;
  for (int i = 0; i < count && rc == 0; i++) {
    WebPPicture pic;
    if (!WebPPictureInit(&pic)) {
      rc = -5;
      break;
    }
    pic.width = w;
    pic.height = h;
    pic.use_argb = 1; /* the anim encoder works in ARGB */
    if (!WebPPictureImportRGBA(&pic, frames + frame_bytes * i, w * 4) ||
        !WebPAnimEncoderAdd(enc, &pic, ts, &cfg)) {
      ik_set_err(e, err_cap, WebPAnimEncoderGetError(enc));
      rc = -6;
    }
    WebPPictureFree(&pic);
    ts += durations_ms[i] < 0 ? 0 : durations_ms[i];
  }
  WebPData wd;
  WebPDataInit(&wd);
  if (rc == 0 && (!WebPAnimEncoderAdd(enc, NULL, ts, NULL) ||
                  !WebPAnimEncoderAssemble(enc, &wd))) {
    ik_set_err(e, err_cap, WebPAnimEncoderGetError(enc));
    rc = -7;
  }
  WebPAnimEncoderDelete(enc);
  if (rc) {
    WebPDataClear(&wd);
    if (e && !e[0]) ik_set_err(e, err_cap, "WebP animation encode failed");
    return rc;
  }
  *out = (uint8_t *)wd.bytes; /* WebPMalloc'd; ik_webp_free releases it */
  *out_len = (int64_t)wd.size;
  return 0;
}
