#include "imagekit_bmp.h"

#include <stdlib.h>
#include <string.h>
#include <stdio.h>

#define FLAGS_BOTTOM_UP 2

// PixelFormat значения должны совпадать с Dart enum PixelFormat.*.value
// enum PixelFormat {
//   rgb(0,3), bgr(1,3), rgbx(2,4), bgrx(3,4),
//   xbgr(4,4), xrgb(5,4), gray(6,1),
//   rgba(7,4), bgra(8,4), abgr(9,4), argb(10,4),
//   cmyk(11,4)
// };

static void set_error(char* err, int err_cap, const char* msg) {
    if (!err || err_cap <= 0) return;
    if (!msg) {
        err[0] = '\0';
        return;
    }
    snprintf(err, (size_t)err_cap, "%s", msg);
}

static uint16_t read_le_u16(const uint8_t* p) {
    return (uint16_t)p[0] | (uint16_t)((uint16_t)p[1] << 8);
}

static uint32_t read_le_u32(const uint8_t* p) {
    return (uint32_t)p[0]
        | ((uint32_t)p[1] << 8)
        | ((uint32_t)p[2] << 16)
        | ((uint32_t)p[3] << 24);
}

static int32_t read_le_i32(const uint8_t* p) {
    return (int32_t)read_le_u32(p);
}

static void write_le_u16(uint8_t* p, uint16_t v) {
    p[0] = (uint8_t)(v & 0xFF);
    p[1] = (uint8_t)((v >> 8) & 0xFF);
}

static void write_le_u32(uint8_t* p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFF);
    p[1] = (uint8_t)((v >> 8) & 0xFF);
    p[2] = (uint8_t)((v >> 16) & 0xFF);
    p[3] = (uint8_t)((v >> 24) & 0xFF);
}

static int pixel_format_bpp(int fmt) {
    switch (fmt) {
        case 0: // rgb
        case 1: // bgr
            return 3;
        case 2: // rgbx
        case 3: // bgrx
        case 4: // xbgr
        case 5: // xrgb
        case 7: // rgba
        case 8: // bgra
        case 9: // abgr
        case 10: // argb
        case 11: // cmyk (но для BMP не поддерживаем)
            return 4;
        case 6: // gray
            return 1;
        default:
            return 0;
    }
}

// src → RGBA
static int read_pixel_rgba(const uint8_t* src, int fmt,
                           uint8_t* r, uint8_t* g, uint8_t* b, uint8_t* a) {
    switch (fmt) {
        case 0: // rgb
            *r = src[0];
            *g = src[1];
            *b = src[2];
            *a = 255;
            return 1;
        case 1: // bgr
            *b = src[0];
            *g = src[1];
            *r = src[2];
            *a = 255;
            return 1;
        case 2: // rgbx
            *r = src[0];
            *g = src[1];
            *b = src[2];
            *a = 255;
            return 1;
        case 3: // bgrx
            *b = src[0];
            *g = src[1];
            *r = src[2];
            *a = 255;
            return 1;
        case 4: // xbgr
            *b = src[1];
            *g = src[2];
            *r = src[3];
            *a = 255;
            return 1;
        case 5: // xrgb
            *r = src[1];
            *g = src[2];
            *b = src[3];
            *a = 255;
            return 1;
        case 6: { // gray
            uint8_t y = src[0];
            *r = *g = *b = y;
            *a = 255;
            return 1;
        }
        case 7: // rgba
            *r = src[0];
            *g = src[1];
            *b = src[2];
            *a = src[3];
            return 1;
        case 8: // bgra
            *b = src[0];
            *g = src[1];
            *r = src[2];
            *a = src[3];
            return 1;
        case 9: // abgr
            *a = src[0];
            *b = src[1];
            *g = src[2];
            *r = src[3];
            return 1;
        case 10: // argb
            *a = src[0];
            *r = src[1];
            *g = src[2];
            *b = src[3];
            return 1;
        case 11: // cmyk (не поддерживаем для BMP)
        default:
            return 0;
    }
}

