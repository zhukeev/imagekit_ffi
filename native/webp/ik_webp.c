// Minimal C glue around libwebp for: version, get_info, decode, encode, transform.
// Build: link with -lwebp -lsharpyuv

#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stdio.h>

#include "ik_webp.h"
#include "../common/ik_pixel.h"
#include "webp/decode.h"
#include "webp/encode.h"

// ---------------- Common pixel format values (align with Dart PixelFormat) ----
// Keep in sync with your PixelFormat enum values in Dart.
#define IK_FMT_RGB 0
#define IK_FMT_BGR 1
#define IK_FMT_RGBX 2
#define IK_FMT_BGRX 3
#define IK_FMT_XBGR 4
#define IK_FMT_XRGB 5
#define IK_FMT_GRAY 6
#define IK_FMT_RGBA 7
#define IK_FMT_BGRA 8
#define IK_FMT_ABGR 9
#define IK_FMT_ARGB 10

// ---------------- Transform ops (align with your TransformOp in Dart) ---------
/* Must match the Dart TransformOp enum values. */
#define IK_XF_NONE 0
#define IK_XF_HFLIP 1
#define IK_XF_VFLIP 2
#define IK_XF_TRANSPOSE 3
#define IK_XF_TRANSVERSE 4
#define IK_XF_ROT90 5
#define IK_XF_ROT180 6
#define IK_XF_ROT270 7

// Options bitmask (subset used here)
#define IK_XF_OPT_CROP (1 << 2) /* XformOptions.crop */

// ---------------- Error helper ------------------------------------------------
static void err_set(char *dst, int cap, const char *msg)
{
  if (!dst || cap <= 0)
    return;
  int n = (int)strlen(msg);
  if (n >= cap)
    n = cap - 1;
  memcpy(dst, msg, (size_t)n);
  dst[n] = 0;
}

// ---------------- API: version string ----------------------------------------
IK_EXPORT int32_t ik_webp_version_str(uint8_t *out, int32_t cap)
{
  if (!out || cap <= 0)
    return -1;
  const int v = WebPGetDecoderVersion();
  const int a = (v >> 16) & 0xff;
  const int b = (v >> 8) & 0xff;
  const int c = (v >> 0) & 0xff;
  int n = snprintf((char *)out, (size_t)cap, "%d.%d.%d", a, b, c);
  if (n <= 0 || n >= cap)
    return -2;
  return 0;
}

// ---------------- API: get info (w,h) ----------------------------------------
IK_EXPORT int32_t ik_webp_get_info(const uint8_t *data, int32_t len,
                                    int32_t *w, int32_t *h,
                                    uint8_t *err, int32_t err_cap)
{
  if (!data || len <= 0)
  {
    err_set((char *)err, err_cap, "bad input");
    return -1;
  }
  int width = 0, height = 0;
  if (!WebPGetInfo(data, len, &width, &height))
  {
    err_set((char *)err, err_cap, "WebPGetInfo failed");
    return -2;
  }
  if (w)
    *w = width;
  if (h)
    *h = height;
  return 0;
}

// Map PixelFormat -> WebPDecoder config colorspace
static WEBP_CSP_MODE csp_for_decode(int pixel_format)
{
  switch (pixel_format)
  {
  case IK_FMT_RGBA:
    return MODE_RGBA;
  case IK_FMT_BGRA:
    return MODE_BGRA;
  case IK_FMT_ARGB:
    return MODE_ARGB;
  case IK_FMT_RGB:
    return MODE_RGB;
  case IK_FMT_BGR:
    return MODE_BGR;
  case IK_FMT_GRAY:
    return MODE_YUV;
  default:
    return MODE_RGBA;
  }
}

int ik_webp_anim_first_rgba(const uint8_t *data, int len, uint8_t *rgba,
                            int w, int h, char *err, int err_cap);

