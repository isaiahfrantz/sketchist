import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/text_fields.dart';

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
}