// RGBA → dst в pixel_format
static int write_pixel_from_rgba(uint8_t* dst, int fmt,
                                 uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
    switch (fmt) {
        case 0: // rgb
            dst[0] = r; dst[1] = g; dst[2] = b;
            return 1;
        case 1: // bgr
            dst[0] = b; dst[1] = g; dst[2] = r;
            return 1;
        case 2: // rgbx
            dst[0] = r; dst[1] = g; dst[2] = b; dst[3] = 255;
            return 1;
        case 3: // bgrx
            dst[0] = b; dst[1] = g; dst[2] = r; dst[3] = 255;
            return 1;
        case 4: // xbgr
            dst[0] = 255; dst[1] = b; dst[2] = g; dst[3] = r;
            return 1;
        case 5: // xrgb
            dst[0] = 255; dst[1] = r; dst[2] = g; dst[3] = b;
            return 1;
        case 6: { // gray
            // Y ≈ 0.299R + 0.587G + 0.114B
            uint8_t y = (uint8_t)((77 * (int)r + 150 * (int)g + 29 * (int)b + 128) >> 8);
            dst[0] = y;
            return 1;
        }
        case 7: // rgba
            dst[0] = r; dst[1] = g; dst[2] = b; dst[3] = a;
            return 1;
        case 8: // bgra
            dst[0] = b; dst[1] = g; dst[2] = r; dst[3] = a;
            return 1;
        case 9: // abgr
            dst[0] = a; dst[1] = b; dst[2] = g; dst[3] = r;
            return 1;
        case 10: // argb
            dst[0] = a; dst[1] = r; dst[2] = g; dst[3] = b;
            return 1;
        case 11: // cmyk
        default:
            return 0;
    }
}

// Общий парсер заголовка BMP, используется и в get_header, и в decode.
static int parse_bmp_header(
    const uint8_t* data,
    int data_len,
    int* out_width,
    int* out_height,
    int* out_bit_count,
    uint32_t* out_off_bits,
    char* err,
    int err_cap
) {
    if (!data || data_len < 54) {
        set_error(err, err_cap, "BMP too small");
        return -1;
    }

    if (data[0] != 0x42 || data[1] != 0x4D) { // 'B','M'
        set_error(err, err_cap, "Not a BMP (missing 'BM' signature)");
        return -2;
    }

    uint32_t bfOffBits = read_le_u32(data + 10);

    const uint8_t* info = data + 14;
    uint32_t biSize = read_le_u32(info + 0);
    if (biSize < 40) {
        set_error(err, err_cap, "Unsupported BMP header size");
        return -3;
    }

    int32_t biWidth  = read_le_i32(info + 4);
    int32_t biHeight = read_le_i32(info + 8);
    uint16_t biPlanes = read_le_u16(info + 12);
    uint16_t biBitCount = read_le_u16(info + 14);
    uint32_t biCompression = read_le_u32(info + 16);

    if (biPlanes != 1) {
        set_error(err, err_cap, "Invalid BMP planes");
        return -4;
    }
    if (biBitCount != 24 && biBitCount != 32) {
        set_error(err, err_cap, "Only 24-bit and 32-bit BMP are supported");
        return -5;
    }
    if (biCompression != 0) { // BI_RGB
        set_error(err, err_cap, "Compressed BMP not supported");
        return -6;
    }
    if (biWidth <= 0 || biHeight == 0) {
        set_error(err, err_cap, "Invalid BMP dimensions");
        return -7;
    }

    int absHeight = (biHeight > 0) ? biHeight : -biHeight;
    uint32_t rowStride;
    if (biBitCount == 24) {
        rowStride = (uint32_t)(((biWidth * 3) + 3) & ~3u);
    } else {
        rowStride = (uint32_t)(biWidth * 4);
    }
    uint64_t needed = (uint64_t)bfOffBits + (uint64_t)rowStride * (uint64_t)absHeight;
    if (needed > (uint64_t)data_len) {
        set_error(err, err_cap, "BMP data truncated");
        return -8;
    }

    if (out_width) *out_width = biWidth;
    if (out_height) *out_height = biHeight; // знак важен (top-down vs bottom-up)
    if (out_bit_count) *out_bit_count = biBitCount;
    if (out_off_bits) *out_off_bits = bfOffBits;

    return 0;
}