// ---------------- API: decode to pixels --------------------------------------
IK_EXPORT int32_t ik_webp_decode_to_pixels(const uint8_t *data, int32_t len,
                                            uint8_t *out, int32_t out_pitch,
                                            int32_t out_w, int32_t out_h,
                                            int32_t pixel_format,
                                            uint8_t *err, int32_t err_cap)
{
  if (!data || len <= 0 || !out || out_w <= 0 || out_h <= 0) {
    err_set((char*)err, err_cap, "bad args");
    return -1;
  }

  WebPDecoderConfig cfg;
  if (!WebPInitDecoderConfig(&cfg)) {
    err_set((char*)err, err_cap, "WebPInitDecoderConfig failed");
    return -2;
  }

  cfg.options.use_threads = 1;

  // bpp / pitch
  int bpp = 4;
  switch (pixel_format) {
    case IK_FMT_RGB: bpp = 3; break;
    case IK_FMT_BGR: bpp = 3; break;
    case IK_FMT_GRAY: bpp = 1; break;
    default: bpp = 4; break;
  }
  if (out_pitch == 0) out_pitch = out_w * bpp;

  // Animated files (first frame), formats libwebp has no mode for, and gray
  // (full-range BT.601 luma like the other codecs, not WebP's limited-range
  // Y plane) go through tight RGBA and the shared converter.
  WebPBitstreamFeatures feat;
  const int animated = WebPGetFeatures(data, (size_t)len, &feat) ==
                           VP8_STATUS_OK && feat.has_animation;
  const int native_mode = pixel_format == IK_FMT_RGBA ||
                          pixel_format == IK_FMT_BGRA ||
                          pixel_format == IK_FMT_ARGB ||
                          pixel_format == IK_FMT_RGB ||
                          pixel_format == IK_FMT_BGR;
  if (animated || !native_mode) {
    if (!ik_pf_bpp(pixel_format) ||
        ik_check_dims(out_w, out_h, (char *)err, err_cap)) {
      err_set((char*)err, err_cap, "Unsupported pixel format for WebP");
      return -4;
    }
    const size_t tight = (size_t)out_w * (size_t)out_h * 4;
    uint8_t *rgba = (uint8_t *)malloc(tight);
    if (!rgba) {
      err_set((char*)err, err_cap, "Out of memory");
      return -5;
    }
    int rc = 0;
    if (animated) {
      rc = ik_webp_anim_first_rgba(data, len, rgba, out_w, out_h, (char *)err,
                                   err_cap);
    } else if (!WebPDecodeRGBAInto(data, (size_t)len, rgba, tight,
                                   out_w * 4)) {
      err_set((char*)err, err_cap, "WebPDecode failed");
      rc = -3;
    }
    if (rc == 0) ik_rgba_to_pf(rgba, out_w, out_h, out, out_pitch, pixel_format);
    free(rgba);
    return rc;
  }

  // Decode directly into the caller's RGBA/BGRA/ARGB/RGB/BGR buffer.
  cfg.output.colorspace = csp_for_decode(pixel_format);
  cfg.output.is_external_memory = 1;
  cfg.output.u.RGBA.rgba   = out;
  cfg.output.u.RGBA.stride = out_pitch;
  cfg.output.u.RGBA.size   = (size_t)out_pitch * (size_t)out_h;

  const VP8StatusCode st = WebPDecode(data, len, &cfg);
  if (st != VP8_STATUS_OK) {
    err_set((char*)err, err_cap, "WebPDecode failed");
    WebPFreeDecBuffer(&cfg.output);
    return -3;
  }

  WebPFreeDecBuffer(&cfg.output);
  return 0;
}

// ---------------- Encode helpers ---------------------------------------------

// lossy: only 4:2:0; 4:4:4 means lossless
static int choose_lossless_for_subsampling(int subsampling)
{
  // Dart Subsampling enum values:
  //   s444=0, s422=1, y420=2, gray=3, s440=4, s411=5, s441=6
  // Only s444 (value 0) should trigger lossless mode
  const int S444 = 0;
  return (subsampling == S444) ? 1 : 0;
}

static int has_alpha_pf(int pixel_format)
{
  switch (pixel_format)
  {
  case IK_FMT_RGBA:
  case IK_FMT_BGRA:
  case IK_FMT_ARGB:
  case IK_FMT_ABGR:
    return 1;
  default:
    return 0;
  }
}

