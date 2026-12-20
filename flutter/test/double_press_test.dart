import 'package:flutter_test/flutter_test.dart';

import 'package:sketchist/double_press.dart';

void main() {
  const p0 = Offset(100, 100);
  const near = Offset(120, 115); // ~25 px from p0 (within 40)
  const far = Offset(180, 160); // ~94 px from p0

  DoublePressTracker tracker() =>
      DoublePressTracker(window: const Duration(milliseconds: 300));

  void tap(DoublePressTracker t, Offset pos, int startMs) {
    t.noteDown(1, pos, Duration(milliseconds: startMs), drawable: true);
    t.noteUp(1, pos, Duration(milliseconds: startMs + 40));
  }

  test('quick still tap followed by a close press is a double press', () {
    final t = tracker();
    tap(t, p0, 1000);
    expect(t.isDoublePress(const Duration(milliseconds: 1200), near), isTrue);
  });

  test('gap beyond the window is not a double press', () {
    final t = tracker();
    tap(t, p0, 1000);
    expect(t.isDoublePress(const Duration(milliseconds: 1500), p0), isFalse);
  });

  test('second press beyond the distance gate is not a double press', () {
    final t = tracker();
    tap(t, p0, 1000);
    expect(t.isDoublePress(const Duration(milliseconds: 1050), far), isFalse);
  });

  test('a drag (movement past the gate) never arms a candidate tap', () {
    final t = tracker();
    t.noteDown(1, p0, const Duration(milliseconds: 1000), drawable: true);
    t.noteUp(1, far, const Duration(milliseconds: 1040));
    expect(t.isDoublePress(const Duration(milliseconds: 1080), far), isFalse);
  });

  test('a long press never arms a candidate tap', () {
    final t = tracker();
    t.noteDown(1, p0, const Duration(milliseconds: 1000), drawable: true);
    t.noteUp(1, p0, const Duration(milliseconds: 1500));
    expect(t.isDoublePress(const Duration(milliseconds: 1520), p0), isFalse);
  });

  test('consume stops a third press from chaining', () {
    final t = tracker();
    tap(t, p0, 1000);
    expect(t.isDoublePress(const Duration(milliseconds: 1100), p0), isTrue);
    t.consume();
    expect(t.isDoublePress(const Duration(milliseconds: 1150), p0), isFalse);
  });

  test(
      'simultaneous pointer kills the candidate; new-pointer tap still counts',
      () {
    final t = tracker();
    tap(t, p0, 1000); // completed tap candidate stands
    // Second finger lands while the first is still held => not a double tap.
    t.noteDown(5, p0, const Duration(milliseconds: 1050), drawable: true);
    t.noteDown(6, p0, const Duration(milliseconds: 1080), drawable: true);
    expect(t.isDoublePress(const Duration(milliseconds: 1090), p0), isFalse);
    // Meanwhile: two taps by different pointer ids DO form a double press.
    final u = tracker();
    u.noteDown(7, p0, const Duration(milliseconds: 1000), drawable: true);
    u.noteUp(7, p0, const Duration(milliseconds: 1040));
    expect(u.isDoublePress(const Duration(milliseconds: 1200), near), isTrue);
  });

  test('non-drawable presses neither arm nor count', () {
    final t = tracker();
    t.noteDown(1, p0, const Duration(milliseconds: 1000), drawable: false);
    t.noteUp(1, p0, const Duration(milliseconds: 1040));
    expect(t.isDoublePress(const Duration(milliseconds: 1100), p0), isFalse);
  });

  test('window is live-adjustable (doubleTapMs accessibility slider)', () {
    final t = tracker();
    tap(t, p0, 1000);
    t.window = const Duration(milliseconds: 900);
    expect(t.isDoublePress(const Duration(milliseconds: 1800), p0), isTrue);
  });

  test('up of a CONSUMED press does not re-arm a candidate', () {
    // The live bug: the second press stays armed from its own noteDown when
    // consume() runs, so its noteUp registered a fresh tap candidate and
    // left armedTap stuck true forever — poisoning §6.39 baseline capture
    // for every later double press (marks survived cleanup).
    final t = tracker();
    tap(t, p0, 1000);
    t.noteDown(2, p0, const Duration(milliseconds: 1100), drawable: true);
    expect(t.isDoublePress(const Duration(milliseconds: 1100), p0), isTrue);
    t.consume();
    t.noteUp(2, p0, const Duration(milliseconds: 1140));
    expect(t.armedTap, isFalse,
        reason: 'a consumed double must leave NO armed candidate');
    // ...and the next double press recognises normally from scratch.
    tap(t, p0, 2000);
    t.noteDown(3, p0, const Duration(milliseconds: 2100), drawable: true);
    expect(t.isDoublePress(const Duration(milliseconds: 2100), p0), isTrue);
  });
}
