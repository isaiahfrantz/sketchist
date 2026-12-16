import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/text_fields.dart';
import 'package:sketchist/viewport.dart';

void main() {
  group('text field model', () {
    final t = TextFieldSpec(
      id: 't1',
      x: 50,
      y: 60,
      w: 200,
      h: 80,
      content: 'HI',
      fontFamily: 'Bangers',
      fontSize: 24,
      align: TextFieldAlign.right,
      colorHex: '#FF0000',
      borderHex: '#00FF00',
      borderWidth: 3,
      parent: 'b1',
    );

    test('json round-trips every field', () {
      final back = TextFieldSpec.tryParse(t.toJson())!;
      expect(back.id, 't1');
      expect(back.x, 50);
      expect(back.y, 60);
      expect(back.w, 200);
      expect(back.h, 80);
      expect(back.content, 'HI');
      expect(back.fontFamily, 'Bangers');
      expect(back.fontSize, 24);
      expect(back.align, TextFieldAlign.right);
      expect(back.colorHex, '#FF0000');
      expect(back.borderHex, '#00FF00');
      expect(back.borderWidth, 3);
      expect(back.parent, 'b1');
    });

    test('tryParse rejects non-text kinds and bad geometry', () {
      expect(TextFieldSpec.tryParse('{"kind":"balloon","id":"x"}'), isNull);
      expect(
          TextFieldSpec.tryParse(
              '{"kind":"text","id":"x","x":0,"y":0,"w":0,"h":0}'),
          isNull);
    });

    test('defaults apply when fields absent', () {
      final back = TextFieldSpec.tryParse(
          '{"id":"x","kind":"text","x":0,"y":0,"w":10,"h":10}')!;
      expect(back.fontFamily, 'Comic Neue');
      expect(back.fontSize, 32);
      expect(back.align, TextFieldAlign.center);
      expect(back.parent, isNull);
    });

    test('corner handles + hit + body hit', () {
      expect(textFieldCornerHandles(t), <Offset>[
        const Offset(50, 60),
        const Offset(250, 60),
        const Offset(250, 140),
        const Offset(50, 140),
      ]);
      expect(textFieldCornerHit(const Offset(52, 62), t, 10), 0);
      expect(textFieldCornerHit(const Offset(150, 100), t, 10), isNull);
      expect(textFieldBodyHit(const Offset(100, 100), t), isTrue);
      expect(textFieldBodyHit(const Offset(400, 400), t), isFalse);
    });

    test('textFieldResize pins the opposite corner', () {
      final next =
          textFieldResize(t, 2, const Offset(50, 60), const Offset(300, 200));
      expect(next.x, 50);
      expect(next.y, 60);
      expect(next.w, 250);
      expect(next.h, 140);
    });

    test('onTop + gutter round-trip', () {
      final t2 = const TextFieldSpec(id: 'x', x: 0, y: 0, w: 10, h: 10)
          .copyWith(onTop: false, gutterEnabled: true, gutterWidth: 6);
      final back = TextFieldSpec.tryParse(t2.toJson())!;
      expect(back.onTop, isFalse);
      expect(back.gutterEnabled, isTrue);
      expect(back.gutterWidth, 6);
    });
  });

  group('fitTextFieldToContent', () {
    setUpAll(TestWidgetsFlutterBinding.ensureInitialized);

    test('empty content never shrinks', () {
      final t = const TextFieldSpec(id: 'f', x: 0, y: 0, w: 40, h: 20)
          .copyWith(content: '', fontSize: 32);
      final res = fitTextFieldToContent(t);
      expect(res.full, isFalse);
      expect(res.field.fontSize, 32);
    });

    test('content that fits is left untouched', () {
      final t = const TextFieldSpec(id: 'f', x: 0, y: 0, w: 400, h: 200)
          .copyWith(content: 'Hi', fontSize: 32);
      final res = fitTextFieldToContent(t);
      expect(res.full, isFalse);
      expect(res.field.fontSize, 32, reason: 'shrink-only: never grown');
    });

    test('overflowing content shrinks the font, box unchanged', () {
      final t = const TextFieldSpec(id: 'f', x: 0, y: 0, w: 300, h: 40)
          .copyWith(
              content: List.filled(10, 'word ').join(), fontSize: 48);
      final res = fitTextFieldToContent(t);
      expect(res.full, isFalse, reason: 'a fitting size exists at this box');
      expect(res.field.fontSize, lessThan(48));
      expect(res.field.w, 300, reason: 'the field keeps its size');
      expect(res.field.h, 40);
    });

    test('a hopeless box pins the minimum font and reports full', () {
      final t = const TextFieldSpec(id: 'f', x: 0, y: 0, w: 12, h: 12)
          .copyWith(
              content: List.filled(40, 'word ').join(), fontSize: 48);
      final res = fitTextFieldToContent(t);
      expect(res.full, isTrue);
      expect(res.field.fontSize, kTextFieldMinFontSize);
    });

    test('fitting is monotone: the refit result fits by construction', () {
      final t = const TextFieldSpec(id: 'f', x: 0, y: 0, w: 300, h: 40)
          .copyWith(
              content: List.filled(8, 'some words here ').join(), fontSize: 48);
      final res = fitTextFieldToContent(t);
      if (!res.full) {
        expect(textFieldContentFitsAt(res.field, res.field.fontSize), isTrue);
      }
    });
  });

  group('paintTextFieldBody alignment (Flutter 3.50 layout quirk)', () {
    setUpAll(TestWidgetsFlutterBinding.ensureInitialized);

    Future<double> inkCenterX(TextFieldSpec t, int w, int h) async {
      final rec = ui.PictureRecorder();
      paintTextFieldBody(ui.Canvas(rec), t, vp: CanvasViewport());
      final img = await rec.endRecording().toImage(w, h);
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final b = data!.buffer.asUint8List();
      var minX = 1 << 30, maxX = -1;
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          if (b[(y * w + x) * 4 + 3] > 128) {
            if (x < minX) minX = x;
            if (x > maxX) maxX = x;
          }
        }
      }
      img.dispose();
      return (minX + maxX) / 2;
    }

    test('center and right align within the field, not to its left edge',
        () async {
      const spec = TextFieldSpec(
          id: 't', x: 50, y: 20, w: 300, h: 60, content: 'HI', borderWidth: 0);
      const w = 400, h = 120;
      final left = await inkCenterX(spec.copyWith(align: TextFieldAlign.left), w, h);
      final center = await inkCenterX(spec.copyWith(align: TextFieldAlign.center), w, h);
      final right = await inkCenterX(spec.copyWith(align: TextFieldAlign.right), w, h);
      // Field spans x=50..350, inner width 292 starting at x+4.
      expect(center, closeTo(50 + 4 + 292 / 2, 2));
      expect(right, greaterThan(center + 100));
      expect(left, lessThan(center - 100));
    });
  });
}