/* =========================== Public API ============================ */

int bmpx_version_str(uint8_t* out, int out_cap) {
    if (!out || out_cap <= 0) return -1;
    const char* ver = "imagekit_bmp 1.0.0";
    snprintf((char*)out, (size_t)out_cap, "%s", ver);
    return 0;
}

int bmpx_get_header(
    const uint8_t* data,
    int data_len,
    int* out_width,
    int* out_height,
    int* out_colorspace,
    char* err,
    int err_cap
) {
    int width = 0;
    int height = 0;
    int bitCount = 0;
    uint32_t offBits = 0;
    (void)offBits;

    int rc = parse_bmp_header(data, data_len, &width, &height, &bitCount, &offBits, err, err_cap);
    if (rc != 0) return rc;

    if (out_width) *out_width = width;
    if (out_height) *out_height = (height > 0) ? height : -height; // в Header.height всегда положительная
    if (out_colorspace) *out_colorspace = 0; // для BMP: 0

    return 0;
}

int bmpx_decode_to_pixels(
    const uint8_t* data,
    int data_len,
    uint8_t* out_pixels,
    int out_stride,
    int out_width,
    int out_height,
    int pixel_format,
    int flags,
    char* err,
    int err_cap
) {
    (void)flags; // сейчас не используем

    if (!data || !out_pixels) {
        set_error(err, err_cap, "Null pointer");
        return -1;
    }

    int width = 0;
    int heightSigned = 0;
    int bitCount = 0;
    uint32_t offBits = 0;

    int rc = parse_bmp_header(data, data_len, &width, &heightSigned, &bitCount, &offBits, err, err_cap);
    if (rc != 0) return rc;

    int absHeight = (heightSigned > 0) ? heightSigned : -heightSigned;
    int topDown = (heightSigned < 0) ? 1 : 0;

    if (width != out_width || absHeight != out_height) {
        set_error(err, err_cap, "BMP header size mismatch with requested output size");
        return -2;
    }

    int out_bpp = pixel_format_bpp(pixel_format);
    if (out_bpp == 0 || pixel_format == 11 /* cmyk */) {
        set_error(err, err_cap, "Unsupported PixelFormat for BMP decode");
        return -3;
    }

    if (out_stride == 0) {
        out_stride = out_width * out_bpp;
    }

    uint32_t srcRowStride;
    if (bitCount == 24) {
        srcRowStride = (uint32_t)(((width * 3) + 3) & ~3u);
    } else {
        srcRowStride = (uint32_t)(width * 4);
    }

    const uint8_t* srcBase = data + offBits;
    for (int y = 0; y < absHeight; ++y) {
        int srcY = topDown ? y : (absHeight - 1 - y);
        const uint8_t* srcRow = srcBase + (uint64_t)srcY * srcRowStride;
        uint8_t* dstRow = out_pixels + (uint64_t)y * out_stride;

        for (int x = 0; x < width; ++x) {
            const uint8_t* p;
            uint8_t r, g, b, a;
            if (bitCount == 24) {
                p = srcRow + x * 3;
                b = p[0];
                g = p[1];
                r = p[2];
                a = 255;
            } else { // 32
                p = srcRow + x * 4;
                b = p[0];
                g = p[1];
                r = p[2];
                a = p[3];
            }

            uint8_t* dst = dstRow + x * out_bpp;
            if (!write_pixel_from_rgba(dst, pixel_format, r, g, b, a)) {
                set_error(err, err_cap, "write_pixel_from_rgba failed");
                return -4;
            }
        }
    }

    return 0;
}

