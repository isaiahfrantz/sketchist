import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/bridge/selection.dart';
import 'package:sketchist/editor_widgets.dart';

void main() {
  test('isolate resampling matches the synchronous pixel algorithm', () async {
    final clip = ClipDto(
      data: Uint8List.fromList([
        255, 0, 0, 255,
        0, 255, 0, 128,
        0, 0, 255, 255,
        255, 255, 255, 0,
      ]),
      width: 2,
      height: 2,
      ox: 0,
      oy: 0,
    );
    final paste = FloatingPaste(
      clip: clip,
      rect: Rect.fromLTWH(10, 20, 4, 6),
      rotation: 0.3,
      flipH: true,
    );
    final expected = resampleFloatingPaste(paste);
    final actual = await resampleFloatingPasteAsync(paste);
    expect(actual.width, expected.width);
    expect(actual.height, expected.height);
    expect(actual.ox, expected.ox);
    expect(actual.oy, expected.oy);
    expect(actual.data, expected.data);
  });
}
