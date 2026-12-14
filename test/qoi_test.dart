import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/conformance.dart';

void main() {
  codecConformance(
    'qoi',
    QoiCodec.new,
    fixtures: {'qoi/rgba.qoi': 'qoi/rgba.rgba', 'qoi/rgb.qoi': 'qoi/rgb.rgba'},
  );

  test('writes 3 channels without alpha, 4 with', () {
    final qoi = QoiCodec();
    final px = qoi.decode(qoi.encode(List.filled(16, 200).toBytes(), 2, 2));
    final rgb = qoi.encode(
      qoi.decode(qoi.encode(px, 2, 2), pixelFormat: PixelFormat.rgb),
      2,
      2,
      pixelFormat: PixelFormat.rgb,
    );
    expect(rgb[12], 3); // channels byte in the header
    expect(qoi.encode(px, 2, 2)[12], 4);
  });
}

extension on List<int> {
  Uint8List toBytes() => Uint8List.fromList(this);
}
