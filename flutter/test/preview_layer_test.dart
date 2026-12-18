import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/bridge/stroke.dart';
import 'package:sketchist/preview_layer.dart';
import 'package:sketchist/raster.dart';
import 'package:sketchist/viewport.dart';

/// Fake backend recording every push batch (Tier B contract probes).
class _FakeBackend implements RasterBackend {
  final List<List<SampleDto>> pushed = [];
  final List<int> closed = [];
  bool returnTiles = false;
  int _nextSession = 10;

  @override
  Future<int> openSurface(int width, int height) async => 1;
  @override
  Future<bool> closeSurface(int surface) async => true;
  @override
  Future<int> beginStroke(int surface, String toolId,
          {ToolConfigDto? config}) async =>
      _nextSession++;
  @override
  Future<bool> setStampMask(int session, Uint8List png,
          {bool flipH = false,
          bool flipV = false,
          int rotateDeg = 0,
          int? tintRgb,
          double opacity = 1.0}) async =>
      true;
  @override
  Future<List<DirtyTile>> push(int session, List<SampleDto> samples) async {
    pushed.add(samples);
    if (!returnTiles) return const [];
    return [DirtyTile(tx: 1, ty: 2, data: Uint8List(0))];
  }

  @override
  Future<bool> endStroke(int session) async {
    closed.add(session);
    return true;
  }

  @override
  Future<List<DirtyTile>> floodFill(FloodFillDto opts) async => const [];
  @override
  Future<List<DirtyTile>> surfaceTiles(int surface) async => const [];
  @override
  Future<List<DirtyTile>> undo(int surface) async => const [];
  @override
  Future<List<DirtyTile>> redo(int surface) async => const [];
  @override
  Future<HistoryDto> history(int surface) async => HistoryDto(undo: 0, redo: 0);
}

class _RecordingImages implements TileImages {
  final List<List<DirtyTile>> uploads = [];
  final ChangeNotifier _n = ChangeNotifier();
  @override
  void bind(int surface) {}
  @override
  Future<void> uploadDirty(List<DirtyTile> dirty, int tileSize) async {
    uploads.add(dirty);
  }

  @override
  Map<int, ui.Image> get loaded => const {};
  @override
  Listenable get notifier => _n;
  @override
  void dispose() => _n.dispose();
}

SampleDto _s(double x, {double pressure = 0.5}) => SampleDto(
      x: x,
      y: 100,
      t: x,
      pressure: pressure,
      pointerKind: PointerKindDto.pen,
      buttons: 0,
      tiltX: 0,
      tiltY: 0,
    );

