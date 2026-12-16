/* EXIF orientation of a JPEG, PNG or WebP file, read from the bytes of the
 * file without any library. See ik_ops_exif_orientation in ik_ops.h.
 *
 * Every offset and length here comes from the file and is checked against
 * what is left of it before it is used: a file can lie about all of them. */
#include <stddef.h>
#include <string.h>

#include "ik_ops.h"

static uint32_t rd16(const uint8_t *p, int big_endian) {
  return big_endian ? ((uint32_t)p[0] << 8) | p[1]
                    : ((uint32_t)p[1] << 8) | p[0];
}

static uint32_t rd32(const uint8_t *p, int big_endian) {
  return big_endian ? ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
                          ((uint32_t)p[2] << 8) | p[3]
                    : ((uint32_t)p[3] << 24) | ((uint32_t)p[2] << 16) |
                          ((uint32_t)p[1] << 8) | p[0];
}

/* The Orientation tag (0x0112) of the first directory of a TIFF structure,
 * which is what an Exif block is. */
static int tiff_orientation(const uint8_t *t, size_t n) {
  if (n < 8) return 1;
  int big_endian;
  if (t[0] == 'I' && t[1] == 'I') {
    big_endian = 0;
  } else if (t[0] == 'M' && t[1] == 'M') {
    big_endian = 1;
  } else {
    return 1;
  }
  if (rd16(t + 2, big_endian) != 42) return 1;
  const size_t dir = rd32(t + 4, big_endian);
  if (dir > n - 2) return 1;
  const uint32_t count = rd16(t + dir, big_endian);
  const uint8_t *entry = t + dir + 2;
  size_t left = n - dir - 2;
  for (uint32_t i = 0; i < count && left >= 12; ++i, entry += 12, left -= 12) {
    if (rd16(entry, big_endian) != 0x0112) continue;
    const uint32_t type = rd16(entry + 2, big_endian);
    uint32_t value;
    if (rd32(entry + 4, big_endian) != 1) return 1;
    if (type == 3) { /* SHORT, what the standard says */
      value = rd16(entry + 8, big_endian);
    } else if (type == 4) { /* LONG, which some writers use */
      value = rd32(entry + 8, big_endian);
    } else {
      return 1;
    }
    return value >= 1 && value <= 8 ? (int)value : 1;
  }
  return 1;
}

/* JPEG: an APP1 segment that starts with "Exif\0\0", before the image data. */
static int jpeg_orientation(const uint8_t *d, size_t n) {
  size_t p = 2;
  while (n - p >= 4) {
    if (d[p] != 0xFF) return 1;
    const uint8_t marker = d[p + 1];
    if (marker == 0xFF) { /* a fill byte before the marker */
      ++p;
      continue;
    }
    if (marker == 0xDA || marker == 0xD9) return 1; /* image data, or the end */
    if ((marker >= 0xD0 && marker <= 0xD8) || marker == 0x01) {
      p += 2; /* a marker without a length */
      continue;
    }
    const size_t len = ((size_t)d[p + 2] << 8) | d[p + 3];
    if (len < 2 || len > n - p - 2) return 1;
    if (marker == 0xE1 && len >= 8 && !memcmp(d + p + 4, "Exif\0\0", 6)) {
      return tiff_orientation(d + p + 10, len - 8);
    }
    p += 2 + len;
  }
  return 1;
}

/* PNG: an eXIf chunk, which may come before or after the image data. */
static int png_orientation(const uint8_t *d, size_t n) {
  size_t p = 8;
  while (n - p >= 12) {
    const size_t len = rd32(d + p, 1);
    if (len > n - p - 12) return 1;
    if (!memcmp(d + p + 4, "eXIf", 4)) return tiff_orientation(d + p + 8, len);
    if (!memcmp(d + p + 4, "IEND", 4)) return 1;
    p += 12 + len;
  }
  return 1;
}

/* WebP: an EXIF chunk of the RIFF container. */
static int webp_orientation(const uint8_t *d, size_t n) {
  size_t p = 12;
  while (n - p >= 8) {
    const size_t len = rd32(d + p + 4, 0);
    if (len > n - p - 8) return 1;
    if (!memcmp(d + p, "EXIF", 4)) {
      const uint8_t *t = d + p + 8;
      size_t tn = len;
      /* Some writers put the JPEG prefix in front of it. */
      if (tn >= 6 && !memcmp(t, "Exif\0\0", 6)) {
        t += 6;
        tn -= 6;
      }
      return tiff_orientation(t, tn);
    }
    /* A chunk of odd length is followed by a padding byte. */
    const size_t step = 8 + len + (len & 1);
    if (step > n - p) return 1;
    p += step;
  }
  return 1;
}

int ik_ops_exif_orientation(const uint8_t *data, int len) {
  if (!data || len < 12) return 1;
  const size_t n = (size_t)len;
  if (data[0] == 0xFF && data[1] == 0xD8) return jpeg_orientation(data, n);
  if (!memcmp(data, "\x89PNG\r\n\x1a\n", 8)) return png_orientation(data, n);
  if (!memcmp(data, "RIFF", 4) && !memcmp(data + 8, "WEBP", 4)) {
    return webp_orientation(data, n);
  }
  return 1;
}
