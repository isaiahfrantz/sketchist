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

    test('fit centers the sheet and resets rotation', () {
      final vp = CanvasViewport()..rotation = 1.0;
      vp.fit(1600, 2200, 820, 2400); // width-bound: (820-40)/1600 wins
      expect(vp.rotation, 0);
      // width-bound: (820-40)/1600 = 0.4875 < (900-40)/2200
      expect(vp.scale, closeTo(0.4875, 1e-9));
      expect(vp.offsetX, closeTo((820 - 1600 * vp.scale) / 2, 1e-9));
      expect(vp.offsetY, closeTo((2400 - 2200 * vp.scale) / 2, 1e-9));
    });
  });
}