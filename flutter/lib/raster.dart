import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show ChangeNotifier, Listenable, debugPrint;
import 'package:flutter/scheduler.dart' show SchedulerBinding;

import 'bridge/selection.dart';
import 'bridge/stroke.dart';
import 'bridge/surface.dart' as surface_ffi;

/// Stable integer tile key (PERF-NEW-03.4: no "tx,ty" String round-trips).
int tileKey(int tx, int ty) => (ty << 16) | tx;

/// Transform & tint options attached to a `core.stamp` stroke session.
class StampStrokeOptions {
  const StampStrokeOptions({
    required this.png,
    this.flipH = false,
    this.flipV = false,
    this.rotateDeg = 0,
    this.tintRgb,
    this.opacity = 1.0,
  });

  final Uint8List png;
  final bool flipH;
  final bool flipV;
  final int rotateDeg;
  final int? tintRgb;
  final double opacity;
}

/// Page-side raster pipeline (M2b): stroke sessions live in Rust (`gpen-ffi`);
/// Dart notifies the view about changed tiles. The backend is injectable so
/// all controller logic is testable without the native library.
abstract class RasterBackend {
  /// Open a persistent surface (page/cell canvas); survives strokes.
  Future<int> openSurface(int width, int height);
  Future<bool> closeSurface(int surface);

  /// Attach a stroke session to a surface (BUG-FFI-02: sessions no longer
  /// own grids, so stroke N sees stroke N-1's pixels). Returns 0 when the
  /// tool is not stroke-paintable or the surface is dead (CORR-NEW-05.2).
  Future<int> beginStroke(int surface, String toolId, {ToolConfigDto? config});
  Future<bool> setStampMask(
    int session,
    Uint8List png, {
    bool flipH = false,
    bool flipV = false,
    int rotateDeg = 0,
    int? tintRgb,
    double opacity = 1.0,
  });
  Future<List<DirtyTile>> push(int session, List<SampleDto> samples);
  Future<bool> endStroke(int session);

  /// Flood-fill a region (CORR-NEW-05.1: the endpoint was missing here).
  Future<List<DirtyTile>> floodFill(FloodFillDto opts);

  /// BUG-R3-01: every allocated tile of an open surface (premultiplied),
  /// for the initial upload when a saved page is (re)opened.
  Future<List<DirtyTile>> surfaceTiles(int surface);

  /// Undo the last stroke on a surface; returns the restored tiles.
  Future<List<DirtyTile>> undo(int surface);

  /// Redo the last undone stroke; returns the re-applied tiles.
  Future<List<DirtyTile>> redo(int surface);

  /// Undo/redo stack depths (toolbar icon state).
  Future<HistoryDto> history(int surface);
}

/// FFI latency trace (freeze diagnostics): FRB non-async calls execute
/// synchronously on the UI isolate, so a slow native op IS a UI freeze —
/// log any call that blocks >= 100ms so GNOME's ANR source is visible in
/// the app's stdout. Pure pass-through otherwise.
Future<T> traceFfi<T>(String name, Future<T> Function() body) async {
  final sw = Stopwatch()..start();
  try {
    return await body();
  } finally {
    final ms = sw.elapsedMilliseconds;
    if (ms >= 100) debugPrint('[ffi-slow] $name blocked ${ms}ms');
  }
}

class FfiRasterBackend implements RasterBackend {
  const FfiRasterBackend();

  @override
  Future<int> openSurface(int width, int height) =>
      pageOpen(width: width, height: height);

  @override
  Future<bool> closeSurface(int surface) => pageClose(page: surface);

  @override
  Future<int> beginStroke(int surface, String toolId, {ToolConfigDto? config}) =>
      strokeOpen(surface: surface, toolId: toolId, config: config);

  @override
  Future<bool> setStampMask(
    int session,
    Uint8List png, {
    bool flipH = false,
    bool flipV = false,
    int rotateDeg = 0,
    int? tintRgb,
    double opacity = 1.0,
  }) =>
      strokeSetStampMaskEx(
        session: session,
        png: png,
        flipH: flipH,
        flipV: flipV,
        rotateDeg: rotateDeg,
        tintRgb: tintRgb,
        opacity: opacity,
      );

