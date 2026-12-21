import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'dart:ui' as ui show PointMode;

import 'bridge/selection.dart';
import 'bridge/stroke.dart';

/// Selection over FFI (M4b): page registry + magic-select endpoints behind an
/// injectable interface (same pattern as `RasterBackend` / `CellsBackend`).
abstract class SelectionBackend {
  Future<int> openPage(int width, int height);
  Future<List<DirtyTile>> stamp(int page, int x, int y, int r, int g, int b);
  Future<Uint8List?> pixel(int page, int x, int y);
  Future<SelMaskDto?> flood(int page, int x, int y, int tolerance, int gap);
  /// Solid shape mask (rect / ellipse) over the page grid.
  Future<SelMaskDto?> shape(
      int page, String kind, int x0, int y0, int x1, int y1);
  Future<SelMaskDto?> grow(SelMaskDto mask, double r, int? boundsW, int? boundsH);
  Future<SelMaskDto?> shrink(SelMaskDto mask, int r);
  Future<ClipDto?> extract(int page, SelMaskDto mask);
  // CORR-NEW-03: mutating edits hand the changed tiles back so the canvas
  // uploads them immediately instead of waiting for a later brush stroke.
  Future<List<DirtyTile>> erase(int page, SelMaskDto mask);
  Future<List<DirtyTile>> recolor(int page, SelMaskDto mask, int r, int g, int b);
  Future<List<DirtyTile>> invert(int page, SelMaskDto mask);
  Future<SelEditDto?> flip(int page, SelMaskDto mask, bool horizontal);
  Future<SelEditDto?> rotate(int page, SelMaskDto mask, int deg);
  Future<SelEditDto?> stretch(int page, SelMaskDto mask, double fx, double fy);
  Future<List<DirtyTile>> paste(int page, ClipDto clip, int dx, int dy);
  Future<bool> closePage(int page);
}

class FfiSelectionBackend implements SelectionBackend {
  const FfiSelectionBackend();

  @override
  Future<int> openPage(int width, int height) =>
      pageOpen(width: width, height: height);

  @override
  Future<List<DirtyTile>> stamp(int page, int x, int y, int r, int g, int b) =>
      pageStamp(page: page, x: x, y: y, r: r, g: g, b: b);

  @override
  Future<Uint8List?> pixel(int page, int x, int y) =>
      pagePixel(page: page, x: x, y: y);

  @override
  Future<SelMaskDto?> flood(int page, int x, int y, int tolerance, int gap) =>
      selFlood(page: page, x: x, y: y, tolerance: tolerance, gap: gap);

  @override
  Future<SelMaskDto?> shape(
    int page,
    String kind,
    int x0,
    int y0,
    int x1,
    int y1,
  ) =>
      selShape(page: page, kind: kind, x0: x0, y0: y0, x1: x1, y1: y1);

  @override
  Future<SelMaskDto?> grow(
    SelMaskDto mask,
    double r,
    int? boundsW,
    int? boundsH,
  ) =>
      selGrow(mask: mask, r: r, boundsW: boundsW, boundsH: boundsH);

  @override
  Future<SelMaskDto?> shrink(SelMaskDto mask, int r) =>
      selShrink(mask: mask, r: r);

  @override
  Future<ClipDto?> extract(int page, SelMaskDto mask) =>
      selExtract(page: page, mask: mask);

  @override
  Future<List<DirtyTile>> erase(int page, SelMaskDto mask) =>
      selErase(page: page, mask: mask);

  @override
  Future<List<DirtyTile>> recolor(int page, SelMaskDto mask, int r, int g, int b) =>
      selRecolor(page: page, mask: mask, r: r, g: g, b: b);

  @override
  Future<List<DirtyTile>> invert(int page, SelMaskDto mask) =>
      selInvert(page: page, mask: mask);

  @override
  Future<SelEditDto?> flip(int page, SelMaskDto mask, bool horizontal) =>
      selFlip(page: page, mask: mask, horizontal: horizontal);

  @override
  Future<SelEditDto?> rotate(int page, SelMaskDto mask, int deg) =>
      selRotate(page: page, mask: mask, deg: deg);

  @override
  Future<SelEditDto?> stretch(
    int page,
    SelMaskDto mask,
    double fx,
    double fy,
  ) =>
      selStretch(page: page, mask: mask, fx: fx, fy: fy);

  @override
  Future<List<DirtyTile>> paste(int page, ClipDto clip, int dx, int dy) =>
      selPaste(page: page, clip: clip, dx: dx, dy: dy);

  @override
  Future<bool> closePage(int page) => pageClose(page: page);
}

/// Decodes packed (x<<16)|y boundary pixels into page-space offsets.
List<Offset> maskEdgeOffsets(SelMaskDto mask) {
  final out = <Offset>[];
  for (final e in mask.edge) {
    // signed 16-bit halves: a negative coord must not unpack as +65535
    final x = ((e >> 16) & 0xffff).toSigned(16);
    final y = (e & 0xffff).toSigned(16);
    out.add(Offset(x.toDouble(), y.toDouble()));
  }
  return out;
}

/// Marching-ants overlay: white halo + high-contrast blue dashes on the mask
/// boundary, sized in SCREEN pixels (review UX-03.4: black 1px page-space dots
/// were invisible over dark ink and vanished when zoomed out).
class AntsPainter extends CustomPainter {
  AntsPainter({
    required this.edges,
    this.phase = 0,
    this.phaseNotifier,
    this.scale = 1,
    this.halo = const Color(0xFFFFFFFF),
    this.color = const Color(0xFF3B82F6),
  });

  final List<Offset> edges;
  final int phase;
  final ValueNotifier<int>? phaseNotifier;

  /// Current view zoom: ants stay ~1.5 screen px regardless of zoom.
  final double scale;
  final Color halo;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (edges.isEmpty) return;
    final currentPhase = phaseNotifier?.value ?? phase;
    final s = scale <= 0 ? 1.0 : scale;
    final haloSize = 3.0 / s;
    final blueSize = 1.5 / s;
    // PERF-NEW-04.1: two batched point draws per tick instead of up to 30k
    // individual drawRect calls on complex line-art selections.
    final haloPts = Float32List(edges.length * 2);
    final bluePts = Float32List(edges.length * 2);
    var blue = 0;
    for (var i = 0; i < edges.length; i++) {
      final e = edges[i];
      haloPts[i * 2] = e.dx;
      haloPts[i * 2 + 1] = e.dy;
      if (((e.dx + e.dy + currentPhase) % 2).round() == 0) {
        bluePts[blue * 2] = e.dx;
        bluePts[blue * 2 + 1] = e.dy;
        blue++;
      }
    }
    canvas.drawRawPoints(
      ui.PointMode.points,
      haloPts,
      Paint()
        ..color = halo
        ..strokeWidth = haloSize
        ..strokeCap = StrokeCap.square,
    );
    if (blue > 0) {
      canvas.drawRawPoints(
        ui.PointMode.points,
        Float32List.sublistView(bluePts, 0, blue * 2),
        Paint()
          ..color = color
          ..strokeWidth = blueSize
          ..strokeCap = StrokeCap.square,
      );
    }
  }

  @override
  bool shouldRepaint(AntsPainter old) =>
      old.edges != edges ||
      old.phase != phase ||
      old.phaseNotifier != phaseNotifier ||
      old.scale != scale ||
      old.halo != halo ||
      old.color != color;
}