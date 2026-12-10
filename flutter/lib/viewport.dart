import 'dart:ui' show Offset;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Viewport transform for the GutterPen canvas: pan / zoom / rotate
/// (port of the apps/web/src/lib/view.ts semantics; SPEC §1, M1 scope).
///
/// Transform contract (matches _SheetPainter): screen = offset + R(rotation)
/// · (page · scale). Review UX-01: zoom/rotate must be rotation-aware and
/// keep their focal point pinned; screenToPage/pageToScreen expose the exact
/// inverse for drawing, hit-testing and selection.
/// PERF-NEW-04.2: the viewport notifies painters via `repaint:` instead of
/// forcing widget rebuilds through setState on every gesture frame.
class CanvasViewport extends ChangeNotifier {
  CanvasViewport({
    this.offsetX = 0,
    this.offsetY = 0,
    this.scale = 1,
    this.rotation = 0,
  });

  double offsetX;
  double offsetY;
  double scale;
  double rotation;

  static const double minScale = 0.05;
  static const double maxScale = 8;

  void panBy(double dx, double dy) {
    offsetX += dx;
    offsetY += dy;
    notifyListeners();
  }

  /// Screen → page (exact inverse of [pageToScreen]).
  Offset screenToPage(Offset screen) {
    final double dx = screen.dx - offsetX;
    final double dy = screen.dy - offsetY;
    final double cos = math.cos(-rotation);
    final double sin = math.sin(-rotation);
    final double rx = dx * cos - dy * sin;
    final double ry = dx * sin + dy * cos;
    return Offset(rx / scale, ry / scale);
  }

  /// Page → screen.
  Offset pageToScreen(Offset page) {
    final double cos = math.cos(rotation);
    final double sin = math.sin(rotation);
    final double sx = page.dx * scale;
    final double sy = page.dy * scale;
    return Offset(
      offsetX + sx * cos - sy * sin,
      offsetY + sx * sin + sy * cos,
    );
  }

  /// Zoom keeping the SCREEN point (cx, cy) fixed — rotation-aware (UX-01.1):
  /// the page point under the focal before the zoom is still under it after.
  void zoomAt(double factor, double cx, double cy) {
    final double ns = (scale * factor).clamp(minScale, maxScale);
    if (ns == scale) return;
    _pinPagePointTo(screenToPage(Offset(cx, cy)), cx, cy, ns, rotation);
    scale = ns;
    notifyListeners();
  }

  void rotateBy(double radians) {
    rotation += radians;
  }

  /// Rotate about the SCREEN focal (cx, cy), keeping that point pinned
  /// (UX-01.2): the old rotateBy pivoted around page (0,0).
  void rotateAt(double radians, double cx, double cy) {
    final Offset focalPage = screenToPage(Offset(cx, cy));
    rotation += radians;
    _pinPagePointTo(focalPage, cx, cy, scale, rotation);
    notifyListeners();
  }

  /// Solve for the offset so [page] maps to (cx, cy) under (scale, rotation).
  void _pinPagePointTo(Offset page, double cx, double cy, double s, double rot) {
    final double cos = math.cos(rot);
    final double sin = math.sin(rot);
    final double sx = page.dx * s;
    final double sy = page.dy * s;
    offsetX = cx - (sx * cos - sy * sin);
    offsetY = cy - (sx * sin + sy * cos);
  }

  /// Fit a [w]x[h] page to the viewport WIDTH, top-aligned with [margin]
  /// (DESIGN §6.29 default open view; UX-04.2). Tiny constraints clamp
  /// instead of producing negative scales (UX-04.1). [h]/[vh] are accepted
  /// for API stability; width-bound is the contract.
  void fit(double w, double h, double vw, double vh, {double margin = 20}) {
    rotation = 0;
    final double usableW = math.max(vw - margin * 2, 1);
    scale = (usableW / w).clamp(minScale, maxScale);
    offsetX = (vw - w * scale) / 2;
    offsetY = margin;
    notifyListeners();
  }
}