  @override
  Future<List<DirtyTile>> push(int session, List<SampleDto> samples) =>
      traceFfi('strokePush', () => strokePush(session: session, samples: samples));

  @override
  Future<bool> endStroke(int session) =>
      traceFfi('strokeClose', () => strokeClose(session: session));

  @override
  Future<List<DirtyTile>> floodFill(FloodFillDto opts) =>
      surfaceFloodFill(opts: opts);

  @override
  Future<List<DirtyTile>> surfaceTiles(int surface) => traceFfi(
      'surfaceTiles', () => surface_ffi.surfaceTiles(surface: surface));

  @override
  Future<List<DirtyTile>> undo(int surface) => surfaceUndo(surface: surface);

  @override
  Future<List<DirtyTile>> redo(int surface) => surfaceRedo(surface: surface);

  @override
  Future<HistoryDto> history(int surface) => surfaceHistory(surface: surface);
}

/// Dirty tile keys since the last frame. PERF-NEW-03.3: the cache tracks
/// WHICH tiles changed; pixel bytes never ride on the Dart heap (Rust owns
/// the grid, the GPU owns the uploaded image).
class TileCache {
  TileCache(this.tileSize);

  final int tileSize;
  final Set<int> _keys = {};

  Set<int> get keys => _keys;

  void merge(List<DirtyTile> dirty) {
    for (final t in dirty) {
      _keys.add(tileKey(t.tx, t.ty));
    }
  }

  void clear() => _keys.clear();
}

/// Decoded tile images (review BUG-RASTER-01 fix): dirty tiles upload as raw
/// premultiplied RGBA (no PNG round-trip); superseded images are retired and
/// disposed only after the next frame is submitted (CORR-NEW-02).
abstract class TileImages {
  void bind(int surface);
  Future<void> uploadDirty(List<DirtyTile> dirty, int tileSize);

  /// Integer-keyed view; PERF-NEW-03.4: no defensive clone per paint.
  Map<int, ui.Image> get loaded;
  Listenable get notifier;
  void dispose();
}

class FfiTileImages extends ChangeNotifier implements TileImages {
  FfiTileImages();

  final Map<int, ui.Image> _loaded = {};
  final List<ui.Image> _retired = [];

  /// Monotonic per-tile generations (PERF-NEW-03.2): a slower decode that
  /// finishes after a newer batch must not overwrite it. Generations beat
  /// an await-chain queue here: awaiting a future created in another zone
  /// (e.g. the widget test's fake-async zone) deadlocks the upload.
  final Map<int, int> _gen = {};
  int _generation = 0;
  bool _disposed = false;

  @override
  void bind(int surface) {
    // retained for interface symmetry; raw upload needs no surface handle
  }

  @override
  Map<int, ui.Image> get loaded => _loaded;

  @override
  Listenable get notifier => this;

  @override
  Future<void> uploadDirty(List<DirtyTile> dirty, int tileSize) async {
    if (dirty.isEmpty) return;
    // Stamp generations BEFORE awaiting decodes so overlapping batches
    // resolve to the newest writer per tile.
    final stamps = <int, int>{};
    for (final t in dirty) {
      final key = tileKey(t.tx, t.ty);
      stamps[key] = ++_generation;
    }
    // PERF-NEW-03.1: decode the whole batch concurrently, then swap in.
    final decoded = await Future.wait(
      dirty.map((t) => _decode(t.data, tileSize)),
    );
    if (_disposed) {
      for (final img in decoded) {
        img?.dispose();
      }
      return;
    }
    for (var i = 0; i < dirty.length; i++) {
      final img = decoded[i];
      if (img == null) continue;
      final key = tileKey(dirty[i].tx, dirty[i].ty);
      final gen = stamps[key]!;
      final landed = _gen[key];
      if (landed != null && landed > gen) {
        img.dispose();
        continue; // newer batch won
      }
      _gen[key] = gen;
      final prev = _loaded[key];
      _loaded[key] = img;
      if (prev != null) _retired.add(prev);
    }
    notifyListeners();
    // CORR-NEW-02: dispose retired images only AFTER the next frame has
    // been submitted; disposing synchronously can kill a handle the raster
    // thread is still compositing.
    SchedulerBinding.instance.addPostFrameCallback((_) => _disposeRetired());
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
    _disposed = true;
    _disposeRetired();
    for (final img in _loaded.values) {
      img.dispose();
    }
    _loaded.clear();
    super.dispose();
  }
}

