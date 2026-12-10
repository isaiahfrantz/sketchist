import 'dart:typed_data';

import 'bridge/stroke.dart';

/// Page-side raster pipeline (M2b): stroke sessions live in Rust (`gpen-ffi`);
/// Dart holds a tile cache and notifies the view about changed tiles. The
/// backend is injectable so all controller logic is testable without the
/// native library (same pattern as `StatsBackend`).
abstract class RasterBackend {
  Future<int> open(String toolId, int width, int height);
  Future<List<DirtyTile>> push(int session, List<SampleDto> samples);
  Future<bool> close(int session);
  Future<Uint8List> tile(int session, int tx, int ty);
}

class FfiRasterBackend implements RasterBackend {
  const FfiRasterBackend();

  @override
  Future<int> open(String toolId, int width, int height) =>
      strokeOpen(toolId: toolId, width: width, height: height);

  @override
  Future<List<DirtyTile>> push(int session, List<SampleDto> samples) =>
      strokePush(session: session, samples: samples);

  @override
  Future<bool> close(int session) => strokeClose(session: session);

  @override
  Future<Uint8List> tile(int session, int tx, int ty) =>
      strokeTile(session: session, tx: tx, ty: ty);
}

/// Tiles touched since the last frame, keyed "tx,ty".
class TileCache {
  TileCache(this.tileSize);

  final int tileSize;
  final Map<String, Uint8List> _tiles = {};

  Map<String, Uint8List> get tiles => Map.unmodifiable(_tiles);

  void merge(List<DirtyTile> dirty) {
    for (final t in dirty) {
      _tiles['${t.tx},${t.ty}'] = t.data;
    }
  }

  void clear() => _tiles.clear();
}

/// Drives a Rust stroke session and caches its dirty tiles.
class StrokeController {
  StrokeController({required this.backend, this.onDirty});

  final RasterBackend backend;
  final void Function(String tileKey)? onDirty;

  TileCache? cache;
  int? _session;

  int get session => _session ?? (throw StateError('stroke session not open'));

  Future<void> begin(
    String toolId,
    int width,
    int height, {
    int tileSize = 256,
  }) async {
    await end();
    _session = await backend.open(toolId, width, height);
    cache = TileCache(tileSize);
  }

  Future<void> feed(List<SampleDto> samples) async {
    final s = _session;
    final c = cache;
    if (s == null || c == null || samples.isEmpty) return;
    final dirty = await backend.push(s, samples);
    c.merge(dirty);
    final cb = onDirty;
    if (cb != null) {
      for (final t in dirty) {
        cb('${t.tx},${t.ty}');
      }
    }
  }

  Future<void> end() async {
    final s = _session;
    _session = null;
    cache = null;
    if (s != null) await backend.close(s);
  }
}