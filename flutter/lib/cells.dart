import 'dart:typed_data';
import 'dart:ui' show PointMode;

import 'package:flutter/widgets.dart';

import 'bridge/cells.dart';

/// Cell geometry over FFI (M3b): the Rust `gpen-ffi::cells` surface wrapped
/// behind an injectable interface so flows are testable without the native
/// lib (same pattern as `RasterBackend` / `StatsBackend`).
abstract class CellsBackend {
  Future<Float64List> shapePolygon(CellShapeDto shape);
  Future<CellBoxDto> shapeBounds(CellShapeDto shape);
  Future<List<Float64List>> borderPolylines(
    CellShapeDto shape,
    CellBorderDto border,
    int seed,
  );
  Future<Float64List> offsetPolygon(Float64List flat, double d);
  Future<Float64List> buildRepeat(RepeatSpecDto spec);
  Future<Uint8List> clipMask(CellShapeDto shape, int w, int h, double edgeTol);
  Future<List<TemplateDto>> templates();
  Future<List<CellShapeDto>> templateShapes(String id, double w, double h);
}

class FfiCellsBackend implements CellsBackend {
  const FfiCellsBackend();

  @override
  Future<Float64List> shapePolygon(CellShapeDto shape) =>
      cellShapePolygon(shape: shape);

  @override
  Future<CellBoxDto> shapeBounds(CellShapeDto shape) =>
      cellShapeBounds(shape: shape);

  @override
  Future<List<Float64List>> borderPolylines(
    CellShapeDto shape,
    CellBorderDto border,
    int seed,
  ) =>
      cellBorderPolylines(shape: shape, border: border, seed: seed);

  @override
  Future<Float64List> offsetPolygon(Float64List flat, double d) =>
      cellOffsetPolygon(points: flat, d: d);

  @override
  Future<Float64List> buildRepeat(RepeatSpecDto spec) =>
      cellBuildRepeat(spec: spec);

  @override
  Future<Uint8List> clipMask(
    CellShapeDto shape,
    int w,
    int h,
    double edgeTol,
  ) =>
      cellClipMask(shape: shape, w: w, h: h, edgeTol: edgeTol);

  @override
  Future<List<TemplateDto>> templates() => cellTemplates();

  @override
  Future<List<CellShapeDto>> templateShapes(String id, double w, double h) =>
      cellTemplateShapes(id: id, w: w, h: h);
}

/// Flat [x0,y0,x1,y1,...] buffer to paint points.
List<Offset> flatToPoints(Float64List flat) {
  final out = <Offset>[];
  for (var i = 0; i + 1 < flat.length; i += 2) {
    out.add(Offset(flat[i], flat[i + 1]));
  }
  return out;
}

/// Draws cell border polylines plus the fixed-frame clip outline used by the
/// zoomed cell-canvas edit mode (M3b). Page-space coordinates; the caller
/// applies the view transform.
class CellPane extends StatelessWidget {
  const CellPane({
    super.key,
    required this.polylines,
    this.clipOutline,
    this.strokeWidth = 4,
    this.strokeColor = const Color(0xFF101014),
  });

  final List<List<Offset>> polylines;

  /// Screen-space rect of the edit-mode frame (fixed while panning).
  final Rect? clipOutline;
  final double strokeWidth;
  final Color strokeColor;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: CellOutlinePainter(
        polylines: polylines,
        clipOutline: clipOutline,
        strokeWidth: strokeWidth,
        strokeColor: strokeColor,
      ),
    );
  }
}

class CellOutlinePainter extends CustomPainter {
  CellOutlinePainter({
    required this.polylines,
    this.clipOutline,
    this.strokeWidth = 4,
    this.strokeColor = const Color(0xFF101014),
  });

  final List<List<Offset>> polylines;
  final Rect? clipOutline;
  final double strokeWidth;
  final Color strokeColor;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = strokeColor
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;
    for (final line in polylines) {
      if (line.length < 2) continue;
      canvas.drawPoints(PointMode.polygon, line, paint);
    }
    final outline = clipOutline;
    if (outline != null) {
      // fixed-frame clip outline: dashed inset border, screen space
      final dash = Paint()
        ..color = strokeColor
        ..strokeWidth = strokeWidth
        ..style = PaintingStyle.stroke;
      _dashedRect(canvas, dash, outline.deflate(strokeWidth / 2));
    }
  }

  void _dashedRect(Canvas canvas, Paint paint, Rect r) {
    const dash = 10.0;
    const gap = 6.0;
    void edge(Offset a, Offset b) {
      final len = (b - a).distance;
      if (len <= 0) return;
      final dir = (b - a) / len;
      var t = 0.0;
      while (t < len) {
        final end = (t + dash).clamp(0.0, len);
        canvas.drawLine(a + dir * t, a + dir * end, paint);
        t = end + gap;
      }
    }

    edge(r.topLeft, r.topRight);
    edge(r.topRight, r.bottomRight);
    edge(r.bottomRight, r.bottomLeft);
    edge(r.bottomLeft, r.topLeft);
  }

  @override
  bool shouldRepaint(CellOutlinePainter old) =>
      old.polylines != polylines ||
      old.clipOutline != clipOutline ||
      old.strokeWidth != strokeWidth ||
      old.strokeColor != strokeColor;
}