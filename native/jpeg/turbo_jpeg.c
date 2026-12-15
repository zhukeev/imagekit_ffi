#include "turbo_jpeg.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <turbojpeg.h>

#include "../common/ik_pixel.h"

/* ---------- helpers ---------- */
static void set_err(char *err, int32_t err_len, const char *msg)
{
  if (!err || err_len <= 0)
    return;
  if (!msg)
  {
    err[0] = '\0';
    return;
  }
  snprintf(err, (size_t)err_len, "%s", msg);
  err[err_len - 1] = '\0';
}

static const char *last_err(tjhandle h)
{
#if defined(TJ_NUMERIC_VERSION) && (TJ_NUMERIC_VERSION >= 2000000)
  return tjGetErrorStr2(h);
#else
  (void)h;
  return tjGetErrorStr();
#endif
}

/* ---------- version / error ---------- */
int32_t tjx_version_str(char *out, int32_t out_len)
{
  if (!out || out_len <= 0)
    return -1;

  // Пытаемся собрать "MAJOR.MINOR.PATCH" из известных макросов.
#if defined(TJ_VERSION_MAJOR) && defined(TJ_VERSION_MINOR) && defined(TJ_VERSION_PATCH)
  snprintf(out, (size_t)out_len, "%d.%d.%d", TJ_VERSION_MAJOR, TJ_VERSION_MINOR, TJ_VERSION_PATCH);

#elif defined(TJ_VERSION) /* числовой код, например 3000000 */
  int v = (int)TJ_VERSION;
  int maj = v / 1000000;
  int min = (v / 1000) % 1000;
  int pat = v % 1000;
  snprintf(out, (size_t)out_len, "%d.%d.%d", maj, min, pat);

#elif defined(TJ_NUMERIC_VERSION) /* числовой код, например 2000000 */
  int v = (int)TJ_NUMERIC_VERSION;
  int maj = v / 1000000;
  int min = (v / 1000) % 1000;
  int pat = v % 1000;
  snprintf(out, (size_t)out_len, "%d.%d.%d", maj, min, pat);

#else
  snprintf(out, (size_t)out_len, "unknown");
#endif

  out[out_len - 1] = '\0';
  return 0;
}

int32_t tjx_version_int(void)
{
#ifdef TJ_NUMERIC_VERSION
  return (int32_t)TJ_NUMERIC_VERSION;
#else
  return 0;
#endif
}

int32_t tjx_get_error_str(void *handle, char *out, int32_t out_len)
{
  const char *s = last_err((tjhandle)handle);
  if (!s)
    s = "";
  if (out && out_len > 0)
  {
    snprintf(out, (size_t)out_len, "%s", s);
    out[out_len - 1] = '\0';
  }
  return 0;
}

/* ---------- handles ---------- */
void *tjx_init_compress(char *err, int32_t err_len)
{
  tjhandle h = tjInitCompress();
  if (!h)
    set_err(err, err_len, "tjInitCompress failed");
  else
    set_err(err, err_len, NULL);
  return (void *)h;
}

void *tjx_init_decompress(char *err, int32_t err_len)
{
  tjhandle h = tjInitDecompress();
  if (!h)
    set_err(err, err_len, "tjInitDecompress failed");
  else
    set_err(err, err_len, NULL);
  return (void *)h;
}

void *tjx_init_transform(char *err, int32_t err_len)
{
  tjhandle h = tjInitTransform();
  if (!h)
    set_err(err, err_len, "tjInitTransform failed");
  else
    set_err(err, err_len, NULL);
  return (void *)h;
}

int32_t tjx_destroy(void *handle)
{
  if (!handle)
    return 0;
  return tjDestroy((tjhandle)handle);
}

