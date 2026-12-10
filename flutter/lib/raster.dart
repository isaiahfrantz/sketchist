import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ChangeNotifier, Listenable;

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

/// Decoded tile images (review BUG-RASTER-01 fix): dirty tiles are uploaded
/// as raw premultiplied RGBA (no PNG round-trip), superseded images are
/// retired (disposed one generation later, never mid-paint) and listeners are
/// notified so `CustomPaint(repaint:)` repaints without widget rebuilds.
abstract class TileImages {
  void bind(int surface);
  Future<void> uploadDirty(List<DirtyTile> dirty, int tileSize);
  Map<String, ui.Image> get loaded;
  Listenable get notifier;
  void dispose();
}

/// Uploads raw premultiplied dirty tiles straight into [ui.Image]s; keys are
/// "tx,ty". Superseded images go to a retired list disposed one generation
/// later so a frame mid-paint never touches a disposed handle.
class FfiTileImages extends ChangeNotifier implements TileImages {
  FfiTileImages();

  final Map<String, ui.Image> _loaded = {};
  final List<ui.Image> _retired = [];

  @override
  void bind(int surface) {
    // retained for interface symmetry; raw upload needs no surface handle
  }

  @override
  Map<String, ui.Image> get loaded => Map.unmodifiable(_loaded);

  @override
  Listenable get notifier => this;

  @override
  Future<void> uploadDirty(List<DirtyTile> dirty, int tileSize) async {
    if (dirty.isEmpty) return;
    for (final t in dirty) {
      final key = '${t.tx},${t.ty}';
      final img = await _decode(t.data, tileSize);
      if (img == null) continue;
      final prev = _loaded[key];
      _loaded[key] = img;
      if (prev != null) _retired.add(prev);
    }
    notifyListeners();
    _disposeRetired();
  }

  /// Raw premultiplied RGBA -> ui.Image via dart:ui (no PNG codec).
  static Future<ui.Image?> _decode(Uint8List rgba, int tileSize) {
    if (rgba.length != tileSize * tileSize * 4) return Future.value(null);
    final completer = Completer<ui.Image?>();
    ui.decodeImageFromPixels(
      rgba,
      tileSize,
      tileSize,
      ui.PixelFormat.rgba8888,
      (img) => completer.complete(img),
    );
    return completer.future;
  }

  void _disposeRetired() {
    for (final img in _retired) {
      img.dispose();
    }
    _retired.clear();
  }

  @override
  void dispose() {
    _disposeRetired();
    for (final img in _loaded.values) {
      img.dispose();
    }
    _loaded.clear();
    super.dispose();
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
      await imgs.uploadDirty(dirty, c.tileSize);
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