void main() {
  group('Tier B StrokeController buffering', () {
    test('active preview buffers; end() pushes once in order', () async {
      final backend = _FakeBackend();
      final preview = DabPreview()..beginStroke(enabled: true, baseSize: 12);
      final ctrl =
          StrokeController(backend: backend, surface: 1, preview: preview);

      await ctrl.begin('core.brush');
      await ctrl.feed([_s(1)]);
      await ctrl.feed([_s(2), _s(3)]);
      expect(backend.pushed, isEmpty,
          reason: 'preview-active feeds must not hit the CPU');
      expect(preview.dabs.length, 3);

      await ctrl.end();
      expect(backend.pushed.length, 1,
          reason: 'CPU finalize is exactly one authoritative push');
      expect(backend.pushed.single.map((s) => s.x).toList(), [1, 2, 3]);
      expect(backend.closed.length, 1);
      expect(preview.active, isFalse);
      expect(preview.dabs, isEmpty);
    });

    test('REGRESSION (AppImage field report): finalize uploads its tiles',
        () async {
      // The exact field bug: buffered stroke reaches the CPU at end() but
      // the returned dirty tiles were dropped — ink stayed invisible until
      // an unrelated op re-drained those tiles. Finalize MUST upload and
      // fire onDirty like a live-streamed batch would.
      final backend = _FakeBackend()..returnTiles = true;
      final images = _RecordingImages();
      addTearDown(images.dispose);
      final dirtyKeys = <int>[];
      final preview = DabPreview()..beginStroke(enabled: true, baseSize: 12);
      final ctrl = StrokeController(
        backend: backend,
        surface: 1,
        preview: preview,
        images: images,
        onDirty: dirtyKeys.add,
      );

      await ctrl.begin('core.pen');
      await ctrl.feed([_s(1)]);
      await ctrl.feed([_s(2)]);
      expect(images.uploads, isEmpty, reason: 'buffered during preview');

      await ctrl.end();
      expect(images.uploads.length, 1,
          reason: 'finalized tiles must reach the display at pen-up');
      expect(images.uploads.single.single.tx, 1);
      expect(dirtyKeys, [tileKey(1, 2)], reason: 'onDirty fires for finalize');
    });

    test('inactive preview keeps the legacy per-batch CPU stream', () async {
      final backend = _FakeBackend();
      final preview = DabPreview()..beginStroke(enabled: false, baseSize: 12);
      final ctrl =
          StrokeController(backend: backend, surface: 1, preview: preview);

      await ctrl.begin('core.eraser');
      await ctrl.feed([_s(1)]);
      await ctrl.feed([_s(2)]);
      expect(backend.pushed.length, 2);
      await ctrl.end();
      // No stray buffered push at end (only the two streamed batches).
      expect(backend.pushed.length, 2);
      expect(backend.closed.length, 1);
    });

    test('no sink = pure legacy behaviour', () async {
      final backend = _FakeBackend();
      final ctrl = StrokeController(backend: backend, surface: 1);
      await ctrl.begin('core.pen');
      await ctrl.feed([_s(1)]);
      await ctrl.end();
      expect(backend.pushed.length, 1);
      expect(backend.closed.length, 1);
    });
  });

  group('DabPreview state machine', () {
    test('addSamples is a no-op while inactive', () {
      final p = DabPreview();
      expect(p.active, isFalse);
      p.addSamples([_s(1)]);
      expect(p.dabs, isEmpty);
    });

    test('radius tracks pressure; NaN falls back to 0.5', () {
      final p = DabPreview()..beginStroke(enabled: true, baseSize: 20);
      p.addSamples([
        _s(1, pressure: 1.0),
        _s(2, pressure: 0.0),
        _s(3, pressure: double.nan),
      ]);
      expect(p.dabs.length, 3);
      // base radius = baseSize/2 = 10; r = 10 * (0.35 + 0.65p)
      expect(p.dabs[0].radius, closeTo(10.0, 1e-9));
      expect(p.dabs[1].radius, closeTo(3.5, 1e-9));
      expect(p.dabs[2].radius, closeTo(6.75, 1e-9));
      expect(p.dabs[0].center, const Offset(1, 100));
    });

    test('far-apart samples interpolate a continuous path', () {
      // Field report: sparse pointer events rendered as separate dots.
      final p = DabPreview()..beginStroke(enabled: true, baseSize: 10);
      p.addSamples([_s(0)]);
      p.addSamples([_s(100)]); // 100px jump, rad = 5 → step 2 → ~50 dabs
      expect(p.dabs.length, greaterThan(20));
      // contiguous and monotonic along x
      for (var i = 1; i < p.dabs.length; i++) {
        expect(p.dabs[i].center.dx, greaterThanOrEqualTo(p.dabs[i - 1].center.dx));
      }
      expect(p.dabs.last.center.dx, 100);
    });

    test('clear deactivates and empties; notifies', () {
      final p = DabPreview()..beginStroke(enabled: true, baseSize: 8);
      var notified = 0;
      p.addListener(() => notified++);
      p.addSamples([_s(1)]);
      final before = notified;
      expect(before, greaterThan(0));
      p.clear();
      expect(p.active, isFalse);
      expect(p.dabs, isEmpty);
      expect(notified, greaterThan(before));
      // idempotent second clear must not notify again
      final n2 = notified;
      p.clear();
      expect(notified, n2);
    });

    testWidgets('shader absence degrades silently (flutter_test Skia)',
        (tester) async {
      // flutter_test cannot compile/load fragment programs; the overlay must
      // simply draw nothing instead of throwing (Tier B skip-if-absent).
      final p = DabPreview()..beginStroke(enabled: true, baseSize: 8);
      p.addSamples([_s(1)]);
      addTearDown(p.dispose);
      await tester.pumpWidget(MaterialApp(
        home: SizedBox(
          width: 200,
          height: 200,
          child: LivePreviewOverlay(preview: p, viewport: CanvasViewport()),
        ),
      ));
      expect(find.byKey(const Key('live-preview-overlay')), findsOneWidget);
    });
  });
}