/* ---------- header helpers ---------- */
int32_t tjx_decompress_header3(
    void *dec,
    const uint8_t *jpg, int32_t len,
    int32_t *out_w, int32_t *out_h, int32_t *out_subsamp, int32_t *out_colorspace,
    char *err, int32_t err_len)
{
  if (!dec || !jpg || len <= 0 || !out_w || !out_h || !out_subsamp || !out_colorspace)
  {
    set_err(err, err_len, "invalid arguments");
    return -1;
  }
  int w = 0, h = 0, subsamp = 0, cs = 0;
  int rc = tjDecompressHeader3((tjhandle)dec, jpg, (unsigned long)len, &w, &h, &subsamp, &cs);
  if (rc != 0)
  {
    set_err(err, err_len, last_err((tjhandle)dec));
    return -2;
  }
  /* Callers size their buffers from this, so an absurd header stops here. */
  if (ik_check_dims(w, h, err, err_len))
    return -6;
  *out_w = w;
  *out_h = h;
  *out_subsamp = subsamp;
  *out_colorspace = cs;
  set_err(err, err_len, NULL);
  return 0;
}

int32_t tjx_get_size(
    const uint8_t *jpg, int32_t len,
    int32_t *out_w, int32_t *out_h,
    char *err, int32_t err_len)
{
  if (!jpg || len <= 0 || !out_w || !out_h)
  {
    set_err(err, err_len, "invalid arguments");
    return -1;
  }
  tjhandle h = tjInitDecompress();
  if (!h)
  {
    set_err(err, err_len, "tjInitDecompress failed");
    return -2;
  }
  int w = 0, hgt = 0, s = 0, cs = 0;
  int rc = tjDecompressHeader3(h, jpg, (unsigned long)len, &w, &hgt, &s, &cs);
  if (rc != 0)
  {
    set_err(err, err_len, last_err(h));
    tjDestroy(h);
    return -3;
  }
  *out_w = w;
  *out_h = hgt;
  set_err(err, err_len, NULL);
  tjDestroy(h);
  return 0;
}

/* ---------- JPEG -> RGB ---------- */
int32_t tjx_decompress_to_rgb(
    void *dec,
    const uint8_t *jpg, int32_t len,
    uint8_t *out_rgb, int32_t out_pitch,
    int32_t out_w, int32_t out_h, int32_t out_pf,
    int32_t flags,
    char *err, int32_t err_len)
{
  if (!dec || !jpg || len <= 0 || !out_rgb || out_w <= 0 || out_h <= 0)
  {
    set_err(err, err_len, "invalid arguments");
    return -1;
  }
  if (ik_check_dims(out_w, out_h, err, err_len))
    return -6;
  int rc = tjDecompress2(
      (tjhandle)dec,
      jpg, (unsigned long)len,
      out_rgb, out_w, out_pitch, out_h,
      out_pf, flags);
  if (rc != 0)
  {
    set_err(err, err_len, last_err((tjhandle)dec));
    return -2;
  }
  set_err(err, err_len, NULL);
  return 0;
}

/* ---------- JPEG -> YUV (single buffer) ---------- */
int32_t tjx_decompress_to_yuv(
    void *dec,
    const uint8_t *jpg, int32_t len,
    uint8_t *out_yuv, int32_t out_w, int32_t out_h,
    int32_t pad, int32_t flags,
    char *err, int32_t err_len)
{
  if (!dec || !jpg || len <= 0 || !out_yuv || out_w <= 0 || out_h <= 0)
  {
    set_err(err, err_len, "invalid arguments");
    return -1;
  }
  int rc = tjDecompressToYUV2(
      (tjhandle)dec,
      jpg, (unsigned long)len,
      out_yuv, out_w, pad, out_h, flags);
  if (rc != 0)
  {
    set_err(err, err_len, last_err((tjhandle)dec));
    return -2;
  }
  set_err(err, err_len, NULL);
  return 0;
}