// Import pixels into WebPPicture according to pixel_format (tight or pitched)
static int import_picture(WebPPicture* pic, const uint8_t* pixels,
                          int width, int height, int pitch, int pixel_format,
                          char* err, int err_cap)
{
  // Fast paths: directly supported by libwebp import helpers.
  switch (pixel_format) {
    case IK_FMT_RGBA: return WebPPictureImportRGBA(pic, pixels, pitch);
    case IK_FMT_BGRA: return WebPPictureImportBGRA(pic, pixels, pitch);
    case IK_FMT_RGBX: return WebPPictureImportRGBX(pic, pixels, pitch);
    case IK_FMT_BGRX: return WebPPictureImportBGRX(pic, pixels, pitch);
    case IK_FMT_RGB:  return WebPPictureImportRGB(pic,  pixels, pitch);
    case IK_FMT_BGR:  return WebPPictureImportBGR(pic,  pixels, pitch);
    default: break; // fallthrough to slow paths below
  }

  // Slow paths: make a temporary tightly-packed RGBA buffer and import once.
  const size_t row_rgba = (size_t)width * 4;
  const size_t size_rgba = row_rgba * (size_t)height;

  // Helper: allocate a temp RGBA image.
  uint8_t* tmp = (uint8_t*)malloc(size_rgba);
  if (!tmp) {
    err_set(err, err_cap, "OOM");
    return 0;
  }

  // ARGB, ABGR, XRGB, XBGR and GRAY: shared converter (X bytes → opaque).
  if (!ik_pf_bpp(pixel_format)) {
    free(tmp);
    err_set(err, err_cap, "unsupported pixel_format");
    return 0;
  }
  ik_pf_to_rgba(pixels, width, height, pitch, pixel_format, tmp);

  // Single import call from the temp RGBA buffer (tightly packed).
  const int ok = WebPPictureImportRGBA(pic, tmp, (int)row_rgba);
  free(tmp);
  return ok;
}


// Encoder settings for one still picture. `quality` and `sharp_yuv` act on a
// lossy picture only, `near_lossless` on a lossless one only (100 = exact).
// Returns 0 if libwebp rejects them: method outside 0..6, quality or
// near_lossless outside 0..100.
static int make_config(WebPConfig *cfg, int lossless, int quality, int method,
                       int sharp_yuv, int near_lossless)
{
  if (!WebPConfigInit(cfg))
    return 0;
  cfg->method = method;
  if (lossless)
  {
    cfg->lossless = 1;
    // `exact` keeps the RGB under fully transparent pixels. With it set,
    // libwebp (1.4.0 and 1.6.0) leaves near-lossless out wherever it
    // predicts pixels (any photograph), so the two are not combined.
    cfg->exact = near_lossless >= 100;
    cfg->near_lossless = near_lossless;
  }
  else
  {
    cfg->quality = (float)quality;
    cfg->use_sharp_yuv = sharp_yuv ? 1 : 0;
  }
  return WebPValidateConfig(cfg);
}

