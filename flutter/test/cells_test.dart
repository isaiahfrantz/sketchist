import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gutterpen/cells.dart';

void main() {
  group('flatToPoints', () {
    test('pairs consecutive values into offsets', () {
      final pts = flatToPoints(Float64List.fromList([0, 0, 4, 0, 4, 2, 0, 2]));
      expect(pts, [Offset.zero, const Offset(4, 0), const Offset(4, 2), const Offset(0, 2)]);
    });

    test('drops a trailing odd coordinate', () {
      expect(flatToPoints(Float64List.fromList([1, 2, 3])), [const Offset(1, 2)]);
      expect(flatToPoints(Float64List(0)), isEmpty);
    });
  });

  group('CellPane', () {
    testWidgets('paints border polylines without exceptions', (tester) async {
      final polylines = [
        flatToPoints(Float64List.fromList([0, 0, 100, 0, 100, 50, 0, 50])),
      ];
      await tester.pumpWidget(
        Center(child: CellPane(polylines: polylines, strokeWidth: 6)),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(CustomPaint), findsOneWidget);
    });

    testWidgets('draws the fixed-frame clip outline in edit mode',
        (tester) async {
      await tester.pumpWidget(
        CellPane(
          polylines: const [
            [Offset(10, 10), Offset(90, 10), Offset(90, 90)],
          ],
          clipOutline: const Rect.fromLTWH(0, 0, 120, 120),
        ),
      );
      expect(tester.takeException(), isNull);
      final painter = tester.widget<CustomPaint>(find.byType(CustomPaint)).painter;
      expect(painter, isA<CellOutlinePainter>());
      expect((painter as CellOutlinePainter).clipOutline, const Rect.fromLTWH(0, 0, 120, 120));
    });

    testWidgets('repaints when polylines change', (tester) async {
      Widget build(List<List<Offset>> lines) =>
          CellPane(polylines: lines);
      await tester.pumpWidget(build(const []));
      await tester.pumpWidget(build(const [
        [Offset(0, 0), Offset(8, 8)],
      ]));
      expect(tester.takeException(), isNull);
    });
  });
}