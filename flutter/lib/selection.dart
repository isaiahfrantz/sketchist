import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'bridge/selection.dart';

/// Selection over FFI (M4b): page registry + magic-select endpoints behind an
/// injectable interface (same pattern as `RasterBackend` / `CellsBackend`).
abstract class SelectionBackend {
  Future<int> openPage(int width, int height);
  Future<void> stamp(int page, int x, int y, int r, int g, int b);
  Future<Uint8List?> pixel(int page, int x, int y);
  Future<SelMaskDto?> flood(int page, int x, int y, int tolerance, int gap);
  Future<SelMaskDto?> grow(SelMaskDto mask, double r, int? boundsW, int? boundsH);
  Future<SelMaskDto?> shrink(SelMaskDto mask, int r);
  Future<ClipDto?> extract(int page, SelMaskDto mask);
  Future<void> erase(int page, SelMaskDto mask);
  Future<int> recolor(int page, SelMaskDto mask, int r, int g, int b);
  Future<int> invert(int page, SelMaskDto mask);
  Future<SelMaskDto?> flip(int page, SelMaskDto mask, bool horizontal);
  Future<SelMaskDto?> rotate(int page, SelMaskDto mask, int deg);
  Future<SelMaskDto?> stretch(int page, SelMaskDto mask, double fx, double fy);
  Future<void> paste(int page, ClipDto clip, int dx, int dy);
  Future<bool> closePage(int page);
}

class FfiSelectionBackend implements SelectionBackend {
  const FfiSelectionBackend();

  @override
  Future<int> openPage(int width, int height) =>
      pageOpen(width: width, height: height);

  @override
  Future<void> stamp(int page, int x, int y, int r, int g, int b) =>
      pageStamp(page: page, x: x, y: y, r: r, g: g, b: b);

  @override
  Future<Uint8List?> pixel(int page, int x, int y) =>
      pagePixel(page: page, x: x, y: y);

  @override
  Future<SelMaskDto?> flood(int page, int x, int y, int tolerance, int gap) =>
      selFlood(page: page, x: x, y: y, tolerance: tolerance, gap: gap);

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
  Future<void> erase(int page, SelMaskDto mask) =>
      selErase(page: page, mask: mask);

  @override
  Future<int> recolor(int page, SelMaskDto mask, int r, int g, int b) =>
      selRecolor(page: page, mask: mask, r: r, g: g, b: b);

  @override
  Future<int> invert(int page, SelMaskDto mask) =>
      selInvert(page: page, mask: mask);

  @override
  Future<SelMaskDto?> flip(int page, SelMaskDto mask, bool horizontal) =>
      selFlip(page: page, mask: mask, horizontal: horizontal);

  @override
  Future<SelMaskDto?> rotate(int page, SelMaskDto mask, int deg) =>
      selRotate(page: page, mask: mask, deg: deg);

  @override
  Future<SelMaskDto?> stretch(
    int page,
    SelMaskDto mask,
    double fx,
    double fy,
  ) =>
      selStretch(page: page, mask: mask, fx: fx, fy: fy);

  @override
  Future<void> paste(int page, ClipDto clip, int dx, int dy) =>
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
    this.scale = 1,
    this.halo = const Color(0xFFFFFFFF),
    this.color = const Color(0xFF3B82F6),
  });

  final List<Offset> edges;
  final int phase;

  /// Current view zoom: ants stay ~1.5 screen px regardless of zoom.
  final double scale;
  final Color halo;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = scale <= 0 ? 1.0 : scale;
    final haloPaint = Paint()..color = halo;
    final bluePaint = Paint()..color = color;
    final haloSize = 3.0 / s;
    final blueSize = 1.5 / s;
    for (final e in edges) {
      canvas.drawRect(
        Rect.fromLTWH(e.dx - haloSize / 2, e.dy - haloSize / 2, haloSize, haloSize),
        haloPaint,
      );
      if (((e.dx + e.dy + phase) % 2).round() == 0) {
        canvas.drawRect(
          Rect.fromLTWH(e.dx - blueSize / 2, e.dy - blueSize / 2, blueSize, blueSize),
          bluePaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(AntsPainter old) =>
      old.edges != edges ||
      old.phase != phase ||
      old.scale != scale ||
      old.halo != halo ||
      old.color != color;
}