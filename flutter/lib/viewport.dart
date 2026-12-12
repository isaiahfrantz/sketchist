import 'dart:ui' show Offset;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Viewport transform for the Sketchist canvas: pan / zoom / rotate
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

  /// Canvas + page sizes for pan clamping (set by the editor's LayoutBuilder
  /// and by [fit]). While unknown (0), panning is unclamped.
  double boundW = 0;
  double boundH = 0;
  double boundPageW = 0;
  double boundPageH = 0;

  /// Minimum overlap (px) the page must keep with the viewport per axis
  /// after clamping — the page can never be panned out of its canvas pane
  /// (user report: it slid toward/over the toolbar and page-list area).
  static const double keepVisible = 120;

  /// Record the canvas/page sizes and re-apply the pan clamp. Silent (no
  /// notify): called from build, where listeners must not fire.
  void setBounds(double w, double h, double pageW, double pageH) {
    boundW = w;
    boundH = h;
    boundPageW = pageW;
    boundPageH = pageH;
    _clampOffsets();
  }

  void _clampOffsets() {
    if (boundW <= 0 || boundH <= 0 || boundPageW <= 0 || boundPageH <= 0) {
      return;
    }
    offsetX = _clampAxis(offsetX, boundPageW * scale, boundW);
    offsetY = _clampAxis(offsetY, boundPageH * scale, boundH);
  }

  /// One-axis clamp: the page extent must overlap the viewport by at least
  /// [keepVisible]; tiny viewports degenerate to centring instead of an
  /// inverted range.
  static double _clampAxis(double offset, double scaled, double view) {
    final keep = math.min(keepVisible, view / 2);
    final lo = keep - scaled;
    final hi = view - keep;
    if (lo > hi) return (lo + hi) / 2;
    return offset.clamp(lo, hi);
  }

  void panBy(double dx, double dy) {
    offsetX += dx;
    offsetY += dy;
    _clampOffsets();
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
    _clampOffsets();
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
    _clampOffsets();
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
  /// for API stability; width-bound is the contract. Pass [notify] = false
  /// when calling from a LayoutBuilder during build, then notify post-frame.
  void fit(
    double w,
    double h,
    double vw,
    double vh, {
    double margin = 20,
    bool notify = true,
  }) {
    rotation = 0;
    boundW = vw;
    boundH = vh;
    boundPageW = w;
    boundPageH = h;
    final double usableW = math.max(vw - margin * 2, 1);
    scale = (usableW / w).clamp(minScale, maxScale);
    offsetX = (vw - w * scale) / 2;
    offsetY = margin;
    _clampOffsets();
    if (notify) notifyListeners();
  }

  /// Fit a [w]x[h] page to the viewport HEIGHT, centered with [margin].
  void fitHeight(
    double w,
    double h,
    double vw,
    double vh, {
    double margin = 20,
    bool notify = true,
  }) {
    rotation = 0;
    boundW = vw;
    boundH = vh;
    boundPageW = w;
    boundPageH = h;
    final double usableH = math.max(vh - margin * 2, 1);
    scale = (usableH / h).clamp(minScale, maxScale);
    offsetX = (vw - w * scale) / 2;
    offsetY = (vh - h * scale) / 2;
    _clampOffsets();
    if (notify) notifyListeners();
  }

  /// Trigger listeners (used post-frame after a silent build-time [fit]).
  void notify() => notifyListeners();
}