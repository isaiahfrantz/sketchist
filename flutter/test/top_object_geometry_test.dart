import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/balloons.dart';
import 'package:sketchist/text_fields.dart';

/// Geometry contract tests for the top-object hover/tail hit regions and the
/// ellipse containment rule for balloon child text fields.

BalloonSpec speechBalloon() => const BalloonSpec(
      id: 'b1',
      type: BalloonType.speech,
      x: 0,
      y: 0,
      w: 100,
      h: 60,
      tailX: 50,
      tailY: 150,
    );

BalloonSpec thoughtBalloon() => const BalloonSpec(
      id: 'b2',
      type: BalloonType.thought,
      x: 0,
      y: 0,
      w: 100,
      h: 60,
      tailX: 50,
      tailY: 150,
    );

TextFieldSpec fieldAt(double cx, double cy, {double w = 40, double h = 20}) =>
    TextFieldSpec(
      id: 't1',
      x: cx - w / 2,
      y: cy - h / 2,
      w: w,
      h: h,
      parent: 'b1',
    );

/// All four corners of [t] satisfy the ellipse equation within tolerance.
bool fullyInside(TextFieldSpec t, Offset center, double rx, double ry) {
  for (final dx in [-t.w / 2, t.w / 2]) {
    for (final dy in [-t.h / 2, t.h / 2]) {
      final ux = (t.center.dx + dx - center.dx) / rx;
      final uy = (t.center.dy + dy - center.dy) / ry;
      if (ux * ux + uy * uy > 1 + 1e-9) return false;
    }
  }
  return true;
}

void main() {
  group('balloonTailHit', () {
    test('speech tail triangle hits between body edge and anchor', () {
      final b = speechBalloon();
      // Midway down the taper, on the axis toward the anchor.
      expect(balloonTailHit(const Offset(50, 100), b), isTrue);
      // Between the tail base (y~55.6 on the ellipse edge) and the apex.
      expect(balloonTailHit(const Offset(50, 70), b), isTrue);
    });

    test('speech far-away and opposite-side points miss', () {
      final b = speechBalloon();
      expect(balloonTailHit(const Offset(300, 300), b), isFalse);
      // Above the balloon: the tail only extends toward its anchor.
      expect(balloonTailHit(const Offset(50, -50), b), isFalse);
      // Body centre is not part of the tapered triangle.
      expect(balloonTailHit(const Offset(50, 30), b), isFalse);
    });

    test('thought trail bubbles hit along the trail', () {
      final b = thoughtBalloon();
      // Trail placement mirrors _paintThought: cloud edge -> anchor lerp.
      expect(balloonTailHit(const Offset(50, 90.5), b), isTrue);
      expect(balloonTailHit(const Offset(50, 140), b), isTrue,
          reason: 'near the anchor end of the trail');
      expect(balloonTailHit(const Offset(300, 300), b), isFalse);
      expect(balloonTailHit(const Offset(-80, -80), b), isFalse);
    });
  });

  group('balloonHoverHit', () {
    test('body, handles and anchor are all within the hover region', () {
      final b = speechBalloon();
      const pad = 10.0;
      expect(balloonHoverHit(const Offset(50, 30), b, pad), isTrue,
          reason: 'core body');
      // Just outside the ellipse but within the padded region.
      expect(balloonHoverHit(const Offset(50, 30 + 34), b, pad), isTrue);
      // Corner handles (grown by pad).
      expect(balloonHoverHit(const Offset(4, 4), b, pad), isTrue);
      expect(balloonHoverHit(const Offset(96, 56), b, pad), isTrue);
      // Tail anchor handle.
      expect(balloonHoverHit(const Offset(50, 150), b, pad), isTrue);
      expect(balloonHoverHit(const Offset(50, 150 + 18), b, pad), isTrue);
    });

    test('points past every handle miss', () {
      final b = speechBalloon();
      const pad = 10.0;
      expect(balloonHoverHit(const Offset(50, 300), b, pad), isFalse);
      expect(balloonHoverHit(const Offset(-100, -100), b, pad), isFalse);
      expect(balloonHoverHit(const Offset(250, 30), b, pad), isFalse);
    });
  });

  group('containTextFieldInEllipse', () {
    const center = Offset(50, 30);
    const rx = 46.0; // 100/2 - 4 margin
    const ry = 26.0; // 60/2 - 4 margin

    test('a field already inside is returned unchanged', () {
      final t = fieldAt(50, 30);
      final out = containTextFieldInEllipse(t, center, rx, ry);
      expect(out.x, t.x);
      expect(out.y, t.y);
      expect(out.w, t.w);
      expect(out.h, t.h);
      expect(fullyInside(out, center, rx, ry), isTrue);
    });

    test('an off-centre field poking out of the ellipse is pulled inside',
        () {
      // Centre it where a corner would exit the ellipse, keep its size.
      final t = fieldAt(70, 42);
      final out = containTextFieldInEllipse(t, center, rx, ry);
      expect(fullyInside(out, center, rx, ry), isTrue,
          reason: 'all corners inside the ellipse after containment');
      expect(out.w, closeTo(t.w, 1e-6),
          reason: 'size preserved when it can fit somewhere');
      expect(out.h, closeTo(t.h, 1e-6));
    });

    test('an oversized field shrinks until it fits', () {
      final t = fieldAt(50, 30, w: 400, h: 200);
      final out = containTextFieldInEllipse(t, center, rx, ry);
      expect(fullyInside(out, center, rx, ry), isTrue);
      expect(out.w, lessThan(t.w));
      expect(out.h, lessThan(t.h));
    });

    test('degenerate ellipse radii leave the field untouched', () {
      final t = fieldAt(50, 30);
      final out = containTextFieldInEllipse(t, center, 0, 10);
      expect(out.x, t.x);
      expect(out.y, t.y);
    });
  });
}