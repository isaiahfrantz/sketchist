import 'dart:typed_data';
import 'dart:ui' as ui;

import 'bridge/selection.dart';
import 'bridge/stroke.dart';

/// Page-side raster pipeline (M2b): stroke sessions live in Rust (`gpen-ffi`);
/// Dart holds a tile cache and notifies the view about changed tiles. The
/// backend is injectable so all controller logic is testable without the
/// native library (same pattern as `StatsBackend`).
abstract class RasterBackend {
  /// Open a persistent surface (page/cell canvas); survives strokes.
  Future<int> openSurface(int width, int height);
  Future<bool> closeSurface(int surface);

  /// Attach a stroke session to a surface (BUG-FFI-02: sessions no longer
  /// own grids, so stroke N sees stroke N-1's pixels).
  Future<int> beginStroke(int surface, String toolId);
  Future<List<DirtyTile>> push(int session, List<SampleDto> samples);
  Future<bool> endStroke(int session);
  Future<Uint8List> tilePng(int surface, int tx, int ty);
}

class FfiRasterBackend implements RasterBackend {
  const FfiRasterBackend();

  @override
  Future<int> openSurface(int width, int height) =>
      pageOpen(width: width, height: height);

  @override
  Future<bool> closeSurface(int surface) => pageClose(page: surface);

  @override
  Future<int> beginStroke(int surface, String toolId) =>
      strokeOpen(surface: surface, toolId: toolId);

  @override
  Future<List<DirtyTile>> push(int session, List<SampleDto> samples) =>
      strokePush(session: session, samples: samples);

  @override
  Future<bool> endStroke(int session) => strokeClose(session: session);

  @override
  Future<Uint8List> tilePng(int surface, int tx, int ty) =>
      strokeTilePng(surface: surface, tx: tx, ty: ty);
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
  void bind(int surface);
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
  int _surface = -1;

  @override
  void bind(int surface) {
    _surface = surface;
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
        _surface,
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
  StrokeController({
    required this.backend,
    required this.surface,
    this.onDirty,
    this.images,
  });

  final RasterBackend backend;

  /// The persistent surface strokes draw onto (BUG-FFI-02).
  final int surface;
  final void Function(String tileKey)? onDirty;
  final TileImages? images;

  TileCache? cache;
  int? _session;

  int get session => _session ?? (throw StateError('stroke session not open'));

  Future<void> begin(String toolId, {int tileSize = 256}) async {
    await end();
    _session = await backend.beginStroke(surface, toolId);
    cache = TileCache(tileSize);
    images?.bind(surface);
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

  /// Close the session; the surface and its pixels survive (BUG-FFI-02).
  Future<void> end() async {
    final s = _session;
    _session = null;
    cache = null;
    if (s != null) await backend.endStroke(s);
  }
}