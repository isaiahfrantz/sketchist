import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gutterpen/bridge/stroke.dart';
import 'package:gutterpen/raster.dart';
import 'package:gutterpen/raster_pane.dart';

import 'raster_test.dart' show FakeRasterBackend;

void main() {
  testWidgets('RasterPane paints loaded tiles without exceptions',
      (tester) async {
    final backend = FakeRasterBackend();
    final images = FfiTileImages(backend);
    final c = StrokeController(
      backend: backend,
      surface: 1,
      images: images,
    );
    await c.begin('core.pen');
    // codec decoding needs the real async zone, not the widget-test fake clock
    await tester.runAsync(
      () => c.feed(const [SampleDto(x: 10, y: 10, t: 0, pressure: 0.5)]),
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
    final images = FfiTileImages(_DeadBackend());
    await tester.pumpWidget(RasterPane(tiles: images));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(images.loaded, isEmpty);
    images.dispose();
  });
}

class _DeadBackend extends FakeRasterBackend {
  @override
  Future<int> beginStroke(int surface, String toolId) async => -1;

  @override
  Future<List<DirtyTile>> push(int session, List<SampleDto> samples) async =>
      const [];

  @override
  Future<Uint8List> tilePng(int surface, int tx, int ty) async =>
      Uint8List(0);
}