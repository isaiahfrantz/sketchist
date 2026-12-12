import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/bridge/selection.dart';
import 'package:sketchist/selection.dart';

void main() {
  group('maskEdgeOffsets', () {
    test('decodes packed (x<<16)|y boundary pixels', () {
      final mask = SelMaskDto(
        ox: 0,
        oy: 0,
        w: 4,
        h: 4,
        data: Uint8List.fromList(List.filled(16, 1)),
        edge: Uint32List.fromList([(3 << 16) | 5, (12 << 16) | 200]),
      );
      expect(maskEdgeOffsets(mask), [const Offset(3, 5), const Offset(12, 200)]);
    });

    test('empty edge buffer decodes to nothing', () {
      final mask = SelMaskDto(ox: 0, oy: 0, w: 0, h: 0, data: Uint8List(0), edge: Uint32List(0));
      expect(maskEdgeOffsets(mask), isEmpty);
    });
  });

  group('AntsPainter', () {
    testWidgets('paints boundary dashes without exceptions', (tester) async {
      final edges = maskEdgeOffsets(SelMaskDto(
        ox: 0,
        oy: 0,
        w: 2,
        h: 2,
        data: Uint8List.fromList(List.filled(4, 1)),
        edge: Uint32List.fromList([0, 1, 1, 0, 1, 1]),
      ));
      await tester.pumpWidget(
        Center(
          child: CustomPaint(
            size: const Size(64, 64),
            painter: AntsPainter(edges: edges, phase: 0),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(CustomPaint), findsOneWidget);
    });
  });
}