/* ---------- YUV (single buffer) -> RGB ---------- */
int32_t tjx_decode_yuv_to_rgb(
    void *dec,
    const uint8_t *yuv, int32_t pad, int32_t subsamp,
    uint8_t *out_rgb, int32_t out_pitch,
    int32_t out_w, int32_t out_h, int32_t out_pf,
    int32_t flags,
    char *err, int32_t err_len)
{
  if (!dec || !yuv || !out_rgb || out_w <= 0 || out_h <= 0)
  {
    set_err(err, err_len, "invalid arguments");
    return -1;
  }
  int rc = tjDecodeYUV(
      (tjhandle)dec,
      yuv, pad, subsamp,
      out_rgb, out_w, out_pitch, out_h,
      out_pf, flags);
  if (rc != 0)
  {
    set_err(err, err_len, last_err((tjhandle)dec));
    return -2;
  }
  set_err(err, err_len, NULL);
  return 0;
}

/* ---------- RGB -> JPEG ---------- */
int32_t tjx_compress_from_rgb(
    void *enc,
    const uint8_t *rgb, int32_t w, int32_t pitch, int32_t h, int32_t pf,
    uint8_t **out_jpeg, int64_t *out_len,
    int32_t subsamp, int32_t quality, int32_t flags,
    char *err, int32_t err_len)
{
  if (!enc || !rgb || w <= 0 || h <= 0 || !out_jpeg || !out_len)
  {
    set_err(err, err_len, "invalid arguments");
    return -1;
  }
  if (ik_check_dims(w, h, err, err_len))
    return -6;
  if (quality < 1)
    quality = 1;
  if (quality > 100)
    quality = 100;
  /* libjpeg cannot turn grayscale input into a YCbCr JPEG. */
  if (pf == TJPF_GRAY)
    subsamp = TJSAMP_GRAY;
  unsigned long jpegSize = 0;
  int rc = tjCompress2(
      (tjhandle)enc,
      rgb, w, pitch, h, pf,
      out_jpeg, &jpegSize,
      subsamp, quality, flags);
  if (rc != 0)
  {
    set_err(err, err_len, last_err((tjhandle)enc));
    return -2;
  }
  *out_len = (int64_t)jpegSize;
  set_err(err, err_len, NULL);
  return 0;
}

/* ---------- YUV (single buffer) -> JPEG ---------- */
int32_t tjx_compress_from_yuv(
    void *enc,
    const uint8_t *yuv, int32_t w, int32_t pad, int32_t h, int32_t subsamp,
    uint8_t **out_jpeg, int64_t *out_len,
    int32_t quality, int32_t flags,
    char *err, int32_t err_len)
{
  if (!enc || !yuv || w <= 0 || h <= 0 || !out_jpeg || !out_len)
  {
    set_err(err, err_len, "invalid arguments");
    return -1;
  }
  if (quality < 1)
    quality = 1;
  if (quality > 100)
    quality = 100;
  unsigned long jpegSize = 0;
  int rc = tjCompressFromYUV(
      (tjhandle)enc,
      yuv, w, pad, h, subsamp,
      out_jpeg, &jpegSize,
      quality, flags);
  if (rc != 0)
  {
    set_err(err, err_len, last_err((tjhandle)enc));
    return -2;
  }
  *out_len = (int64_t)jpegSize;
  set_err(err, err_len, NULL);
  return 0;
}

/* ---------- RGB -> YUV (planes) ---------- */
int32_t tjx_encode_yuv_from_rgb(
    void *enc,
    const uint8_t *rgb, int32_t w, int32_t pitch, int32_t h, int32_t pf,
    uint8_t *out_yuv, int32_t pad, int32_t subsamp,
    int32_t flags,
    char *err, int32_t err_len)
{
  if (!enc || !rgb || !out_yuv || w <= 0 || h <= 0)
  {
    set_err(err, err_len, "invalid arguments");
    return -1;
  }
  int rc = tjEncodeYUV3(
      (tjhandle)enc,
      rgb, w, pitch, h, pf,
      out_yuv, pad, subsamp, flags);
  if (rc != 0)
  {
    set_err(err, err_len, last_err((tjhandle)enc));
    return -2;
  }
  set_err(err, err_len, NULL);
  return 0;
}