// ---------------- API: encode from pixels ------------------------------------
IK_EXPORT int32_t ik_webp_encode_from_pixels_ex(const uint8_t *pixels,
                                                 int32_t width, int32_t pitch, int32_t height,
                                                 int32_t pixel_format,
                                                 int32_t subsampling,
                                                 int32_t quality,
                                                 int32_t lossless,
                                                 int32_t method,
                                                 int32_t sharp_yuv,
                                                 int32_t near_lossless,
                                                 uint8_t **out, int64_t *out_len,
                                                 uint8_t *err, int32_t err_cap)
{
  if (!pixels || width <= 0 || height <= 0 || !out || !out_len)
  {
    err_set((char *)err, err_cap, "bad args");
    return -1;
  }
  // Before the temporary RGBA copy some pixel formats need.
  if (ik_check_dims(width, height, (char *)err, err_cap))
    return -6;

  // Lossless is exact whatever `quality` says. Only near_lossless under 100
  // lets libwebp alter the pixels (of a picture 64 pixels or more on a side).
  const int want_lossless = lossless == IK_WEBP_LOSSLESS_BY_SUBSAMPLING
                                ? choose_lossless_for_subsampling(subsampling)
                                : lossless != 0;
  WebPConfig cfg;
  if (!make_config(&cfg, want_lossless, quality, method, sharp_yuv, near_lossless))
  {
    err_set((char *)err, err_cap,
            "invalid settings: method 0..6, quality and near_lossless 0..100");
    return -2;
  }

  WebPPicture pic;
  if (!WebPPictureInit(&pic))
  {
    err_set((char *)err, err_cap, "WebPPictureInit failed");
    return -3;
  }
  pic.width = width;
  pic.height = height;
  // Lossless must import as ARGB: without use_argb the import converts to
  // YUV 4:2:0 first and the "lossless" output is not lossless. The sharp
  // conversion needs ARGB too: WebPEncode does it, where the import would
  // have used the plain one.
  pic.use_argb = cfg.lossless || cfg.use_sharp_yuv;

  if (!import_picture(&pic, pixels, width, height, pitch, pixel_format,
                      (char *)err, err_cap))
  {
    WebPPictureFree(&pic);
    if (err && err[0] == 0)
      err_set((char *)err, err_cap, "import failed");
    return -4;
  }

  WebPMemoryWriter wrt;
  WebPMemoryWriterInit(&wrt);
  pic.writer = WebPMemoryWrite;
  pic.custom_ptr = &wrt;

  const int ok = WebPEncode(&cfg, &pic);
  if (!ok)
  {
    err_set((char *)err, err_cap, "WebPEncode failed");
    WebPPictureFree(&pic);
    WebPMemoryWriterClear(&wrt);
    return -5;
  }

  *out = wrt.mem; // ownership transferred to caller
  *out_len = (int64_t)wrt.size;

  WebPPictureFree(&pic);
  // DON'T clear writer: we return wrt.mem to Dart and free in ik_webp_free.
  return 0;
}

// ---------------- Pixel transforms on RGBA -----------------------------------

static int rgba_alloc(uint8_t **buf, int w, int h)
{
  size_t n = (size_t)w * (size_t)h * 4;
  *buf = (uint8_t *)malloc(n);
  return (*buf != NULL);
}

static void rgba_copy(uint8_t *dst, const uint8_t *src, int w, int h)
{
  memcpy(dst, src, (size_t)w * (size_t)h * 4);
}

static void rgba_flip_h(uint8_t *p, int w, int h)
{
  for (int y = 0; y < h; ++y)
  {
    uint8_t *row = p + (size_t)y * w * 4;
    for (int x = 0; x < w / 2; ++x)
    {
      uint8_t tmp[4];
      memcpy(tmp, row + 4 * x, 4);
      memcpy(row + 4 * x, row + 4 * (w - 1 - x), 4);
      memcpy(row + 4 * (w - 1 - x), tmp, 4);
    }
  }
}

static void rgba_flip_v(uint8_t *p, int w, int h)
{
  const int rowb = w * 4;
  for (int y = 0; y < h / 2; ++y)
  {
    uint8_t *r1 = p + (size_t)y * rowb;
    uint8_t *r2 = p + (size_t)(h - 1 - y) * rowb;
    for (int i = 0; i < rowb; ++i)
    {
      uint8_t t = r1[i];
      r1[i] = r2[i];
      r2[i] = t;
    }
  }
}

static void rgba_transpose(uint8_t *dst, const uint8_t *src, int w, int h)
{
  for (int y = 0; y < h; ++y)
  {
    for (int x = 0; x < w; ++x)
    {
      const uint8_t *s = src + ((size_t)y * w + x) * 4;
      uint8_t *d = dst + ((size_t)x * h + y) * 4;
      d[0] = s[0];
      d[1] = s[1];
      d[2] = s[2];
      d[3] = s[3];
    }
  }
}

static void rgba_rotate90(uint8_t *dst, const uint8_t *src, int w, int h)
{
  // rotate clockwise 90: dst(x,y) = src(y, w-1-x)
  for (int y = 0; y < h; ++y)
  {
    for (int x = 0; x < w; ++x)
    {
      const uint8_t *s = src + ((size_t)y * w + x) * 4;
      uint8_t *d = dst + ((size_t)x * h + (h - 1 - y)) * 4;
      d[0] = s[0];
      d[1] = s[1];
      d[2] = s[2];
      d[3] = s[3];
    }
  }
}

