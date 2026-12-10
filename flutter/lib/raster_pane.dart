import 'package:flutter/widgets.dart';

import 'raster.dart';

/// Draws decoded dirty tiles at page coordinates (identity transform for now;
/// the viewport transform arrives with M3 cells). M2c.
class RasterPane extends StatelessWidget {
  const RasterPane({super.key, required this.tiles, this.tileSize = 256});

  final TileImages tiles;
  final int tileSize;

  @override
  Widget build(BuildContext context) {
    // repaint on async tile uploads without widget-tree rebuilds
    // (review BUG-RASTER-01); CustomPaint has no repaint param, so the
    // notifier drives a ListenableBuilder around it.
    return ListenableBuilder(
      listenable: tiles.notifier,
      builder: (context, _) => CustomPaint(
        painter: RasterPainter(tiles: tiles, tileSize: tileSize),
      ),
    );
  }
}

class RasterPainter extends CustomPainter {
  RasterPainter({required this.tiles, required this.tileSize});

  final TileImages tiles;
  final int tileSize;

  @override
  void paint(Canvas canvas, Size size) {
    for (final entry in tiles.loaded.entries) {
      final parts = entry.key.split(',');
      final tx = double.parse(parts[0]);
      final ty = double.parse(parts[1]);
      canvas.drawImage(
        entry.value,
        Offset(tx * tileSize, ty * tileSize),
        Paint(),
      );
    }
  }

  @override
  bool shouldRepaint(RasterPainter oldDelegate) => true; // tiles load async
}