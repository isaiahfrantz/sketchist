/// Viewport transform for the GutterPen canvas: pan / zoom / rotate
/// (port of the apps/web/src/lib/view.ts semantics; SPEC §1, M1 scope).
class CanvasViewport {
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
  }

  /// Zoom keeping the page point under [cx, cy] (screen px) fixed.
  void zoomAt(double factor, double cx, double cy) {
    final double ns = (scale * factor).clamp(minScale, maxScale);
    if (ns == scale) return;
    final double px = (cx - offsetX) / scale;
    final double py = (cy - offsetY) / scale;
    offsetX = cx - px * ns;
    offsetY = cy - py * ns;
    scale = ns;
  }

  void rotateBy(double radians) {
    rotation += radians;
  }

  /// Fit a page of [w]x[h] centered in a [vw]x[vh] viewport with [margin].
  void fit(double w, double h, double vw, double vh, {double margin = 20}) {
    rotation = 0;
    scale = ((vw - margin * 2) / w < (vh - margin * 2) / h
            ? (vw - margin * 2) / w
            : (vh - margin * 2) / h)
        .clamp(minScale, maxScale);
    offsetX = (vw - w * scale) / 2;
    offsetY = (vh - h * scale) / 2;
  }
}