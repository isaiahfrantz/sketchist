import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/balloons.dart';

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

    test('balloonResize inverts gracefully (drag past fixed corner)', () {
      final fixed = const Offset(500, 500); // BR stays
      final next = balloonResize(b, 0, fixed, const Offset(200, 300));
      expect(next.x, 200);
      expect(next.y, 300);
      expect(next.w, 300);
      expect(next.h, 200);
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