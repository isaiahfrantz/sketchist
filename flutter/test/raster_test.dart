import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/bridge/stroke.dart';
import 'package:sketchist/raster.dart';
import 'package:sketchist/raster_pane.dart';
import 'package:sketchist/viewport.dart';

/// UX-R3-01 lock: the raster painter must repaint on viewport transforms,
/// not only on tile uploads.
class _CountingRasterPainter extends RasterPainter {
  _CountingRasterPainter(TileImages tiles, CanvasViewport vp)
      : super(tiles: tiles, tileSize: 256, viewport: vp);

  int paints = 0;

  @override
  void paint(Canvas canvas, Size size) {
    paints++;
    super.paint(canvas, size);
  }
}

/// 2x2 opaque red PNG (uploaded tile fixture).
const kPngB64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGP4z8DwH4QZYAwAR8oH+WdZbrcAAAAASUVORK5CYII=';

/// In-memory backend: records calls, returns canned dirty tiles. The real
/// [FfiRasterBackend] needs the native lib and is exercised on-device.
class FakeRasterBackend implements RasterBackend {
  int next = 1;
  final surfaces = <int>[];
  final closedSurfaces = <int>[];
  final sessions = <int>[];
  final closedSessions = <int>[];
  final pushes = <int>[];
  final begunTools = <String>[];
  final configs = <ToolConfigDto?>[];
  final stampMaskCalls = <({
    int session,
    int bytes,
    bool flipH,
    bool flipV,
    int rotateDeg,
    int? tintRgb,
    double opacity,
  })>[];

  @override
  Future<int> openSurface(int width, int height) async => next++;

  @override
  Future<bool> closeSurface(int surface) async {
    closedSurfaces.add(surface);
    return true;
  }

  @override
  Future<int> beginStroke(int surface, String toolId,
          {ToolConfigDto? config}) async {
    surfaces.add(surface);
    begunTools.add(toolId);
    configs.add(config);
    final s = next++;
    sessions.add(s);
    return s;
  }

  @override
  Future<bool> setStampMask(
    int session,
    Uint8List png, {
    bool flipH = false,
    bool flipV = false,
    int rotateDeg = 0,
    int? tintRgb,
    double opacity = 1.0,
  }) async {
    stampMaskCalls.add((
      session: session,
      bytes: png.length,
      flipH: flipH,
      flipV: flipV,
      rotateDeg: rotateDeg,
      tintRgb: tintRgb,
      opacity: opacity,
    ));
    return true;
  }

  @override
  Future<List<DirtyTile>> floodFill(FloodFillDto opts) async {
    floodCalls.add(opts);
    return const [];
  }

  final floodCalls = <FloodFillDto>[];

  @override
  Future<List<DirtyTile>> undo(int surface) async => const [];

  @override
  Future<List<DirtyTile>> redo(int surface) async => const [];

  @override
  Future<HistoryDto> history(int surface) async =>
      const HistoryDto(undo: 0, redo: 0);

  /// Test hook: tiles a reopened page should render (BUG-R3-01).
  List<DirtyTile> initialTiles = const [];
  final surfaceTileCalls = <int>[];

  @override
  Future<List<DirtyTile>> surfaceTiles(int surface) async {
    surfaceTileCalls.add(surface);
    return initialTiles;
  }

  @override
  Future<List<DirtyTile>> push(int session, List<SampleDto> samples) async {
    pushes.add(session);
    return [
      DirtyTile(tx: 0, ty: 0, data: _bytes),
      DirtyTile(tx: 1, ty: 0, data: _bytes),
    ];
  }

  @override
  Future<bool> endStroke(int session) async {
    closedSessions.add(session);
    return true;
  }

  static final Uint8List _bytes = Uint8List(16); // 2x2 tile
}

