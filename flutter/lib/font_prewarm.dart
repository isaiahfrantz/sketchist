import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;

import 'bridge/lettering.dart';

/// App-start font prewarm (freeze hunt, 2026-12-16): the FIRST transition
/// into text-entry mode paid a multi-second debug-mode frame — part of it was
/// Material's text-input machinery (prewarmed separately at editor boot), but
/// the font list enumeration and the first shaping of every family (the
/// in-font samples the font dropdown renders) were still cold when the first
/// text field opened. This drains both during idle frames right after launch:
/// the family list is enumerated once up front (and cached for reuse — the
/// editor no longer re-enumerates on every page open), and each family gets a
/// throwaway layout+paint in small per-frame batches so no single frame goes
/// long. Honest caveat: glyph shaping must run on the UI engine thread (a
/// Dart isolate can't touch TextPainter), so "own thread" becomes
/// "spread across idle frames at startup" — which is what removes the stall.
class TextFontPrewarm {
  /// The enumerated font list, cached for the whole session (null until the
  /// enumeration succeeds — tests without the native lib leave it null and
  /// keep their injected backends).
  static List<LetterFontDto>? cached;

  static final List<String> _queue = <String>[];
  static bool _running = false;

  /// Families shaped per frame — small enough that the drain never competes
  /// with the user's first interactions, large enough to finish quickly.
  static const int _perFrame = 6;

  static Future<void> start() async {
    if (_running) return;
    _running = true;
    List<LetterFontDto> fonts;
    try {
      fonts = await letteringFonts();
    } catch (_) {
      // Native lib absent (widget tests / bare containers): nothing to warm.
      _running = false;
      return;
    }
    cached ??= fonts;
    _queue
      ..clear()
      ..addAll(<String>{for (final f in fonts) f.family});
    SchedulerBinding.instance.addPostFrameCallback((_) => _drain());
  }

  static void _drain() {
    var shaped = 0;
    while (_queue.isNotEmpty && shaped < _perFrame) {
      final family = _queue.removeAt(0);
      try {
        // Layout forces font load + glyph shaping; painting rasterizes. Both
        // results are thrown away — the point is that they're NOT cold later.
        final tp = TextPainter(
          text: TextSpan(
            text: 'Handgloves 0123',
            style: TextStyle(fontFamily: family),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final rec = ui.PictureRecorder();
        tp.paint(Canvas(rec), Offset.zero);
        rec.endRecording().dispose();
      } catch (_) {}
      shaped++;
    }
    if (_queue.isNotEmpty) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _drain());
    }
  }
}
