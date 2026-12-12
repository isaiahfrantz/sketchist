import 'package:flutter/material.dart';

import 'balloons.dart';
import 'text_fields.dart';
import 'viewport.dart';

/// Paints balloons and text fields **interleaved by z-order** (the order of
/// the persisted `objects` array), above every other page layer. Clicking an
/// object moves it to the end of the order, so the last-clicked object is
/// on top across kinds.
class TopObjectsPainter extends CustomPainter {
  const TopObjectsPainter({
    required this.balloons,
    required this.texts,
    required this.topOrder,
    required this.vp,
    this.selectedId,
    this.showHandles = false,
  });

  final List<BalloonSpec> balloons;
  final List<TextFieldSpec> texts;
  final List<String> topOrder;
  final CanvasViewport vp;
  final String? selectedId;
  final bool showHandles;

  @override
  void paint(Canvas canvas, Size size) {
    if (balloons.isEmpty && texts.isEmpty) return;
    canvas.save();
    canvas.translate(vp.offsetX, vp.offsetY);
    if (vp.rotation != 0) canvas.rotate(vp.rotation);
    canvas.scale(vp.scale);
    final bById = {for (final b in balloons) b.id: b};
    final tById = {for (final t in texts) t.id: t};
    final ids = topOrder.isNotEmpty
        ? topOrder
        : <String>[...bById.keys, ...tById.keys];
    for (final id in ids) {
      final b = bById[id];
      if (b != null) {
        paintBalloonBody(canvas, b,
            vp: vp, selectedId: selectedId, showHandles: showHandles);
        continue;
      }
      final t = tById[id];
      if (t != null) {
        paintTextFieldBody(canvas, t,
            vp: vp, selectedId: selectedId, showHandles: showHandles);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant TopObjectsPainter old) => true;
}