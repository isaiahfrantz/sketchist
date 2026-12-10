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

// ---------- M3c: zoomed cell-canvas edit mode ----------

/// View transform for the cell-canvas edit mode: pan + pinch-zoom about the
/// gesture focal point, clamped like the page viewport.
class CellEditController {
  double offsetX = 0;
  double offsetY = 0;
  double scale = 1;

  static const minScale = 0.2;
  static const maxScale = 8.0;

  void panBy(double dx, double dy) {
    offsetX += dx;
    offsetY += dy;
  }

  /// Zoom by `factor` keeping the screen point `focal` pinned.
  void scaleByAbout(Offset focal, double factor) {
    final ns = (scale * factor).clamp(minScale, maxScale);
    if (ns == scale) return;
    offsetX = focal.dx - (focal.dx - offsetX) * (ns / scale);
    offsetY = focal.dy - (focal.dy - offsetY) * (ns / scale);
    scale = ns;
  }
}

/// Zoomed edit mode inside one cell: content pans/zooms under a FIXED frame
/// whose dashed clip outline never moves with the view (DESIGN §3.1 cell
/// canvas; mirrors the TS bubble-edit view's fixed bar/frame rule). Gesture
/// wiring follows the page viewport: single scale recognizer, per-event
/// focal delta for pan and a last-scale ratio for zoom.
class CellEditView extends StatefulWidget {
  const CellEditView({
    super.key,
    required this.polylines,
    this.controller,
    this.onExit,
    this.borderWidth = 4,
  });

  final List<List<Offset>> polylines;
  final CellEditController? controller;
  final VoidCallback? onExit;
  final double borderWidth;

  @override
  State<CellEditView> createState() => _CellEditViewState();
}

class _CellEditViewState extends State<CellEditView> {
  late final CellEditController _ctrl =
      widget.controller ?? CellEditController();
  double _lastScale = 1;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final frame = Rect.fromLTWH(
          0,
          0,
          constraints.maxWidth,
          constraints.maxHeight,
        );
        return Stack(
          children: [
            GestureDetector(
              onScaleStart: (_) => _lastScale = 1,
              onScaleUpdate: (s) => setState(() {
                _ctrl.panBy(s.focalPointDelta.dx, s.focalPointDelta.dy);
                _ctrl.scaleByAbout(s.localFocalPoint, s.scale / _lastScale);
                _lastScale = s.scale;
              }),
              child: CustomPaint(
                size: Size(constraints.maxWidth, constraints.maxHeight),
                painter: CellEditPainter(
                  controller: _ctrl,
                  polylines: widget.polylines,
                  clipOutline: frame,
                  borderWidth: widget.borderWidth,
                ),
              ),
            ),
            if (widget.onExit != null)
              Positioned(
                top: 8,
                right: 8,
                child: GestureDetector(
                  onTap: widget.onExit,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0xDD101014),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: Text(
                        'Done',
                        style: TextStyle(color: Color(0xFFFFFFFF)),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Painter for the edit mode: content under the view transform, dashed
/// fixed-frame clip outline in screen space.
class CellEditPainter extends CustomPainter {
  CellEditPainter({
    required this.controller,
    required this.polylines,
    required this.clipOutline,
    this.borderWidth = 4,
  });

  final CellEditController controller;
  final List<List<Offset>> polylines;
  final Rect clipOutline;
  final double borderWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = const Color(0xFF101014)
      ..strokeWidth = borderWidth
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;
    canvas
      ..save()
      ..translate(controller.offsetX, controller.offsetY)
      ..scale(controller.scale);
    for (final line in polylines) {
      if (line.length < 2) continue;
      canvas.drawPoints(PointMode.polygon, line, stroke);
    }
    canvas.restore();
    dashRect(canvas, stroke, clipOutline.deflate(borderWidth / 2));
  }

  @override
  bool shouldRepaint(CellEditPainter old) =>
      old.controller != controller ||
      old.controller.scale != controller.scale ||
      old.controller.offsetX != controller.offsetX ||
      old.controller.offsetY != controller.offsetY ||
      old.polylines != polylines ||
      old.clipOutline != clipOutline;
}

/// Dashed rectangle (screen-space frame outlines).
void dashRect(Canvas canvas, Paint paint, Rect r) {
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