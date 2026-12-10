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
    final x = (e >> 16) & 0xffff;
    final y = e & 0xffff;
    out.add(Offset(x.toDouble(), y.toDouble()));
  }
  return out;
}

/// Marching-ants overlay: 1px dashes on the mask boundary, phase-animated.
class AntsPainter extends CustomPainter {
  AntsPainter({required this.edges, this.phase = 0, this.color = const Color(0xFF000000)});

  final List<Offset> edges;
  final int phase;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (final e in edges) {
      if (((e.dx + e.dy + phase) % 2).round() == 0) {
        canvas.drawRect(Rect.fromLTWH(e.dx, e.dy, 1, 1), paint);
      }
    }
  }

  @override
  bool shouldRepaint(AntsPainter old) =>
      old.edges != edges || old.phase != phase || old.color != color;
}