/* ---------- JPEG -> Y, U, V planes ---------- */
int32_t tjx_decompress_to_yuv_planes(
    void *dec, const uint8_t *jpg, int32_t len,
    uint8_t *y, int32_t stride_y,
    uint8_t *u, int32_t stride_u,
    uint8_t *v, int32_t stride_v,
    int32_t width, int32_t height,
    int32_t flags,
    char *err, int32_t err_len)
{
  if (!dec || !jpg || len <= 0 || !y || !u || !v || width <= 0 || height <= 0)
  {
    set_err(err, err_len, "invalid arguments");
    return -1;
  }
  unsigned char *planes[3] = {y, u, v};
  int strides[3] = {stride_y, stride_u, stride_v};
  int rc = tjDecompressToYUVPlanes(
      (tjhandle)dec, jpg, (unsigned long)len,
      planes, width, strides, height, flags);
  if (rc != 0)
  {
    set_err(err, err_len, last_err((tjhandle)dec));
    return -2;
  }
  set_err(err, err_len, NULL);
  return 0;
}

/* ---------- RGB -> Y, U, V planes ---------- */
int32_t tjx_encode_yuv_planes_from_rgb(
    void *enc, const uint8_t *rgb, int32_t w, int32_t pitch, int32_t h, int32_t pf,
    uint8_t *y, int32_t stride_y,
    uint8_t *u, int32_t stride_u,
    uint8_t *v, int32_t stride_v,
    int32_t subsamp, int32_t flags,
    char *err, int32_t err_len)
{
  if (!enc || !rgb || !y || !u || !v || w <= 0 || h <= 0)
  {
    set_err(err, err_len, "invalid arguments");
    return -1;
  }
  unsigned char *planes[3] = {y, u, v};
  int strides[3] = {stride_y, stride_u, stride_v};
  int rc = tjEncodeYUVPlanes(
      (tjhandle)enc, rgb, w, pitch, h, pf,
      planes, strides, subsamp, flags);
  if (rc != 0)
  {
    set_err(err, err_len, last_err((tjhandle)enc));
    return -2;
  }
  set_err(err, err_len, NULL);
  return 0;
}

/* ---------- Y, U, V planes -> JPEG ---------- */
int32_t tjx_compress_from_yuv_planes(
    void *enc,
    uint8_t *y, int32_t stride_y,
    uint8_t *u, int32_t stride_u,
    uint8_t *v, int32_t stride_v,
    int32_t width, int32_t height, int32_t subsamp,
    uint8_t **out_jpeg, int64_t *out_len,
    int32_t quality, int32_t flags,
    char *err, int32_t err_len)
{
  if (!enc || !y || !u || !v || width <= 0 || height <= 0 || !out_jpeg || !out_len)
  {
    set_err(err, err_len, "invalid arguments");
    return -1;
  }
  if (quality < 1)
    quality = 1;
  if (quality > 100)
    quality = 100;

  unsigned long jpegSize = 0;
  unsigned char *planes[3] = {y, u, v};
  int strides[3] = {stride_y, stride_u, stride_v};

  int rc = tjCompressFromYUVPlanes(
      (tjhandle)enc,
      (const unsigned char **)planes,
      width, strides, height, subsamp,
      out_jpeg, &jpegSize, quality, flags);
  if (rc != 0)
  {
    set_err(err, err_len, last_err((tjhandle)enc));
    return -2;
  }
  *out_len = (int64_t)jpegSize;
  set_err(err, err_len, NULL);
  return 0;
}

/* ---------- JPEG <-> tightly packed I420 ---------- */

/*
 * TurboJPEG's planar YUV layout is not plain I420:
 *   - the luma plane is padded to a whole number of chroma samples in each
 *     direction, so a 5x5 4:2:0 image has a 6x6 Y plane;
 *   - decompression keeps the JPEG's own subsampling, so a 4:4:4 file has
 *     full-size chroma planes and a grayscale file has none.
 * A caller that sizes its planes as I420 (Y: w x h, U and V: ceil(w/2) x
 * ceil(h/2)) is overrun by tjDecompressToYUVPlanes() and over-read by
 * tjCompressFromYUVPlanes() whenever the size is odd or the subsampling is
 * not 4:2:0.
 *
 * The two functions below speak exactly that I420 layout and translate,
 * going through a temporary plane only when the layouts differ.
 */

