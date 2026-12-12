import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/bridge/frb_generated.dart';
import 'package:sketchist/bridge/selection.dart';
import 'package:sketchist/bridge/stroke.dart';
import 'package:sketchist/raster.dart';

/// CORR-NEW-04.3: a NON-mocked round trip through the real `libsketchist_ffi`.
/// Build the host lib first (`just ffi-lib`); `just flutter-test` does it
/// automatically. The io directory comes from `frb_generated.dart` and points
/// at `../rust/target/release/` (cargo workspace output).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('real libsketchist_ffi stroke + flood round trip', () async {
    await RustLib.init();
    const backend = FfiRasterBackend();

    final surface = await backend.openSurface(256, 256);
    expect(surface, greaterThan(0), reason: 'a sane surface must open');
    expect(await backend.openSurface(0, 100), 0, reason: 'zero size is refused');

    final c = StrokeController(backend: backend, surface: surface);
    await c.begin('core.pen');
    expect(c.cache, isNotNull, reason: 'a painting tool opens a session');
    await c.feed(const [
      SampleDto(x: 40, y: 40, t: 0, pressure: 1.0, pointerKind: PointerKindDto.pen, buttons: 0, tiltX: 0, tiltY: 0),
      SampleDto(x: 60, y: 40, t: 8, pressure: 1.0, pointerKind: PointerKindDto.pen, buttons: 0, tiltX: 0, tiltY: 0),
    ]);
    final px = await pagePixel(page: surface, x: 50, y: 40);
    expect(px, isNotNull);
    expect(px![3], greaterThan(0), reason: 'the stroke leaves ink');

    // CORR-NEW-05.2: non-painting tools return the 0 sentinel
    expect(await backend.beginStroke(surface, 'core.fill'), 0);

    // flood fill through the real endpoint
    final dirty = await backend.floodFill(FloodFillDto(
      surface: surface,
      x: 200,
      y: 200,
      r: 9,
      g: 9,
      b: 9,
      tolerance: null,
      contiguous: null,
    ));
    expect(dirty, isNotEmpty, reason: 'flood fill dirties tiles');
    final filled = await pagePixel(page: surface, x: 200, y: 200);
    expect(filled, isNotNull);
    expect(filled![0], 9);

    expect(await backend.endStroke(c.session), isTrue);
    expect(await backend.closeSurface(surface), isTrue);
  });
}