static void rgba_rotate180(uint8_t *dst, const uint8_t *src, int w, int h)
{
  for (int y = 0; y < h; ++y)
  {
    for (int x = 0; x < w; ++x)
    {
      const uint8_t *s = src + ((size_t)y * w + x) * 4;
      uint8_t *d = dst + ((size_t)(h - 1 - y) * w + (w - 1 - x)) * 4;
      d[0] = s[0];
      d[1] = s[1];
      d[2] = s[2];
      d[3] = s[3];
    }
  }
}

static void rgba_rotate270(uint8_t *dst, const uint8_t *src, int w, int h)
{
  // rotate clockwise 270: dst(x,y) = src(w-1-y, x)
  for (int y = 0; y < h; ++y)
  {
    for (int x = 0; x < w; ++x)
    {
      const uint8_t *s = src + ((size_t)y * w + x) * 4;
      uint8_t *d = dst + ((size_t)(w - 1 - x) * h + y) * 4;
      d[0] = s[0];
      d[1] = s[1];
      d[2] = s[2];
      d[3] = s[3];
    }
  }
}

static int clampi(int v, int lo, int hi)
{
  if (v < lo)
    return lo;
  if (v > hi)
    return hi;
  return v;
}

static void rgba_crop(uint8_t *dst, const uint8_t *src,
                      int w, int h, int x, int y, int cw, int ch)
{
  for (int j = 0; j < ch; ++j)
  {
    const uint8_t *s = src + ((size_t)(y + j) * w + x) * 4;
    uint8_t *d = dst + (size_t)j * cw * 4;
    memcpy(d, s, (size_t)cw * 4);
  }
}

