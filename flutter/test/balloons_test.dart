import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/balloons.dart';
import 'package:sketchist/viewport.dart';

void main() {
  group('balloon geometry helpers', () {
    final b = BalloonSpec(
      id: 'b1',
      type: BalloonType.speech,
      x: 100,
      y: 200,
      w: 400,
      h: 300,
      tailX: 300,
      tailY: 700,
    );

    test('corner handles are the four box corners', () {
      expect(balloonCornerHandles(b), <Offset>[
        const Offset(100, 200),
        const Offset(500, 200),
        const Offset(500, 500),
        const Offset(100, 500),
      ]);
    });

    test('corner hit finds the nearest corner within radius', () {
      expect(balloonCornerHit(const Offset(102, 202), b, 10), 0);
      expect(balloonCornerHit(const Offset(498, 502), b, 10), 2);
      expect(balloonCornerHit(const Offset(300, 350), b, 10), isNull);
    });

    test('balloonResize pins the opposite corner', () {
      final fixed = const Offset(100, 200); // TL stays
      final next = balloonResize(b, 2, fixed, const Offset(700, 600));
      expect(next.x, 100);
      expect(next.y, 200);
      expect(next.w, 600);
      expect(next.h, 400);
    });

    test('balloonResize clamps at the pinned corner (no mirroring)', () {
      final fixed = const Offset(500, 500); // BR stays
      final next = balloonResize(b, 0, fixed, const Offset(600, 600));
      expect(next.x, 500);
      expect(next.y, 500);
      expect(next.w, 8);
      expect(next.h, 8);
    });

    test('tailWidth round-trips through JSON', () {
      final wide = b.copyWith(tailWidth: 96);
      final back = BalloonSpec.tryParse(wide.toJson())!;
      expect(back.tailWidth, 96);
    });

    test('tailWidth defaults to 44 when absent', () {
      final back = BalloonSpec.tryParse(
          '{"id":"x","kind":"balloon","x":0,"y":0,"w":10,"h":10}')!;
      expect(back.tailWidth, 44);
    });

    test('painter avoids repaint for identical balloon content', () {
      final vp = CanvasViewport();
      final painter = BalloonsPainter(balloons: [b], vp: vp);
      final identical = BalloonsPainter(balloons: [b], vp: vp);
      expect(painter.shouldRepaint(identical), isFalse);
      final changed = BalloonsPainter(
        balloons: [b.copyWith(x: b.x + 1)],
        vp: vp,
      );
      expect(painter.shouldRepaint(changed), isTrue);
      vp.dispose();
    });

    test('onTop + border round-trip', () {
      final b2 =
          b.copyWith(onTop: false, borderHex: '#FF0000', borderWidth: 6);
      final back = BalloonSpec.tryParse(b2.toJson())!;
      expect(back.onTop, isFalse);
      expect(back.borderHex, '#FF0000');
      expect(back.borderWidth, 6);
    });
  });
}