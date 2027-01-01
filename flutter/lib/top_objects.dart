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
    this.onTopFilter,
    this.hoveredId,
    this.editingTextId,
  }) : super(repaint: vp);

  final List<BalloonSpec> balloons;
  final List<TextFieldSpec> texts;
  final List<String> topOrder;
  final CanvasViewport vp;
  final String? selectedId;
  final bool showHandles;

  /// When non-null, paint only objects whose `onTop` matches (used to split
  /// the layer into under-cells / above-cells painters).
  final bool? onTopFilter;

  /// Object whose border highlights blue (sidebar hover).
  final String? hoveredId;

  /// Text field being edited inline on the canvas: its painted content is
  /// skipped (a live [TextField] overlays it); border/handles still paint.
  final String? editingTextId;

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
        if (onTopFilter != null && b.onTop != onTopFilter) continue;
        paintBalloonBody(canvas, b,
            vp: vp, selectedId: selectedId, showHandles: showHandles);
        if (id == hoveredId) {
          _paintHover(canvas, b.rect);
        }
        continue;
      }
      final t = tById[id];
      if (t != null) {
        if (onTopFilter != null && t.onTop != onTopFilter) continue;
        paintTextFieldBody(canvas, t,
            vp: vp,
            selectedId: selectedId,
            showHandles: showHandles,
            hideContent: id == editingTextId);
        if (id == hoveredId) {
          _paintHover(canvas, t.rect);
        }
      }
    }
    canvas.restore();
  }

  /// Blue highlight outline around a hovered top object's border.
  void _paintHover(Canvas canvas, Rect rect) {
    final s = vp.scale <= 0 ? 1.0 : vp.scale;
    final p = Paint()
      ..color = const Color(0xFF1E88E5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5 / s;
    canvas.drawRect(rect, p);
  }

  @override
  bool shouldRepaint(covariant TopObjectsPainter old) => true;
}