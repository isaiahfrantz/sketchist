import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gutterpen/bridge/stroke.dart';
import 'package:gutterpen/raster.dart';

/// 2x2 opaque red PNG (uploaded tile fixture).
const kPngB64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGP4z8DwH4QZYAwAR8oH+WdZbrcAAAAASUVORK5CYII=';

/// In-memory backend: records calls, returns canned dirty tiles. The real
/// [FfiRasterBackend] needs the native lib and is exercised on-device.
class FakeRasterBackend implements RasterBackend {
  int next = 1;
  int pngCalls = 0;
  final surfaces = <int>[];
  final closedSurfaces = <int>[];
  final sessions = <int>[];
  final closedSessions = <int>[];
  final pushes = <int>[];

  @override
  Future<int> openSurface(int width, int height) async => next++;

  @override
  Future<bool> closeSurface(int surface) async {
    closedSurfaces.add(surface);
    return true;
  }

  @override
  Future<int> beginStroke(int surface, String toolId) async {
    surfaces.add(surface);
    final s = next++;
    sessions.add(s);
    return s;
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

  @override
  Future<Uint8List> tilePng(int surface, int tx, int ty) async {
    pngCalls++;
    return base64Decode(kPngB64);
  }

  static final Uint8List _bytes = Uint8List(4);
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
      expect(c.cache!.tiles, isEmpty);
    });

    test('feed merges dirty tiles and notifies per tile', () async {
      final backend = FakeRasterBackend();
      final keys = <String>[];
      final c = StrokeController(
        backend: backend,
        surface: 1,
        onDirty: keys.add,
      );
      await c.begin('core.pen');
      await c.feed(const [SampleDto(x: 1, y: 2, t: 0, pressure: 0.5)]);
      expect(backend.pushes, [c.session]);
      expect(c.cache!.tiles.keys, ['0,0', '1,0']);
      expect(keys, ['0,0', '1,0']);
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
      await c.feed(const [SampleDto(x: 1, y: 1, t: 0, pressure: 0.5)]);
      await c.end();
      expect(backend.closedSessions, [s]);
      expect(c.cache, isNull);
      // feeding after end is a no-op
      await c.feed(const [SampleDto(x: 1, y: 1, t: 0, pressure: 0.5)]);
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
    test('decodes a tile once and dedupes repeat requests', () async {
      final backend = FakeRasterBackend();
      final images = FfiTileImages(backend);
      images.bind(7);
      final a = await images.image('0,0');
      final b = await images.image('0,0');
      expect(a, isNotNull);
      expect(identical(a, b), isTrue, reason: 'second request must hit the cache');
      expect(images.loaded.keys, ['0,0']);
      expect(backend.pngCalls, 1);
    });

    test('empty png bytes yield null and no cache entry', () async {
      final backend = _EmptyPngBackend();
      final images = FfiTileImages(backend);
      images.bind(1);
      expect(await images.image('3,4'), isNull);
      expect(images.loaded, isEmpty);
    });

    test('dispose clears loaded images', () async {
      final backend = FakeRasterBackend();
      final images = FfiTileImages(backend);
      images.bind(1);
      await images.image('0,0');
      images.dispose();
      expect(images.loaded, isEmpty);
    });

    test('controller feed loads images for every dirty tile', () async {
      final backend = FakeRasterBackend();
      final images = FfiTileImages(backend);
      final c = StrokeController(
        backend: backend,
        surface: 1,
        images: images,
      );
      await c.begin('core.pen');
      await c.feed(const [SampleDto(x: 1, y: 1, t: 0, pressure: 0.5)]);
      // parallel decodes finish in arbitrary order
      expect(images.loaded.keys, unorderedEquals(['0,0', '1,0']));
      expect(backend.pngCalls, 2);
    });
  });
}

/// Backend whose tilePng returns nothing (dead session / unknown tile).
class _EmptyPngBackend extends FakeRasterBackend {
  @override
  Future<Uint8List> tilePng(int session, int tx, int ty) async =>
      Uint8List(0);
}