// ---------------- API: transform (decode RGBA -> op -> encode) ----------------
IK_EXPORT int32_t ik_webp_transform_simple(const uint8_t *data, int32_t len,
                                            int32_t op, int32_t options,
                                            int32_t cropX, int32_t cropY,
                                            int32_t cropW, int32_t cropH,
                                            uint8_t **out, int64_t *out_len,
                                            int32_t flags,
                                            int32_t method, int32_t sharp_yuv,
                                            uint8_t *err, int32_t err_cap)
{
  (void)flags;  // suppress unused parameter warning
  
  if (!data || len <= 0 || !out || !out_len)
  {
    err_set((char *)err, err_cap, "bad args");
    return -1;
  }

  int w = 0, h = 0;
  if (!WebPGetInfo(data, len, &w, &h))
  {
    err_set((char *)err, err_cap, "WebPGetInfo failed");
    return -2;
  }
  // Keep the source's mode: a lossless WebP stays lossless after a rotate.
  WebPBitstreamFeatures features;
  const int src_lossless =
      WebPGetFeatures(data, (size_t)len, &features) == VP8_STATUS_OK &&
      features.format == 2;

  // Decode to RGBA tight
  uint8_t *rgba = WebPDecodeRGBA(data, len, &w, &h);
  if (!rgba)
  {
    err_set((char *)err, err_cap, "WebPDecodeRGBA failed");
    return -3;
  }

  uint8_t *tmp = NULL;
  int tw = w, th = h;

  // crop first if requested
  if (options & IK_XF_OPT_CROP)
  {
    cropX = clampi(cropX, 0, w);
    cropY = clampi(cropY, 0, h);
    cropW = clampi(cropW, 0, w - cropX);
    cropH = clampi(cropH, 0, h - cropY);
    if (cropW <= 0 || cropH <= 0)
    {
      WebPFree(rgba);
      err_set((char *)err, err_cap, "empty crop");
      return -4;
    }
    if (!rgba_alloc(&tmp, cropW, cropH))
    {
      WebPFree(rgba);
      err_set((char *)err, err_cap, "OOM");
      return -5;
    }
    rgba_crop(tmp, rgba, w, h, cropX, cropY, cropW, cropH);
    WebPFree(rgba);
    rgba = tmp;
    tmp = NULL;
    w = cropW;
    h = cropH;
  }

  switch (op)
  {
  case IK_XF_NONE:
    // nothing
    break;
  case IK_XF_HFLIP:
    rgba_flip_h(rgba, w, h);
    break;
  case IK_XF_VFLIP:
    rgba_flip_v(rgba, w, h);
    break;
  case IK_XF_ROT90:
    if (!rgba_alloc(&tmp, h, w))
    {
      WebPFree(rgba);
      err_set((char *)err, err_cap, "OOM");
      return -6;
    }
    rgba_rotate90(tmp, rgba, w, h);
    free(rgba);
    rgba = tmp;
    tmp = NULL;
    tw = h;
    th = w;
    w = tw;
    h = th;
    break;
  case IK_XF_ROT180:
    if (!rgba_alloc(&tmp, w, h))
    {
      WebPFree(rgba);
      err_set((char *)err, err_cap, "OOM");
      return -7;
    }
    rgba_rotate180(tmp, rgba, w, h);
    free(rgba);
    rgba = tmp;
    tmp = NULL;
    break;
  case IK_XF_ROT270:
    if (!rgba_alloc(&tmp, h, w))
    {
      WebPFree(rgba);
      err_set((char *)err, err_cap, "OOM");
      return -8;
    }
    rgba_rotate270(tmp, rgba, w, h);
    free(rgba);
    rgba = tmp;
    tmp = NULL;
    tw = h;
    th = w;
    w = tw;
    h = th;
    break;
  case IK_XF_TRANSPOSE:
    if (!rgba_alloc(&tmp, h, w))
    {
      WebPFree(rgba);
      err_set((char *)err, err_cap, "OOM");
      return -9;
    }
    rgba_transpose(tmp, rgba, w, h);
    free(rgba);
    rgba = tmp;
    tmp = NULL;
    tw = h;
    th = w;
    w = tw;
    h = th;
    break;
  case IK_XF_TRANSVERSE:
    // transpose + flip both axes == rotate 180 over secondary diagonal
    if (!rgba_alloc(&tmp, h, w))
    {
      WebPFree(rgba);
      err_set((char *)err, err_cap, "OOM");
      return -10;
    }
    rgba_transpose(tmp, rgba, w, h);
    free(rgba);
    rgba = tmp;
    tmp = NULL;
    rgba_flip_h(rgba, h, w);
    rgba_flip_v(rgba, h, w);
    tw = h;
    th = w;
    w = tw;
    h = th;
    break;
  default:
    WebPFree(rgba);
    err_set((char *)err, err_cap, "unsupported op");
    return -11;
  }

  // Re-encode in the source's mode: lossless (exact, keeping RGB under
  // transparent pixels) or lossy quality 90.
  WebPConfig cfg;
  if (!make_config(&cfg, src_lossless, 90, method, sharp_yuv, 100))
  {
    WebPFree(rgba);
    err_set((char *)err, err_cap, "invalid settings: method 0..6");
    return -14;
  }

  WebPPicture pic;
  WebPPictureInit(&pic);
  pic.width = w;
  pic.height = h;
  pic.use_argb = cfg.lossless || cfg.use_sharp_yuv; // see ik_webp_encode_from_pixels_ex
  if (!WebPPictureImportRGBA(&pic, rgba, w * 4))
  {
    WebPFree(rgba);
    err_set((char *)err, err_cap, "import RGBA failed");
    WebPPictureFree(&pic);
    return -12;
  }

  WebPMemoryWriter wrt;
  WebPMemoryWriterInit(&wrt);
  pic.writer = WebPMemoryWrite;
  pic.custom_ptr = &wrt;

  const int ok = WebPEncode(&cfg, &pic);
  WebPFree(rgba);
  if (!ok)
  {
    WebPPictureFree(&pic);
    WebPMemoryWriterClear(&wrt);
    err_set((char *)err, err_cap, "WebPEncode failed");
    return -13;
  }

  *out = wrt.mem;
  *out_len = (int64_t)wrt.size;
  WebPPictureFree(&pic);
  return 0;
}

// ---------------- API: free ---------------------------------------------------
IK_EXPORT void ik_webp_free(uint8_t *p)
{
  if (p)
    free(p);
}
