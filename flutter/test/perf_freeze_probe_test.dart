import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/bridge/frb_generated.dart';
import 'package:sketchist/bridge/stroke.dart';
import 'package:sketchist/raster.dart';

/// Freeze probe (GNOME ANR hunt): drives the real `libsketchist_ffi` through
/// realistic editor workloads on a FULL page surface (1600×2200) and reports
/// how long each UI-isolate-blocking FFI call took. Run with:
///   cd flutter && flutter test test/perf_freeze_probe_test.dart
/// (needs `just ffi-lib` first). Any single call in the seconds range is the
/// freeze; the traceFfi logs in raster.dart print the same numbers live in
/// `just dev`.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('probe: dense continuous strokes on a full-size page', () async {
    await RustLib.init();
    const backend = FfiRasterBackend();

    // Real page size (1600x2200 is the hardcoded editor page).
    final surface = await backend.openSurface(1600, 2200);
    expect(surface, greaterThan(0));

    var worstFeed = 0;
    var totalFeeds = 0;
    final c = StrokeController(backend: backend, surface: surface);

    // Simulate sustained pen drawing: 40 strokes x 60 samples (~0.5s of
    // motion each), like scribbling across the page.
    for (var stroke = 0; stroke < 40; stroke++) {
      await c.begin('core.pen');
      final baseX = 80.0 + (stroke % 8) * 160;
      final baseY = 100.0 + (stroke ~/ 8) * 380;
      for (var i = 0; i < 60; i++) {
        final sw = Stopwatch()..start();
        await c.feed([
          SampleDto(
            x: baseX + i * 20.0,
            y: baseY + (i.isEven ? 30.0 : -30.0),
            t: i * 8,
            pressure: 1.0,
            pointerKind: PointerKindDto.pen,
            buttons: 1,
            tiltX: 0,
            tiltY: 0,
          ),
        ]);
        sw.stop();
        totalFeeds++;
        if (sw.elapsedMilliseconds > worstFeed) {
          worstFeed = sw.elapsedMilliseconds;
          debugPrint('[probe] slowest strokePush so far: ${worstFeed}ms '
              '(stroke $stroke sample $i)');
        }
      }
      await c.end();
    }
    debugPrint('[probe] $totalFeeds feeds, worst single feed: ${worstFeed}ms');

    // A big flood fill on the inked page (another known heavy path).
    final sw = Stopwatch()..start();
    final dirty = await backend.floodFill(FloodFillDto(
      surface: surface,
      x: 800,
      y: 1100,
      r: 30,
      g: 90,
      b: 200,
      tolerance: 32,
      contiguous: true,
    ));
    sw.stop();
    debugPrint('[probe] floodFill over the inked page: ${sw.elapsedMilliseconds}ms '
        '(${dirty.length} dirty tiles)');

    await backend.closeSurface(surface);
    // Informational: shared CI runners are noisy; the number itself is the
    // signal (a multi-second single feed would BE the ANR).
    expect(worstFeed, lessThan(1000),
        reason: 'no single stroke push should block the UI thread for a '
            'full second');
  });
}
