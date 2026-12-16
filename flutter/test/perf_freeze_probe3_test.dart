import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/bridge/frb_generated.dart';
import 'package:sketchist/bridge/lettering.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('probe: font enumeration cost', () async {
    await RustLib.init();
    final sw = Stopwatch()..start();
    final fonts = await letteringFonts();
    debugPrint('[probe] letteringFonts: ${sw.elapsedMilliseconds}ms (${fonts.length} fonts)');
  });
}