void main() {
  // ui codec decoding needs the bindings even outside testWidgets
  TestWidgetsFlutterBinding.ensureInitialized();

  group('StrokeController', () {
    test('begin opens a session and creates the tile cache', () async {
      final backend = FakeRasterBackend();
      final c = StrokeController(backend: backend, surface: 1);
      await c.begin('core.pen');
      expect(backend.surfaces, [1]);
      expect(c.cache, isNotNull);
      expect(c.cache!.keys, isEmpty);
    });

    test('feed merges dirty tiles and notifies per tile', () async {
      final backend = FakeRasterBackend();
      final keys = <int>[];
      final c = StrokeController(
        backend: backend,
        surface: 1,
        onDirty: keys.add,
      );
      await c.begin('core.pen');
      await c.feed(const [SampleDto(x: 1, y: 2, t: 0, pressure: 0.5, pointerKind: PointerKindDto.pen, buttons: 0, tiltX: 0.0, tiltY: 0.0)]);
      expect(backend.pushes, [c.session]);
      expect(c.cache!.keys, {0, 1});
      expect(keys, [0, 1]);
    });

    test('feed with no samples is a no-op', () async {
      final backend = FakeRasterBackend();
      final c = StrokeController(backend: backend, surface: 1);
      await c.begin('core.pen');
      await c.feed(const []);
      expect(backend.pushes, isEmpty);
    });

    test('end closes the session and clears the cache', () async {
      final backend = FakeRasterBackend();
      final c = StrokeController(backend: backend, surface: 1);
      await c.begin('core.pen');
      final s = c.session;
      await c.feed(const [SampleDto(x: 1, y: 1, t: 0, pressure: 0.5, pointerKind: PointerKindDto.pen, buttons: 0, tiltX: 0.0, tiltY: 0.0)]);
      await c.end();
      expect(backend.closedSessions, [s]);
      expect(c.cache, isNull);
      // feeding after end is a no-op
      await c.feed(const [SampleDto(x: 1, y: 1, t: 0, pressure: 0.5, pointerKind: PointerKindDto.pen, buttons: 0, tiltX: 0.0, tiltY: 0.0)]);
      expect(backend.pushes, hasLength(1));
    });

    test('begin twice closes the previous session', () async {
      final backend = FakeRasterBackend();
      final c = StrokeController(backend: backend, surface: 1);
      await c.begin('core.pen');
      final first = c.session;
      await c.begin('core.eraser');
      expect(backend.closedSessions, [first]);
      expect(backend.surfaces, [1, 1]);
    });
  });

  group('FfiTileImages', () {
    test('uploadDirty decodes, replaces and notifies (no frozen tiles)', () async {
      final images = FfiTileImages();
      var notifies = 0;
      images.addListener(() => notifies++);
      await images.uploadDirty(
        [
          DirtyTile(tx: 0, ty: 0, data: Uint8List(16)),
          DirtyTile(tx: 1, ty: 0, data: Uint8List(16)),
        ],
        2,
      );
      expect(images.loaded.keys, unorderedEquals([0, 1]));
      expect(notifies, 1);
      // a second upload to the same key must invalidate, never freeze
      final first = images.loaded[0];
      await images.uploadDirty([DirtyTile(tx: 0, ty: 0, data: Uint8List(16))], 2);
      expect(
        identical(images.loaded[0], first),
        isFalse,
        reason: 'dirty tiles must invalidate the cached image',
      );
      images.dispose();
    });

    test('wrong-size payload is refused without a cache entry', () async {
      final images = FfiTileImages();
      images.bind(1);
      await images.uploadDirty([DirtyTile(tx: 3, ty: 4, data: Uint8List(7))], 2);
      expect(images.loaded, isEmpty);
    });

    test('dispose clears loaded images', () async {
      final images = FfiTileImages();
      images.bind(1);
      await images.uploadDirty([DirtyTile(tx: 0, ty: 0, data: Uint8List(16))], 2);
      images.dispose();
      expect(images.loaded, isEmpty);
    });

    test('controller feed uploads every dirty tile', () async {
      final backend = FakeRasterBackend();
      final images = FfiTileImages();
      final c = StrokeController(
        backend: backend,
        surface: 1,
        images: images,
      );
      await c.begin('core.pen', tileSize: 2);
      await c.feed(const [SampleDto(x: 1, y: 1, t: 0, pressure: 0.5, pointerKind: PointerKindDto.pen, buttons: 0, tiltX: 0.0, tiltY: 0.0)]);
      expect(images.loaded.keys, unorderedEquals([0, 1]));
    });
  });

  testWidgets('RasterPainter repaints on viewport pan (UX-R3-01)',
      (tester) async {
    final images = FfiTileImages();
    final vp = CanvasViewport();
    final painter = _CountingRasterPainter(images, vp);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: CustomPaint(painter: painter, size: const Size(200, 200)),
        ),
      ),
    );
    final before = painter.paints;
    expect(before, greaterThan(0));
    vp.panBy(12, 8);
    await tester.pump();
    expect(
      painter.paints,
      greaterThan(before),
      reason: 'pan must repaint the raster layer',
    );
  });
}