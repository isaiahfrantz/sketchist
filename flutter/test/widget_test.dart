import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/lab.dart';
import 'package:sketchist/main.dart';

/// Widget tests run without the native library, so the stats source is fake.
class _FakeBackend implements StatsBackend {
  int ticks = 0;

  @override
  Future<LabStats> tick(double nowMs, double? gapMs) async {
    ticks++;
    return LabStats(hz: 42, p50: 8, p95: 16, count: BigInt.from(ticks));
  }

  @override
  Future<void> reset() async {
    ticks = 0;
  }
}

void main() {
  testWidgets('canvas paints the sheet and survives pan + scale gestures',
      (tester) async {
    final fake = _FakeBackend();
    await tester.pumpWidget(SketchistApp(stats: fake));
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('sheet')), findsOneWidget);
    // pan + pinch-zoom + rotate via the single scale recognizer
    final gesture = await tester.startGesture(const Offset(200, 200));
    final second = await tester.startGesture(const Offset(300, 300));
    await gesture.moveTo(const Offset(180, 180));
    await second.moveTo(const Offset(340, 340));
    await tester.pump();
    await gesture.up();
    await second.up();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('lab readout appears and updates from pointer samples',
      (tester) async {
    final fake = _FakeBackend();
    await tester.pumpWidget(SketchistApp(stats: fake));
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('lab-readout')), findsNothing);
    await tester.drag(find.byType(GestureDetector), const Offset(40, 20), warnIfMissed: false);
    await tester.pump();
    await tester.pump(); // let the fake backend future settle
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey<String>('lab-readout')), findsOneWidget);
    final text = tester.widget<Text>(find.byKey(const ValueKey<String>('lab-readout'))).data;
    expect(text, contains('lab hz 42'));
    expect(text, contains('p50 8.0ms'));
    expect(fake.ticks, greaterThan(1));
  });

  testWidgets('StartupErrorApp displays native init failure details',
      (tester) async {
    await tester.pumpWidget(
      StartupErrorApp(
        error: ArgumentError('Failed to load sketchist_ffi.framework'),
        stackTrace: StackTrace.fromString('#0 main (package:sketchist/main.dart:25)'),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('startup-error-title')),
      findsOneWidget,
    );
    expect(
      find.textContaining('Failed to load sketchist_ffi.framework'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}