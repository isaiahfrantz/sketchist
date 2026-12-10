import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gutterpen/bridge/cells.dart';
import 'package:gutterpen/cells.dart';

/// Canned backend: one rect template, flat polygon out of shapePolygon.
class FakeCellsBackend implements CellsBackend {
  @override
  Future<List<TemplateDto>> templates() async => const [
        TemplateDto(id: 'single', name: 'Single panel'),
      ];

  @override
  Future<List<CellShapeDto>> templateShapes(String id, double w, double h) async {
    if (id != 'single') return const [];
    return [
      CellShapeDto(
        kind: CellKindDto.rect,
        points: const [
          PtDto(x: 0, y: 0),
          PtDto(x: 4, y: 2),
        ],
      ),
    ];
  }

  @override
  Future<Float64List> shapePolygon(CellShapeDto shape) async =>
      Float64List.fromList([0, 0, 4, 0, 4, 2, 0, 2]);

  @override
  Future<CellBoxDto> shapeBounds(CellShapeDto shape) async =>
      CellBoxDto(x: 0, y: 0, w: 4, h: 2);

  @override
  Future<List<Float64List>> borderPolylines(
    CellShapeDto shape,
    CellBorderDto border,
    int seed,
  ) async =>
      [Float64List.fromList([0, 0, 4, 0, 4, 2, 0, 2])];

  @override
  Future<Float64List> offsetPolygon(Float64List flat, double d) async => flat;

  @override
  Future<Float64List> buildRepeat(RepeatSpecDto spec) async =>
      Float64List(0);

  @override
  Future<Uint8List> clipMask(CellShapeDto shape, int w, int h, double edgeTol) async =>
      Uint8List(w * h);
}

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

  group('CellEditController', () {
    test('panBy accumulates offsets', () {
      final c = CellEditController();
      c.panBy(3, -4);
      c.panBy(1, 2);
      expect(c.offsetX, 4);
      expect(c.offsetY, -2);
      expect(c.scale, 1);
    });

    test('scaleByAbout pins the focal point', () {
      final c = CellEditController()..panBy(10, 20)..scale = 2;
      const focal = Offset(100, 60);
      // content point under the focal before the zoom
      final p = Offset((focal.dx - c.offsetX) / c.scale, (focal.dy - c.offsetY) / c.scale);
      c.scaleByAbout(focal, 1.7);
      final screen = Offset(c.offsetX + p.dx * c.scale, c.offsetY + p.dy * c.scale);
      expect(screen.dx, closeTo(focal.dx, 1e-9));
      expect(screen.dy, closeTo(focal.dy, 1e-9));
      expect(c.scale, closeTo(3.4, 1e-9));
    });

    test('scale clamps at both ends', () {
      final c = CellEditController();
      c.scaleByAbout(Offset.zero, 100);
      expect(c.scale, CellEditController.maxScale);
      c.scaleByAbout(Offset.zero, 0.0001);
      expect(c.scale, CellEditController.minScale);
    });
  });

  group('CellEditView', () {
    const lines = [
      [Offset(0, 0), Offset(100, 0), Offset(100, 50)],
    ];

    testWidgets('pinch zooms the content under a fixed frame', (tester) async {
      const frame = [
        Offset(10, 10),
        Offset(110, 10),
        Offset(110, 60),
        Offset(10, 60),
      ];
      final ctrl = CellEditController();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CellEditView(
            polylines: lines,
            controller: ctrl,
            framePolygon: frame,
          ),
        ),
      );
      final before = (tester.widget<CustomPaint>(find.byType(CustomPaint)).painter!
          as CellEditPainter)
          .framePolygon;

      final g0 = await tester.startGesture(const Offset(300, 300));
      final g1 = await tester.startGesture(const Offset(400, 300));
      await tester.pump();
      await g0.moveTo(const Offset(250, 300));
      await g1.moveTo(const Offset(450, 300));
      await tester.pump();
      await g0.up();
      await g1.up();

      expect(ctrl.scale, greaterThan(1.5), reason: 'pinch apart must zoom in');
      final after = (tester.widget<CustomPaint>(find.byType(CustomPaint)).painter!
          as CellEditPainter)
          .framePolygon;
      expect(after, before, reason: 'the clip frame must not move with the view');
      expect(tester.takeException(), isNull);
    });

    testWidgets('Done button exits the edit mode', (tester) async {
      var exited = false;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CellEditView(polylines: lines, onExit: () => exited = true),
        ),
      );
      await tester.tap(find.text('Done'));
      expect(exited, isTrue);
      expect(tester.takeException(), isNull);
    });
  });

  group('cell flow (integration)', () {
    testWidgets('template -> polygon -> pane -> edit view', (tester) async {
      final backend = FakeCellsBackend();
      final shapes = await backend.templateShapes('single', 1600, 2200);
      expect(shapes, hasLength(1));
      final flat = await backend.shapePolygon(shapes.first);
      final polylines = [flatToPoints(flat)];
      expect(polylines.single, hasLength(4));

      await tester.pumpWidget(CellPane(polylines: polylines));
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CellEditView(polylines: polylines, onExit: () {}),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Done'), findsOneWidget);
    });
  });
}