import 'dart:typed_data';
import 'dart:ui' as ui;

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
  Future<Uint8List> tilePng(int session, int tx, int ty);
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

  @override
  Future<Uint8List> tilePng(int session, int tx, int ty) =>
      strokeTilePng(session: session, tx: tx, ty: ty);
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

/// Decoded tile images with in-flight dedupe (M2c upload path).
abstract class TileImages {
  void bind(int session);
  Future<ui.Image?> image(String key);
  Map<String, ui.Image> get loaded;
  void dispose();
}

/// PNG-decodes backend tiles into [ui.Image]s; keys are "tx,ty".
class FfiTileImages implements TileImages {
  FfiTileImages(this.backend);

  final RasterBackend backend;
  final Map<String, ui.Image> _loaded = {};
  final Map<String, Future<ui.Image?>> _inflight = {};
  int _session = -1;

  @override
  void bind(int session) {
    _session = session;
  }

  @override
  Map<String, ui.Image> get loaded => Map.unmodifiable(_loaded);

  @override
  Future<ui.Image?> image(String key) {
    final hit = _loaded[key];
    if (hit != null) return Future.value(hit);
    return _inflight.putIfAbsent(key, () async {
      final parts = key.split(',');
      final png = await backend.tilePng(
        _session,
        int.parse(parts[0]),
        int.parse(parts[1]),
      );
      if (png.isEmpty) {
        _inflight.remove(key);
        return null;
      }
      final buf = await ui.ImmutableBuffer.fromUint8List(png);
      final codec = await ui.instantiateImageCodecFromBuffer(buf);
      final frame = await codec.getNextFrame();
      codec.dispose();
      _loaded[key] = frame.image;
      _inflight.remove(key);
      return frame.image;
    });
  }

  @override
  void dispose() {
    for (final img in _loaded.values) {
      img.dispose();
    }
    _loaded.clear();
  }
}

/// Drives a Rust stroke session and caches its dirty tiles.
class StrokeController {
  StrokeController({required this.backend, this.onDirty, this.images});

  final RasterBackend backend;
  final void Function(String tileKey)? onDirty;
  final TileImages? images;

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
    images?.bind(_session!);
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
    final imgs = images;
    if (imgs != null) {
      await Future.wait(
        dirty.map((t) => imgs.image('${t.tx},${t.ty}')),
      );
    }
  }

  Future<void> end() async {
    final s = _session;
    _session = null;
    cache = null;
    if (s != null) await backend.close(s);
  }
}