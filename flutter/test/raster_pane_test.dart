import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/bridge/stroke.dart';
import 'package:sketchist/raster.dart';
import 'package:sketchist/raster_pane.dart';

import 'raster_test.dart' show FakeRasterBackend;

void main() {
  testWidgets('RasterPane paints loaded tiles without exceptions',
      (tester) async {
    final backend = FakeRasterBackend();
    final images = FfiTileImages();
    final c = StrokeController(
      backend: backend,
      surface: 1,
      images: images,
    );
    await c.begin('core.pen', tileSize: 2);
    // codec decoding needs the real async zone, not the widget-test fake clock
    await tester.runAsync(
      () => c.feed(const [SampleDto(x: 10, y: 10, t: 0, pressure: 0.5, pointerKind: PointerKindDto.pen, buttons: 0, tiltX: 0.0, tiltY: 0.0)]),
    );
    expect(images.loaded.length, 2, reason: 'fixture sanity');

    await tester.pumpWidget(RasterPane(tiles: images));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(CustomPaint), findsOneWidget);

    await c.end();
    images.dispose();
  });

  testWidgets('RasterPane survives a dead session (no png bytes)',
      (tester) async {
    final images = FfiTileImages();
    await tester.pumpWidget(RasterPane(tiles: images));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(images.loaded, isEmpty);
    images.dispose();
  });
}
