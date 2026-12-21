import 'package:flutter/widgets.dart';

import 'raster.dart';
import 'viewport.dart';

/// Draws decoded dirty tiles at page coordinates through an optional
/// [viewport] transform (M3 cells / page pan-zoom). M2c.
class RasterPane extends StatelessWidget {
  const RasterPane({
    super.key,
    required this.tiles,
    this.tileSize = 256,
    this.viewport,
  });

  final TileImages tiles;
  final int tileSize;

  /// Optional page transform; null = identity.
  final CanvasViewport? viewport;

  @override
  Widget build(BuildContext context) {
    // PERF-NEW-03.4 / PERF-NEW-04.2: CustomPainter accepts `repaint:` — the
    // notifier drives render-object repaints with ZERO widget rebuilds (the
    // old ListenableBuilder rebuilt the subtree on every upload).
    return CustomPaint(
      painter: RasterPainter(
        tiles: tiles,
        tileSize: tileSize,
        viewport: viewport,
      ),
    );
  }
}

class RasterPainter extends CustomPainter {
  RasterPainter({
    required this.tiles,
    required this.tileSize,
    this.viewport,
  }) // UX-R3-01: repaint on viewport transforms too, or pan/zoom/rotate
     // never reaches the raster layer.
    : super(
        repaint: viewport == null
            ? tiles.notifier
            : Listenable.merge([tiles.notifier, viewport]),
      );

  final TileImages tiles;
  final int tileSize;
  final CanvasViewport? viewport;

  /// PERF-NEW-03.4: one hoisted Paint for the whole tile loop.
  static final Paint _paint = Paint();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final vp = viewport;
    if (vp != null) {
      canvas.translate(vp.offsetX, vp.offsetY);
      if (vp.rotation != 0) canvas.rotate(vp.rotation);
      canvas.scale(vp.scale);
    }
    final step = tileSize.toDouble();
    tiles.loaded.forEach((key, img) {
      final tx = key & 0xffff;
      final ty = (key >> 16) & 0xffff;
      canvas.drawImage(img, Offset(tx * step, ty * step), _paint);
    });
    canvas.restore();
  }

  @override
  bool shouldRepaint(RasterPainter oldDelegate) =>
      oldDelegate.tiles != tiles ||
      oldDelegate.tileSize != tileSize ||
      oldDelegate.viewport != viewport;
}