int bmpx_encode_from_pixels(
    const uint8_t* pixels,
    int width,
    int height,
    int in_stride,
    int pixel_format,
    int flags,
    uint8_t** out_bmp,
    int64_t* out_size,
    char* err,
    int err_cap
) {
    if (!pixels || !out_bmp || !out_size) {
        set_error(err, err_cap, "Null pointer");
        return -1;
    }
    if (width <= 0 || height <= 0) {
        set_error(err, err_cap, "Invalid dimensions");
        return -2;
    }

    int in_bpp = pixel_format_bpp(pixel_format);
    if (in_bpp == 0 || pixel_format == 11 /* cmyk */) {
        set_error(err, err_cap, "Unsupported PixelFormat for BMP encode");
        return -3;
    }

    if (in_stride <= 0) {
        in_stride = width * in_bpp;
    }

    // Выбираем формат BMP: если на входе есть альфа (bpp>=4) → 32-bit, иначе 24-bit.
    int out_bit_count = (in_bpp >= 4) ? 32 : 24;
    uint32_t pixel_bpp = (out_bit_count == 32) ? 4u : 3u;
    uint32_t rowStride;
    if (out_bit_count == 24) {
        rowStride = (uint32_t)(((width * 3) + 3) & ~3u);
    } else {
        rowStride = (uint32_t)(width * 4);
    }

    uint32_t pixelDataSize = rowStride * (uint32_t)height;
    uint32_t fileHeaderSize = 14u;
    uint32_t infoHeaderSize = 40u;
    uint32_t offBits = fileHeaderSize + infoHeaderSize;
    uint32_t fileSize = offBits + pixelDataSize;

    uint8_t* buf = (uint8_t*)malloc(fileSize);
    if (!buf) {
        set_error(err, err_cap, "Out of memory");
        return -4;
    }

    // BITMAPFILEHEADER
    buf[0] = 0x42; // 'B'
    buf[1] = 0x4D; // 'M'
    write_le_u32(buf + 2, fileSize);
    write_le_u16(buf + 6, 0);
    write_le_u16(buf + 8, 0);
    write_le_u32(buf + 10, offBits);

    // BITMAPINFOHEADER
    uint8_t* info = buf + 14;
    write_le_u32(info + 0, infoHeaderSize);
    write_le_i32(info + 4, width);

    int wantBottomUp = (flags & FLAGS_BOTTOM_UP) ? 1 : 0;
    int32_t biHeight = wantBottomUp ? (int32_t)height : (int32_t)(-height);
    write_le_i32(info + 8, biHeight);
    write_le_u16(info + 12, 1); // planes
    write_le_u16(info + 14, (uint16_t)out_bit_count);
    write_le_u32(info + 16, 0); // BI_RGB
    write_le_u32(info + 20, pixelDataSize);
    write_le_i32(info + 24, 2835); // 72 DPI ~ 2835 px/m
    write_le_i32(info + 28, 2835);
    write_le_u32(info + 32, 0);
    write_le_u32(info + 36, 0);

    uint8_t* pixelBase = buf + offBits;

    for (int y = 0; y < height; ++y) {
        int srcY = wantBottomUp ? (height - 1 - y) : y;
        const uint8_t* srcRow = pixels + (uint64_t)srcY * in_stride;
        uint8_t* dstRow = pixelBase + (uint64_t)y * rowStride;

        for (int x = 0; x < width; ++x) {
            const uint8_t* src = srcRow + x * in_bpp;
            uint8_t r, g, b, a;
            if (!read_pixel_rgba(src, pixel_format, &r, &g, &b, &a)) {
                free(buf);
                set_error(err, err_cap, "read_pixel_rgba failed");
                return -5;
            }

            if (out_bit_count == 24) {
                uint8_t* p = dstRow + x * 3;
                p[0] = b;
                p[1] = g;
                p[2] = r;
            } else {
                uint8_t* p = dstRow + x * 4;
                p[0] = b;
                p[1] = g;
                p[2] = r;
                p[3] = a;
            }
        }

        // padding для 24-bit
        if (out_bit_count == 24) {
            uint32_t used = (uint32_t)width * 3u;
            while (used < rowStride) {
                dstRow[used++] = 0;
            }
        }
    }

    *out_bmp = buf;
    *out_size = (int64_t)fileSize;
    if (err && err_cap > 0) err[0] = '\0';
    return 0;
}

void bmpx_free(uint8_t* buf) {
    if (buf) free(buf);
}