/* Resolves the I420 strides (0 = tightly packed). Returns 0 if one of them
 * is smaller than its plane. */
static int i420_strides(
    int32_t width,
    int32_t stride_y, int32_t stride_u, int32_t stride_v,
    int *sy, int *su, int *sv)
{
  const int cw = width / 2 + (width & 1);
  *sy = stride_y != 0 ? stride_y : width;
  *su = stride_u != 0 ? stride_u : cw;
  *sv = stride_v != 0 ? stride_v : cw;
  return *sy >= width && *su >= cw && *sv >= cw;
}

static uint8_t *alloc_plane(int w, int h)
{
  if (w <= 0 || h <= 0)
    return NULL;
  const uint64_t n = (uint64_t)w * (uint64_t)h;
  if (n > (uint64_t)SIZE_MAX)
    return NULL;
  return (uint8_t *)malloc((size_t)n);
}

/*
 * Resamples one chroma plane of sw x sh samples, subsampled hs x vs relative
 * to luma (each 1, 2 or 4), to 4:2:0: cw x ch samples at dst_stride.
 *
 * An output sample covers a 2x2 block of luma. The source samples under that
 * block are averaged; where the source is coarser than 4:2:0 in a direction
 * (4:1:1, 4:4:1) its sample is repeated instead.
 */
static void chroma_to_420(
    const uint8_t *src, int sw, int sh, int hs, int vs,
    uint8_t *dst, int dst_stride, int cw, int ch)
{
  for (int j = 0; j < ch; ++j)
  {
    int y0 = vs == 1 ? 2 * j : (vs == 2 ? j : j / 2);
    int y1 = vs == 1 ? y0 + 1 : y0;
    if (y0 > sh - 1)
      y0 = sh - 1;
    if (y1 > sh - 1)
      y1 = sh - 1; /* odd height: the last row stands alone */
    const uint8_t *a = src + (size_t)y0 * (size_t)sw;
    const uint8_t *b = src + (size_t)y1 * (size_t)sw;
    uint8_t *d = dst + (size_t)j * (size_t)dst_stride;

    if (hs == 1)
    {
      int pairs = sw / 2;
      if (pairs > cw)
        pairs = cw;
      for (int i = 0; i < pairs; ++i)
        d[i] = (uint8_t)((a[2 * i] + a[2 * i + 1] + b[2 * i] + b[2 * i + 1] + 2) >> 2);
      for (int i = pairs; i < cw; ++i) /* odd width: the last column stands alone */
        d[i] = (uint8_t)((a[sw - 1] + b[sw - 1] + 1) >> 1);
    }
    else if (hs == 2) /* already half width: only rows to average */
    {
      const int n = sw < cw ? sw : cw;
      for (int i = 0; i < n; ++i)
        d[i] = (uint8_t)((a[i] + b[i] + 1) >> 1);
      for (int i = n; i < cw; ++i)
        d[i] = d[n - 1];
    }
    else /* quarter width: each source sample fills two */
    {
      const int n = sw < cw / 2 ? sw : cw / 2;
      for (int i = 0; i < n; ++i)
        d[2 * i] = d[2 * i + 1] = (uint8_t)((a[i] + b[i] + 1) >> 1);
      for (int i = 2 * n; i < cw; ++i) /* odd count: one more from the last sample */
      {
        const int x = i / 2 < sw ? i / 2 : sw - 1;
        d[i] = (uint8_t)((a[x] + b[x] + 1) >> 1);
      }
    }
  }
}

