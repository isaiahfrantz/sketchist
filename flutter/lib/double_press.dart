/// §6.39 double-press recognition for the canvas (DESIGN §6.39).
///
/// Object activation moved from single click to DOUBLE click/tap: a single
/// press with the Select tool draws selection boxes (even over objects) and
/// drawing tools keep their one-press behaviour, while a double press
/// activates an object (or returns to Select from empty space, req 4).
///
/// A press counts as a *tap candidate* when down→up travel stays within
/// [maxDistance] and duration within [window]. The NEXT press landing within
/// [maxDistance] and [window] of that tap is a double press. Times come from
/// `PointerEvent.timestamp` (monotonic within the session, deterministic under
/// fake-async widget tests — `DateTime.now()` is NOT used on purpose).
library;

import 'dart:ui' show Offset;

class DoublePressTracker {
  DoublePressTracker({
    required this.window,
    this.maxDistance = 40.0,
  });

  /// Max gap between first tap-up and second press-down, and max tap length.
  Duration window;

  /// Screen-pixel radius shared by the tap gate and the double gate.
  final double maxDistance;

  int? _armedPointer;
  Offset? _downPos;
  Duration? _downTime;
  Duration? _lastTapTime;
  Offset? _lastTapPos;

  /// A pointer went down on the canvas. Arming happens for every new press;
  /// a second simultaneous pointer (pan/pinch) invalidates the candidate.
  void noteDown(int pointer, Offset pos, Duration ts,
      {required bool drawable}) {
    if (_armedPointer != null && _armedPointer != pointer) invalidate();
    if (!drawable) {
      _armedPointer = null;
      _downPos = null;
      _downTime = null;
      return;
    }
    _armedPointer = pointer;
    _downPos = pos;
    _downTime = ts;
  }

  /// A pointer went up on the canvas. Completes the tap candidate: only a
  /// short, still press is remembered as a possible first tap.
  void noteUp(int pointer, Offset pos, Duration ts) {
    if (_armedPointer != pointer || _downPos == null || _downTime == null) {
      return;
    }
    final dp = _downPos!;
    final dt = _downTime!;
    _armedPointer = null;
    _downPos = null;
    _downTime = null;
    if ((pos - dp).distance <= maxDistance && ts - dt <= window) {
      _lastTapTime = ts;
      _lastTapPos = pos;
    } else {
      _lastTapTime = null;
      _lastTapPos = null;
    }
  }

  /// True while a completed tap candidate is remembered (the possible first
  /// half of a double press).
  bool get armedTap => _lastTapPos != null;

  /// True when a press down at [pos]/[ts] completes a double press against
  /// the remembered tap.
  bool isDoublePress(Duration ts, Offset pos) =>
      _lastTapTime != null &&
      _lastTapPos != null &&
      ts - _lastTapTime! <= window &&
      (pos - _lastTapPos!).distance <= maxDistance;

  /// The candidate was acted on (or deliberately dropped); a third press must
  /// not chain into another double. The consumed press is STILL armed from
  /// its own noteDown — if its noteUp were allowed to register, it would
  /// re-arm a fresh candidate and leave [armedTap] stuck true forever.
  /// That latch poisoned §6.39 mark attribution upstream (its baseline gate
  /// is `!armedTap`): every double press AFTER the first lost its baseline,
  /// cleanup never ran, and the first-tap dot stayed on the page (live
  /// report: clean only for the first double press of a fresh run).
  void consume() {
    _lastTapTime = null;
    _lastTapPos = null;
    _armedPointer = null;
    _downPos = null;
    _downTime = null;
  }

  void invalidate() {
    _armedPointer = null;
    _downPos = null;
    _downTime = null;
    _lastTapTime = null;
    _lastTapPos = null;
  }
}
