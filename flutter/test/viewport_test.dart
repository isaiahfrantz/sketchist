import 'package:flutter_test/flutter_test.dart';
import 'package:gutterpen/viewport.dart';

void main() {
  group('Viewport', () {
    test('panBy translates offsets', () {
      final vp = CanvasViewport();
      vp.panBy(12, -5);
      expect(vp.offsetX, 12);
      expect(vp.offsetY, -5);
    });

    test('zoomAt keeps the focal page point fixed', () {
      final vp = CanvasViewport();
      vp.zoomAt(2.0, 100, 100);
      expect(vp.scale, 2.0);
      // page point under (100,100) at scale 1 was (100,100);
      // at scale 2 it must still map to screen (100,100)
      final px = (100 - vp.offsetX) / vp.scale;
      final py = (100 - vp.offsetY) / vp.scale;
      expect(px, 100);
      expect(py, 100);
    });

    test('zoomAt clamps to the scale range', () {
      final vp = CanvasViewport();
      vp.zoomAt(1000, 0, 0);
      expect(vp.scale, CanvasViewport.maxScale);
      vp.zoomAt(0.000001, 0, 0);
      expect(vp.scale, CanvasViewport.minScale);
    });

    test('rotateBy accumulates', () {
      final vp = CanvasViewport();
      vp.rotateBy(0.5);
      vp.rotateBy(-0.2);
      expect(vp.rotation, closeTo(0.3, 1e-12));
    });

    test('pan clamps so the page keeps a visible band in the canvas', () {
      final vp = CanvasViewport();
      vp.setBounds(800, 600, 1600, 2200);
      // page larger than the viewport: panning hard up/left stops at
      // keep-scaled, leaving a keepVisible band of the page on canvas
      vp.panBy(-100000, -100000);
      expect(vp.offsetX, closeTo(CanvasViewport.keepVisible - 1600, 1e-9));
      expect(vp.offsetY, closeTo(CanvasViewport.keepVisible - 2200, 1e-9));
      expect(vp.offsetX + 1600,
          closeTo(CanvasViewport.keepVisible, 1e-9),
          reason: 'a band of the page stays on canvas');
      // panning hard down/right stops at view-keep
      vp.panBy(100000, 100000);
      expect(vp.offsetX, closeTo(800 - CanvasViewport.keepVisible, 1e-9));
      expect(vp.offsetY, closeTo(600 - CanvasViewport.keepVisible, 1e-9));
    });

    test('clamping is inert until bounds are set', () {
      final vp = CanvasViewport();
      vp.panBy(-100000, 0);
      expect(vp.offsetX, -100000, reason: 'no bounds = free pan (legacy)');
    });

    test('fit is width-bound, top-aligned and resets rotation', () {
      final vp = CanvasViewport()..rotation = 1.0;
      vp.fit(1600, 2200, 820, 2400); // width-bound: (820-40)/1600 wins
      expect(vp.rotation, 0);
      // width-bound: (820-40)/1600 = 0.4875
      expect(vp.scale, closeTo(0.4875, 1e-9));
      expect(vp.offsetX, closeTo((820 - 1600 * vp.scale) / 2, 1e-9));
      // DESIGN §6.29: top-aligned default, not centered
      expect(vp.offsetY, closeTo(20, 1e-9));
    });

    test('screenToPage inverts pageToScreen with rotation', () {
      final vp = CanvasViewport(
        offsetX: 37,
        offsetY: -12,
        scale: 1.7,
        rotation: 0.6,
      );
      const p = Offset(123, 456);
      final back = vp.screenToPage(vp.pageToScreen(p));
      expect(back.dx, closeTo(p.dx, 1e-9));
      expect(back.dy, closeTo(p.dy, 1e-9));
    });

    test('zoomAt pins the focal point when rotated', () {
      final vp = CanvasViewport(
        offsetX: 30,
        offsetY: 40,
        scale: 1.7,
        rotation: 0.6,
      );
      const focal = Offset(210, 180);
      final before = vp.screenToPage(focal);
      vp.zoomAt(2.0, focal.dx, focal.dy);
      final after = vp.screenToPage(focal);
      expect(after.dx, closeTo(before.dx, 1e-9));
      expect(after.dy, closeTo(before.dy, 1e-9));
      expect(vp.scale, closeTo(3.4, 1e-9));
    });

    test('rotateAt pins the focal point instead of page (0,0)', () {
      final vp = CanvasViewport(
        offsetX: 30,
        offsetY: 40,
        scale: 1.7,
        rotation: 0.6,
      );
      const focal = Offset(210, 180);
      final before = vp.screenToPage(focal);
      vp.rotateAt(0.9, focal.dx, focal.dy);
      final after = vp.screenToPage(focal);
      expect(after.dx, closeTo(before.dx, 1e-9));
      expect(after.dy, closeTo(before.dy, 1e-9));
    });

    test('fit clamps tiny constraints instead of going negative', () {
      final vp = CanvasViewport();
      vp.fit(1600, 2200, 10, 10);
      expect(vp.scale, greaterThanOrEqualTo(CanvasViewport.minScale));
      expect(vp.scale.isFinite, isTrue);
    });
  });
}