int32_t tjx_decompress_to_i420(
    void *dec, const uint8_t *jpg, int32_t len,
    uint8_t *y, int32_t stride_y,
    uint8_t *u, int32_t stride_u,
    uint8_t *v, int32_t stride_v,
    int32_t width, int32_t height,
    int32_t flags,
    char *err, int32_t err_len)
{
  if (!dec || !jpg || len <= 0 || !y || !u || !v || width <= 0 || height <= 0)
  {
    set_err(err, err_len, "invalid arguments");
    return -1;
  }

  int w = 0, h = 0, subsamp = 0, cs = 0;
  if (tjDecompressHeader3((tjhandle)dec, jpg, (unsigned long)len, &w, &h, &subsamp, &cs) != 0)
  {
    set_err(err, err_len, last_err((tjhandle)dec));
    return -2;
  }
  /* The caller sized its planes from these dimensions. */
  if (w != width || h != height)
  {
    set_err(err, err_len, "output size does not match the JPEG header");
    return -3;
  }
  if (ik_check_dims(w, h, err, err_len))
    return -6;
  if (cs != TJCS_YCbCr && cs != TJCS_GRAY)
  {
    set_err(err, err_len, "only YCbCr and grayscale JPEGs can be decoded to YUV planes");
    return -4;
  }

  int sy, su, sv;
  if (!i420_strides(w, stride_y, stride_u, stride_v, &sy, &su, &sv))
  {
    set_err(err, err_len, "stride smaller than the plane width");
    return -1;
  }
  const int cw = w / 2 + (w & 1), ch = h / 2 + (h & 1);

  /* Plane sizes as TurboJPEG will write them. */
  const int gray = subsamp == TJSAMP_GRAY;
  const int lw = tjPlaneWidth(0, w, subsamp), lh = tjPlaneHeight(0, h, subsamp);
  const int pw = gray ? 0 : tjPlaneWidth(1, w, subsamp);
  const int ph = gray ? 0 : tjPlaneHeight(1, h, subsamp);
  if (lw < w || lh < h || (!gray && (pw <= 0 || ph <= 0)))
  {
    set_err(err, err_len, "unsupported chroma subsampling");
    return -4;
  }

  const int direct_y = lw == w && lh == h;
  const int direct_c = subsamp == TJSAMP_420; /* then pw == cw and ph == ch */
  uint8_t *ty = NULL, *tu = NULL, *tv = NULL;
  int32_t rc = 0;

  if (!direct_y)
    ty = alloc_plane(lw, lh);
  if (!gray && !direct_c)
  {
    tu = alloc_plane(pw, ph);
    tv = alloc_plane(pw, ph);
  }
  if ((!direct_y && !ty) || (!gray && !direct_c && (!tu || !tv)))
  {
    set_err(err, err_len, "out of memory");
    rc = -5;
    goto done;
  }

  {
    unsigned char *planes[3] = {
        direct_y ? y : ty,
        gray ? NULL : (direct_c ? u : tu),
        gray ? NULL : (direct_c ? v : tv)};
    int strides[3] = {
        direct_y ? sy : lw,
        direct_c ? su : pw,
        direct_c ? sv : pw};
    if (tjDecompressToYUVPlanes(
            (tjhandle)dec, jpg, (unsigned long)len,
            planes, w, strides, h, flags) != 0)
    {
      set_err(err, err_len, last_err((tjhandle)dec));
      rc = -2;
      goto done;
    }
  }

  if (!direct_y) /* drop the padding column and rows */
  {
    for (int r = 0; r < h; ++r)
      memcpy(y + (size_t)r * (size_t)sy, ty + (size_t)r * (size_t)lw, (size_t)w);
  }
  if (gray) /* no chroma in the file: neutral */
  {
    for (int r = 0; r < ch; ++r)
    {
      memset(u + (size_t)r * (size_t)su, 128, (size_t)cw);
      memset(v + (size_t)r * (size_t)sv, 128, (size_t)cw);
    }
  }
  else if (!direct_c)
  {
    const int hs = tjMCUWidth[subsamp] / 8, vs = tjMCUHeight[subsamp] / 8;
    chroma_to_420(tu, pw, ph, hs, vs, u, su, cw, ch);
    chroma_to_420(tv, pw, ph, hs, vs, v, sv, cw, ch);
  }
  set_err(err, err_len, NULL);

done:
  free(ty);
  free(tu);
  free(tv);
  return rc;
}

