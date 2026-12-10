import 'package:flutter/material.dart';

import 'viewport.dart';

/// Sheet geometry (SPEC §2.1): 1600x2200 page space, 256px tiles.
const double pageW = 1600;
const double pageH = 2200;
const double tile = 256;

void main() => runApp(const GutterPenApp());

class GutterPenApp extends StatelessWidget {
  const GutterPenApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'GutterPen',
      theme: ThemeData(brightness: Brightness.dark, useMaterial3: true),
      home: const Scaffold(body: CanvasPane()),
    );
  }
}

/// M1 canvas: pan / pinch-zoom / rotate over the blank sheet.
class CanvasPane extends StatefulWidget {
  const CanvasPane({super.key});

  @override
  State<CanvasPane> createState() => _CanvasPaneState();
}

class _CanvasPaneState extends State<CanvasPane> {
  final CanvasViewport vp = CanvasViewport();
  // scale/rotation arrive cumulative-since-gesture-start; keep per-event deltas
  double _lastScale = 1;
  double _lastRot = 0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // full-width fit on first layout (mirrors the TS app's default mode)
        if (vp.scale == 1 && vp.offsetX == 0 && vp.offsetY == 0) {
          vp.fit(pageW, pageH, constraints.maxWidth, constraints.maxHeight);
        }
        return GestureDetector(
          onScaleStart: (_) { _lastScale = 1; _lastRot = 0; },
          onScaleUpdate: (s) => setState(() {
            vp.panBy(s.focalPointDelta.dx, s.focalPointDelta.dy);
            vp.zoomAt(s.scale / _lastScale, s.localFocalPoint.dx, s.localFocalPoint.dy);
            vp.rotateBy(s.rotation - _lastRot);
            _lastScale = s.scale;
            _lastRot = s.rotation;
          }),
          child: CustomPaint(key: const ValueKey<String>("sheet"), painter: _SheetPainter(vp)),
        );
      },
    );
  }
}

class _SheetPainter extends CustomPainter {
  _SheetPainter(this.vp);

  final CanvasViewport vp;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF14161A));
    canvas.save();
    canvas.translate(vp.offsetX, vp.offsetY);
    canvas.rotate(vp.rotation);
    canvas.scale(vp.scale);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, pageW, pageH),
      Paint()..color = const Color(0xFFF4F1EA),
    );
    final grid = Paint()
      ..color = const Color(0x11000000)
      ..strokeWidth = 1 / vp.scale;
    for (double x = tile; x < pageW; x += tile) {
      canvas.drawLine(Offset(x, 0), Offset(x, pageH), grid);
    }
    for (double y = tile; y < pageH; y += tile) {
      canvas.drawLine(Offset(0, y), Offset(pageW, y), grid);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SheetPainter old) => true;
}