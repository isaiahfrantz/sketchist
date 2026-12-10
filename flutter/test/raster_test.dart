import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gutterpen/bridge/stroke.dart';
import 'package:gutterpen/raster.dart';

/// In-memory backend: records calls, returns canned dirty tiles. The real
/// [FfiRasterBackend] needs the native lib and is exercised on-device.
class FakeRasterBackend implements RasterBackend {
  int next = 1;
  final opened = <String>[];
  final pushes = <int>[];
  final closed = <int>[];

  @override
  Future<int> open(String toolId, int width, int height) async {
    opened.add(toolId);
    return next++;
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
  Future<bool> close(int session) async {
    closed.add(session);
    return true;
  }

  @override
  Future<Uint8List> tile(int session, int tx, int ty) async => _bytes;

  static final Uint8List _bytes = Uint8List(4);
}

void main() {
  group('StrokeController', () {
    test('begin opens a session and creates the tile cache', () async {
      final backend = FakeRasterBackend();
      final c = StrokeController(backend: backend);
      await c.begin('core.pen', 512, 512);
      expect(backend.opened, ['core.pen']);
      expect(c.cache, isNotNull);
      expect(c.cache!.tiles, isEmpty);
    });

    test('feed merges dirty tiles and notifies per tile', () async {
      final backend = FakeRasterBackend();
      final keys = <String>[];
      final c = StrokeController(
        backend: backend,
        onDirty: keys.add,
      );
      await c.begin('core.pen', 512, 512);
      await c.feed(const [SampleDto(x: 1, y: 2, t: 0, pressure: 0.5)]);
      expect(backend.pushes, [c.session]);
      expect(c.cache!.tiles.keys, ['0,0', '1,0']);
      expect(keys, ['0,0', '1,0']);
    });

    test('feed with no samples is a no-op', () async {
      final backend = FakeRasterBackend();
      final c = StrokeController(backend: backend);
      await c.begin('core.pen', 512, 512);
      await c.feed(const []);
      expect(backend.pushes, isEmpty);
    });

    test('end closes the session and clears the cache', () async {
      final backend = FakeRasterBackend();
      final c = StrokeController(backend: backend);
      await c.begin('core.pen', 512, 512);
      final s = c.session;
      await c.feed(const [SampleDto(x: 1, y: 1, t: 0, pressure: 0.5)]);
      await c.end();
      expect(backend.closed, [s]);
      expect(c.cache, isNull);
      // feeding after end is a no-op
      await c.feed(const [SampleDto(x: 1, y: 1, t: 0, pressure: 0.5)]);
      expect(backend.pushes, hasLength(1));
    });

    test('begin twice closes the previous session', () async {
      final backend = FakeRasterBackend();
      final c = StrokeController(backend: backend);
      await c.begin('core.pen', 512, 512);
      final first = c.session;
      await c.begin('core.eraser', 512, 512);
      expect(backend.closed, [first]);
      expect(backend.opened, ['core.pen', 'core.eraser']);
    });
  });
}