int32_t tjx_compress_from_i420(
    void *enc,
    const uint8_t *y, int32_t stride_y,
    const uint8_t *u, int32_t stride_u,
    const uint8_t *v, int32_t stride_v,
    int32_t width, int32_t height,
    uint8_t **out_jpeg, int64_t *out_len,
    int32_t quality, int32_t flags,
    char *err, int32_t err_len)
{
  if (!enc || !y || !u || !v || width <= 0 || height <= 0 || !out_jpeg || !out_len)
  {
    set_err(err, err_len, "invalid arguments");
    return -1;
  }
  if (ik_check_dims(width, height, err, err_len))
    return -6;
  int sy, su, sv;
  if (!i420_strides(width, stride_y, stride_u, stride_v, &sy, &su, &sv))
  {
    set_err(err, err_len, "stride smaller than the plane width");
    return -1;
  }
  if (quality < 1)
    quality = 1;
  if (quality > 100)
    quality = 100;

  /* TurboJPEG reads a luma plane padded to even dimensions. */
  const int lw = tjPlaneWidth(0, width, TJSAMP_420);
  const int lh = tjPlaneHeight(0, height, TJSAMP_420);
  if (lw < width || lh < height)
  {
    set_err(err, err_len, "image too large");
    return -1;
  }

  const uint8_t *luma = y;
  int luma_stride = sy;
  uint8_t *padded = NULL;
  if (lw != width || lh != height)
  {
    padded = alloc_plane(lw, lh);
    if (!padded)
    {
      set_err(err, err_len, "out of memory");
      return -5;
    }
    /* Repeat the last column and row, as libjpeg does to fill out a block. */
    for (int r = 0; r < height; ++r)
    {
      uint8_t *d = padded + (size_t)r * (size_t)lw;
      memcpy(d, y + (size_t)r * (size_t)sy, (size_t)width);
      if (lw > width)
        d[width] = d[width - 1];
    }
    if (lh > height)
      memcpy(padded + (size_t)height * (size_t)lw,
             padded + (size_t)(height - 1) * (size_t)lw, (size_t)lw);
    luma = padded;
    luma_stride = lw;
  }

  unsigned long jpegSize = 0;
  const unsigned char *planes[3] = {luma, u, v};
  int strides[3] = {luma_stride, su, sv};
  int rc = tjCompressFromYUVPlanes(
      (tjhandle)enc, planes,
      width, strides, height, TJSAMP_420,
      out_jpeg, &jpegSize, quality, flags);
  free(padded);
  if (rc != 0)
  {
    set_err(err, err_len, last_err((tjhandle)enc));
    return -2;
  }
  *out_len = (int64_t)jpegSize;
  set_err(err, err_len, NULL);
  return 0;
}

/* ---------- Transform (rotate/flip/crop) ---------- */
int32_t tjx_transform_simple(
    const uint8_t *in_jpeg, int32_t in_len,
    int32_t op, int32_t options,
    int32_t crop_x, int32_t crop_y, int32_t crop_w, int32_t crop_h,
    uint8_t **out_jpeg, int64_t *out_len,
    int32_t flags,
    char *err, int32_t err_len)
{
  if (!in_jpeg || in_len <= 0 || !out_jpeg || !out_len)
  {
    set_err(err, err_len, "invalid arguments");
    return -1;
  }

  tjhandle h = tjInitTransform();
  if (!h)
  {
    set_err(err, err_len, "tjInitTransform failed");
    return -2;
  }

  /* A transform holds every coefficient of the image in memory. */
  int src_w = 0, src_h = 0, src_subsamp = 0, src_cs = 0;
  if (tjDecompressHeader3(h, in_jpeg, (unsigned long)in_len, &src_w, &src_h, &src_subsamp, &src_cs) != 0)
  {
    set_err(err, err_len, last_err(h));
    tjDestroy(h);
    return -3;
  }
  if (ik_check_dims(src_w, src_h, err, err_len))
  {
    tjDestroy(h);
    return -6;
  }

  tjtransform xform;
  memset(&xform, 0, sizeof(xform));
  xform.op = op;
  xform.options = options;
  if (crop_w > 0 && crop_h > 0)
  {
    xform.r.x = crop_x;
    xform.r.y = crop_y;
    xform.r.w = crop_w;
    xform.r.h = crop_h;
    xform.options |= TJX_OPT_CROP; /* ensure crop bit is set */
  }

  unsigned long outSize = 0;
  int rc = tjTransform(
      h, in_jpeg, (unsigned long)in_len, 1,
      out_jpeg, &outSize,
      &xform, flags);

  if (rc != 0)
  {
    set_err(err, err_len, last_err(h));
    tjDestroy(h);
    return -3;
  }

  *out_len = (int64_t)outSize;
  set_err(err, err_len, NULL);
  tjDestroy(h);
  return 0;
}

