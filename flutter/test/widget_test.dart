import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gutterpen/main.dart';

void main() {
  testWidgets('canvas paints the sheet and survives pan + scale gestures',
      (tester) async {
    await tester.pumpWidget(const GutterPenApp());
    await tester.pump();
    expect(find.byKey(const ValueKey<String>("sheet")), findsOneWidget);
    // pan
    await tester.drag(find.byType(GestureDetector), const Offset(30, 10));
    await tester.pump();
    // pinch-zoom + rotate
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
}