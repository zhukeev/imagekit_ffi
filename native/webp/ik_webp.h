#ifndef IK_WEBP_H_
#define IK_WEBP_H_

#include <stdint.h>

// Export macro for Windows DLL
#ifdef _WIN32
  #define IK_EXPORT __declspec(dllexport)
#else
  #define IK_EXPORT __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

// Pixel format tags used by Dart side.
enum {
  IK_WEBP_FMT_RGB  = 1,
  IK_WEBP_FMT_BGR  = 2,
  IK_WEBP_FMT_RGBA = 3,
  IK_WEBP_FMT_BGRA = 4,
  IK_WEBP_FMT_ARGB = 5,
  IK_WEBP_FMT_ABGR = 6,
};

// Version -> NUL-terminated string into `out` (cap includes trailing NUL).
IK_EXPORT int ik_webp_version_str(uint8_t* out, int cap);

// Header probing. Returns 0 on success; sets out_w/out_h.
IK_EXPORT int ik_webp_get_info(const uint8_t* data, int len,
                               int* out_w, int* out_h,
                               uint8_t* err, int err_cap);

// Decode into caller-provided buffer with optional pitch (0=tight).
IK_EXPORT int ik_webp_decode_to_pixels(const uint8_t* data, int len,
                                       uint8_t* out, int out_pitch,
                                       int out_w, int out_h,
                                       int pixel_format,
                                       uint8_t* err, int err_cap);

// `lossless` argument: lossless when `subsampling` is 4:4:4, lossy otherwise.
#define IK_WEBP_LOSSLESS_BY_SUBSAMPLING (-1)

// Encode from pixels with specified pixel_format, pitch and quality (0..100).
// On success returns 0 and sets *out/*out_len. Free with ik_webp_free().
IK_EXPORT int ik_webp_encode_from_pixels_ex(const uint8_t* pixels,
                                            int width, int pitch, int height,
                                            int pixel_format,
                                            int subsampling,    // Subsampling enum: 0=4:4:4, 1=4:2:2, 2=4:2:0
                                            int32_t quality,    // 0..100, lossy only
                                            int32_t lossless,   // 0, 1 or IK_WEBP_LOSSLESS_BY_SUBSAMPLING
                                            int32_t method,     // 0 (fastest) .. 6 (smallest)
                                            int32_t sharp_yuv,  // lossy only: sharp RGB -> YUV 4:2:0
                                            int32_t near_lossless, // lossless only: 100 = exact, lower alters pixels
                                            uint8_t** out, int64_t* out_len,
                                            uint8_t* err, int err_cap);

// Simple pixel-domain transform pipeline:
// - Decode to RGBA
// - Apply rotate/flip/transpose and optional crop
// - Encode back to WebP in the source's mode: lossless, or lossy quality 90,
//   with `method` and `sharp_yuv` as in ik_webp_encode_from_pixels_ex
//
// `op` follows the Dart TransformOp enum (0=none, 1=hflip, 2=vflip,
// 3=transpose, 4=transverse, 5=rot90, 6=rot180, 7=rot270). Crop is applied
// when `options` has XformOptions.crop (1 << 2) and cropW/cropH > 0.
IK_EXPORT int ik_webp_transform_simple(const uint8_t* data, int len,
                                       int op, int options,
                                       int cropX, int cropY, int cropW, int cropH,
                                       uint8_t** out, int64_t* out_len,
                                       int flags,
                                       int method, int sharp_yuv,
                                       uint8_t* err, int err_cap);

// Frees a buffer returned by the encoder.
IK_EXPORT void ik_webp_free(uint8_t* p);

// ---- Animation (ik_webp_anim.c, needs libwebpmux + libwebpdemux) ----

// Decodes every frame, composited onto the canvas, as RGBA.
// *out_frames: count * w * h * 4 bytes; *out_durations: count int32 (ms).
// Both are freed with ik_webp_free. A still image decodes to one frame.
IK_EXPORT int ik_webp_anim_decode(const uint8_t* data, int len,
                                  uint8_t** out_frames,
                                  int32_t** out_durations, int* out_count,
                                  int* out_w, int* out_h, int* out_loop,
                                  uint8_t* err, int err_cap);

// Encodes `count` RGBA frames (each w * h * 4 bytes, contiguous) with
// per-frame durations in ms. loop_count 0 = forever. lossless != 0 ignores
// quality and sharp_yuv. method is 0 (fastest) .. 6 (smallest). Free the
// result with ik_webp_free.
IK_EXPORT int ik_webp_anim_encode(const uint8_t* frames, int w, int h,
                                  int count, const int32_t* durations_ms,
                                  int loop_count, int quality, int lossless,
                                  int method, int sharp_yuv,
                                  uint8_t** out, int64_t* out_len,
                                  uint8_t* err, int err_cap);

#ifdef __cplusplus
}
#endif

#endif // IK_WEBP_H_