/// Tier B hook: when [active], StrokeController buffers samples instead of
/// streaming them to the CPU, and the sink renders a GPU preview. The full
/// sample list is pushed to the backend exactly once at [StrokeController.end]
/// (CPU stamp_dab stays authoritative; preview pixels never enter document
/// state — DESIGN §11 2026-12-18).
abstract class LivePreviewSink {
  bool get active;
  void addSamples(List<SampleDto> samples);
  void clear();
}

/// Drives a Rust stroke session and tracks its dirty tile keys.
class StrokeController {
  StrokeController({
    required this.backend,
    required this.surface,
    this.onDirty,
    this.onEnd,
    this.images,
    this.preview,
  });

  final RasterBackend backend;

  /// The persistent surface strokes draw onto (BUG-FFI-02).
  final int surface;
  final void Function(int tileKey)? onDirty;
  final void Function()? onEnd;
  final TileImages? images;

  /// Optional GPU live-preview sink (Tier B). While it reports active,
  /// feed() buffers instead of pushing.
  final LivePreviewSink? preview;

  TileCache? cache;
  int? _session;
  List<SampleDto> _pending = const [];

  int get session => _session ?? (throw StateError('stroke session not open'));

  Future<void> begin(
    String toolId, {
    int tileSize = 256,
    ToolConfigDto? config,
    StampStrokeOptions? stamp,
  }) async {
    await end();
    final id = await backend.beginStroke(surface, toolId, config: config);
    // CORR-NEW-05.2: 0 is the error sentinel (non-painting tool / dead
    // surface), never a live session handle.
    _session = id == 0 ? null : id;
    if (_session != null && stamp != null) {
      await backend.setStampMask(
        _session!,
        stamp.png,
        flipH: stamp.flipH,
        flipV: stamp.flipV,
        rotateDeg: stamp.rotateDeg,
        tintRgb: stamp.tintRgb,
        opacity: stamp.opacity,
      );
    }
    cache = TileCache(tileSize);
    images?.bind(surface);
  }

  Future<void> feed(List<SampleDto> samples) async {
    final s = _session;
    final c = cache;
    if (s == null || c == null || samples.isEmpty) return;
    final p = preview;
    if (p != null && p.active) {
      // Tier B: buffer for the single authoritative push at end(); the sink
      // paints approximations on the GPU meanwhile.
      _pending = [..._pending, ...samples];
      p.addSamples(samples);
      return;
    }
    final dirty = await backend.push(s, samples);
    c.merge(dirty);
    final cb = onDirty;
    if (cb != null) {
      for (final t in dirty) {
        cb(tileKey(t.tx, t.ty));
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
    final c = cache;
    _session = null;
    cache = null;
    if (s != null) {
      // Tier B finalize: whatever was buffered during preview goes to the
      // CPU now — one authoritative pass, identical sample sequence to
      // streaming (stabilizer state is per-session, batch-boundary free).
      final pending = _pending;
      _pending = const [];
      if (pending.isNotEmpty) {
        // CRITICAL (AppImage field report 2026-12-18): finalized dirty tiles
        // MUST reach the display exactly like a live-streamed batch would —
        // dropping them left strokes invisible after pen-up until an
        // unrelated op (stamp placement, reopen) re-drained those tiles.
        // The upload completes BEFORE the preview overlay clears (sink
        // cleared below), so the GPU sketch hands off to real pixels
        // without a flash.
        final dirty = await backend.push(s, pending);
        if (c != null) {
          c.merge(dirty);
          final cb = onDirty;
          if (cb != null) {
            for (final t in dirty) {
              cb(tileKey(t.tx, t.ty));
            }
          }
          final imgs = images;
          if (imgs != null) await imgs.uploadDirty(dirty, c.tileSize);
        }
      }
      await backend.endStroke(s);
      onEnd?.call();
      // Clear the sink only when a REAL session finalized: begin() reuses
      // end() to flush a stale session, and must not wipe the preview
      // settings armed moments earlier for the incoming stroke.
      preview?.clear();
    }
  }
}