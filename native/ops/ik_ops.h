/*
 * Pixel operations for imagekit_ffi: rotate, flip, crop and resize on raw
 * pixel buffers, and the EXIF orientation of a file. No codec is involved.
 *
 * Conventions for every function:
 *   - [bpp] is the bytes per pixel: 1, 3 or 4. The geometric operations move
 *     whole pixels and do not care what the bytes mean.
 *   - A stride is the distance in bytes from one row to the next; 0 means
 *     tightly packed. Bytes between the end of a row and the next row are
 *     never read and never written.
 *   - The caller allocates every buffer. Nothing is allocated for the result
 *     here, so the caller can free it with its own allocator.
 *   - Returns 0 on success, IK_OPS_EARG for bad arguments (nothing is
 *     written), IK_OPS_ENOMEM when working memory could not be allocated.
 */
#ifndef IK_OPS_H
#define IK_OPS_H

#include <stdint.h>

#include "../common/ik_geometry.h"
#include "../common/ik_pixel.h"

#ifdef __cplusplus
extern "C" {
#endif

enum {
  IK_OPS_OK = 0,
  IK_OPS_EARG = -1,
  IK_OPS_ENOMEM = -2,
};

/* The transform ids (IK_OP_*) are in ik_geometry.h; they match the Dart
 * `TransformOp` enum. */

/* Resize filters. The ids match the Dart `ResizeFilter` enum. */
enum {
  /* Mitchell when shrinking, Catmull-Rom when growing. A side shrunk to a
   * quarter or less is first averaged down by a whole factor with the box
   * filter, to no less than twice the target. */
  IK_FILTER_AUTO = 0,
  IK_FILTER_NEAREST = 1,  /* point sampling */
  IK_FILTER_BOX = 2,
  IK_FILTER_BILINEAR = 3, /* triangle */
  IK_FILTER_BICUBIC = 4,  /* Catmull-Rom */
  IK_FILTER_MITCHELL = 5,
};

/* Resize flags. */
enum {
  /* The alpha channel is not used to weight the colours. With real
   * transparency that lets the colour of transparent pixels bleed into
   * their neighbours. A picture found to be fully opaque is resized this
   * way without the flag: the weights would all be one. */
  IK_RESIZE_NO_ALPHA_WEIGHT = 1 << 0,
  /* Filter in linear light: the bytes are taken as sRGB. Slower. */
  IK_RESIZE_SRGB = 1 << 1,
};

/* Convert flags. */
enum {
  /* Composite every pixel over the background colour first; the result is
   * opaque. Without it, a format without alpha just drops the channel and
   * keeps the colour, as the decoders do. */
  IK_CONVERT_FLATTEN = 1 << 0,
};

IK_EXPORT int ik_ops_version_str(uint8_t *out, int out_cap);

/* Writes [src] transformed by [op] into [dst], which must not overlap it.
 * [dst] is [w] x [h] pixels, or [h] x [w] for TRANSPOSE, TRANSVERSE, ROT90
 * and ROT270. */
IK_EXPORT int ik_ops_transform(const uint8_t *src, int w, int h,
                               int src_stride, int bpp, int op, uint8_t *dst,
                               int dst_stride);

/* Transforms [px] in place. Only the transforms that keep the size: NONE,
 * HFLIP, VFLIP and ROT180. */
IK_EXPORT int ik_ops_transform_in_place(uint8_t *px, int w, int h, int stride,
                                        int bpp, int op);

/* Copies the [cw] x [ch] rectangle at ([x], [y]) into [dst], which must not
 * overlap [src]. The rectangle must lie inside the image. */
IK_EXPORT int ik_ops_crop(const uint8_t *src, int w, int h, int src_stride,
                          int bpp, int x, int y, int cw, int ch, uint8_t *dst,
                          int dst_stride);

/* Resizes [src] ([sw] x [sh]) into [dst] ([dw] x [dh]), which must not
 * overlap it. [pixel_format] is a `PixelFormat` id: it tells where the alpha
 * channel is, so that colours are weighted by it. Edges are clamped. The same
 * size copies the pixels unchanged, whatever the filter. */
IK_EXPORT int ik_ops_resize(const uint8_t *src, int sw, int sh, int src_stride,
                            uint8_t *dst, int dw, int dh, int dst_stride,
                            int pixel_format, int filter, int flags);

/* Converts [src] from one `PixelFormat` id to another into [dst], which must
 * not overlap it: channel order, adding or dropping alpha, gray (BT.601
 * luma). [background] is 0xRRGGBB and only used with IK_CONVERT_FLATTEN. */
IK_EXPORT int ik_ops_convert(const uint8_t *src, int w, int h, int src_stride,
                             int src_format, uint8_t *dst, int dst_stride,
                             int dst_format, uint32_t background, int flags);

/* Makes [px] gray in place without changing its format: red, green and blue
 * all become the BT.601 luma, alpha stays. A gray image is left as it is. */
IK_EXPORT int ik_ops_desaturate(uint8_t *px, int w, int h, int stride,
                                int pixel_format);

/* 1 when no pixel is transparent (always, for a format without alpha), 0
 * when at least one is, IK_OPS_EARG for bad arguments. */
IK_EXPORT int ik_ops_is_opaque(const uint8_t *px, int w, int h, int stride,
                               int pixel_format);

/* The EXIF orientation of the JPEG, PNG or WebP file in [data]: 1 to 8, as
 * the Exif tag counts them. 1, upright, when the file carries none, is
 * another format, or does not parse. Never reads past [len] bytes.
 *
 *   1 upright          2 mirrored left to right
 *   3 turned half      4 mirrored top to bottom
 *   5 transposed       6 needs a quarter turn clockwise
 *   7 transversed      8 needs a quarter turn counterclockwise
 *
 * Applying it is left to the caller: 2 is IK_OP_HFLIP, 3 IK_OP_ROT180,
 * 4 IK_OP_VFLIP, 5 IK_OP_TRANSPOSE, 6 IK_OP_ROT90, 7 IK_OP_TRANSVERSE and
 * 8 IK_OP_ROT270. */
IK_EXPORT int ik_ops_exif_orientation(const uint8_t *data, int len);

#ifdef __cplusplus
}
#endif

#endif /* IK_OPS_H */