/* --- helpers to map our stable enums -> TurboJPEG macros --- */
static int _map_op_to_tjx(int op_)
{
  switch (op_)
  {
  case TJX_OP_HFLIP_:
    return TJXOP_HFLIP;
  case TJX_OP_VFLIP_:
    return TJXOP_VFLIP;
  case TJX_OP_TRANSPOSE_:
    return TJXOP_TRANSPOSE;
  case TJX_OP_TRANSVERSE_:
    return TJXOP_TRANSVERSE;
  case TJX_OP_ROT90_:
    return TJXOP_ROT90;
  case TJX_OP_ROT180_:
    return TJXOP_ROT180;
  case TJX_OP_ROT270_:
    return TJXOP_ROT270;
  case TJX_OP_NONE_:
  default:
    return TJXOP_NONE;
  }
}

static int _map_opts_to_tjx(int opts_)
{
  int o = 0;
  if (opts_ & TJX_OPT_PERFECT_)
    o |= TJXOPT_PERFECT;
  if (opts_ & TJX_OPT_TRIM_)
    o |= TJXOPT_TRIM;
  if (opts_ & TJX_OPT_CROP_)
    o |= TJXOPT_CROP;
  if (opts_ & TJX_OPT_GRAY_)
    o |= TJXOPT_GRAY;
  if (opts_ & TJX_OPT_NOOUTPUT_)
    o |= TJXOPT_NOOUTPUT;
  return o;
}

/* ---------- size helpers ---------- */
int32_t tjx_buf_size(int32_t w, int32_t h, int32_t subsamp, int64_t *out)
{
  if (!out || w <= 0 || h <= 0)
    return -1;
  *out = (int64_t)tjBufSize(w, h, subsamp);
  return 0;
}

int32_t tjx_buf_size_yuv2(int32_t w, int32_t pad, int32_t h, int32_t subsamp, int64_t *out)
{
  if (!out || w <= 0 || h <= 0)
    return -1;
  *out = (int64_t)tjBufSizeYUV2(w, pad, h, subsamp);
  return 0;
}

/* ---------- scaling factors ---------- */
int32_t tjx_get_scaling_factors(
    int32_t *out_num, int32_t *out_den, int32_t max,
    int32_t *out_count,
    char *err, int32_t err_len)
{
  int n = 0;
  tjscalingfactor *s = tjGetScalingFactors(&n);
  if (out_count)
    *out_count = n;
  if (!s)
  {
    set_err(err, err_len, "tjGetScalingFactors failed");
    return -1;
  }
  if (out_num && out_den && max > 0)
  {
    int m = (n < max) ? n : max;
    for (int i = 0; i < m; ++i)
    {
      out_num[i] = s[i].num;
      out_den[i] = s[i].denom;
    }
  }
  set_err(err, err_len, NULL);
  return 0;
}

/* ---------- free ---------- */
void tjx_free(uint8_t *p)
{
  if (p)
    tjFree(p);
}
