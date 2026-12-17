import 'dart:typed_data';

import 'package:test/test.dart';

import '../tool/cross_build.dart' show minLoadAlignment;

const _ptLoad = 1;
const _ptDynamic = 2;

/// A minimal ELF file: the header and one program header per entry of
/// [segments], each a (type, alignment) pair.
Uint8List _elf({required bool is64, required List<(int, int)> segments}) {
  final headerSize = is64 ? 64 : 52;
  final entrySize = is64 ? 56 : 32;
  final bytes = Uint8List(headerSize + entrySize * segments.length + 16);
  final data = ByteData.sublistView(bytes);
  bytes.setAll(0, [0x7F, 0x45, 0x4C, 0x46, is64 ? 2 : 1, 1, 1]);
  if (is64) {
    data.setUint64(0x20, headerSize, Endian.little);
    data.setUint16(0x36, entrySize, Endian.little);
    data.setUint16(0x38, segments.length, Endian.little);
  } else {
    data.setUint32(0x1C, headerSize, Endian.little);
    data.setUint16(0x2A, entrySize, Endian.little);
    data.setUint16(0x2C, segments.length, Endian.little);
  }
  for (var i = 0; i < segments.length; i++) {
    final at = headerSize + i * entrySize;
    data.setUint32(at, segments[i].$1, Endian.little);
    if (is64) {
      data.setUint64(at + 0x30, segments[i].$2, Endian.little);
    } else {
      data.setUint32(at + 0x1C, segments[i].$2, Endian.little);
    }
  }
  return bytes;
}

void main() {
  group('minLoadAlignment', () {
    test('64-bit: every loadable segment on 16 KB', () {
      final elf = _elf(
        is64: true,
        segments: [(_ptLoad, 16384), (_ptLoad, 16384)],
      );
      expect(minLoadAlignment(elf), 16384);
    });

    test('64-bit: one segment on 4 KB is what counts', () {
      final elf = _elf(
        is64: true,
        segments: [(_ptLoad, 16384), (_ptLoad, 4096), (_ptLoad, 65536)],
      );
      expect(minLoadAlignment(elf), 4096);
    });

    test('32-bit files are read with their own layout', () {
      final elf = _elf(
        is64: false,
        segments: [(_ptLoad, 65536), (_ptLoad, 16384)],
      );
      expect(minLoadAlignment(elf), 16384);
    });

    test('32-bit: one segment on 4 KB is what counts', () {
      final elf = _elf(
        is64: false,
        segments: [(_ptLoad, 4096), (_ptLoad, 16384)],
      );
      expect(minLoadAlignment(elf), 4096);
    });

    test('segments that are not loaded do not count', () {
      final elf = _elf(
        is64: true,
        segments: [(_ptDynamic, 8), (_ptLoad, 16384)],
      );
      expect(minLoadAlignment(elf), 16384);
    });

    test('a file that is not ELF is refused', () {
      final macho = Uint8List(128)..setAll(0, [0xCF, 0xFA, 0xED, 0xFE]);
      expect(() => minLoadAlignment(macho), throwsFormatException);
      expect(() => minLoadAlignment(Uint8List(8)), throwsFormatException);
    });

    test('a file without a loadable segment is refused', () {
      final elf = _elf(is64: true, segments: [(_ptDynamic, 8)]);
      expect(() => minLoadAlignment(elf), throwsFormatException);
    });

    test('a program header past the end of the file is refused', () {
      final whole = _elf(is64: true, segments: [(_ptLoad, 16384)]);
      final cut = Uint8List.sublistView(whole, 0, 80);
      expect(() => minLoadAlignment(cut), throwsFormatException);
    });
  });
}
