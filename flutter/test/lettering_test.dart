import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/bridge/lettering.dart';
import 'package:sketchist/lettering.dart';

/// Canned backend: deterministic lettering values without the native lib
/// (same pattern as `FakeCellsBackend`).
class FakeLetteringBackend implements LetteringBackend {
  final List<LetterPresetDto> presetList = const [
    LetterPresetDto(id: 'plain', name: 'Plain'),
    LetterPresetDto(id: 'inked', name: 'Inked'),
    LetterPresetDto(id: 'sfx', name: 'SFX'),
    LetterPresetDto(id: 'outline-only', name: 'Outline'),
  ];

  /// Persisted objects per (book, page) as JSON strings.
  final Map<String, List<String>> byPage = {};
  final List<String> added = [];
  final List<String> updated = [];
  final List<String> deleted = [];
  final List<(String, String, String, int)> moved = [];

  String key(String bookId, String pageId) => '$bookId/$pageId';

  @override
  Future<List<LetterPresetDto>> presets() async => presetList;

  @override
  Future<LetterStyleDto> applyPreset(String presetId, LetterStyleDto base) async {
    if (presetId == 'sfx') {
      return LetterStyleDto(
        content: base.content,
        fontFamily: base.fontFamily,
        fontSize: base.fontSize * 1.35,
        color: base.color,
        bold: true,
        allCaps: true,
        smallCaps: base.smallCaps,
        align: base.align,
        outline: const LetterRgb(r: 255, g: 255, b: 255),
        outlineWidth: 3,
        autoFit: base.autoFit,
      );
    }
    return base;
  }

  @override
  Future<double> measure({
    required String fontFamily,
    required double fontSize,
    required bool bold,
    required bool allCaps,
    required String text,
  }) async {
    final t = allCaps ? text.toUpperCase() : text;
    // ~0.55 em per char, bold a touch wider.
    return t.length * fontSize * (bold ? 0.6 : 0.55);
  }

  @override
  Future<List<String>> wrap({
    required String content,
    required double maxWidth,
    required String fontFamily,
    required double fontSize,
    required bool bold,
    required bool allCaps,
  }) async {
    final words = content.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final lines = <String>[];
    var cur = '';
    for (final w in words) {
      final cand = cur.isEmpty ? w : '$cur $w';
      final width = await measure(
        fontFamily: fontFamily,
        fontSize: fontSize,
        bold: bold,
        allCaps: allCaps,
        text: cand,
      );
      if (cur.isNotEmpty && width > maxWidth) {
        lines.add(cur);
        cur = w;
      } else {
        cur = cand;
      }
    }
    if (cur.isNotEmpty) lines.add(cur);
    return lines.isEmpty ? [''] : lines;
  }

  @override
  Future<double> fitFontSize({
    required LetterStyleDto style,
    required double maxWidth,
    required double maxHeight,
    required double minSize,
  }) async {
    var size = style.fontSize;
    while (size > minSize) {
      final lines = await wrap(
        content: style.content,
        maxWidth: maxWidth,
        fontFamily: style.fontFamily,
        fontSize: size,
        bold: style.bold,
        allCaps: style.allCaps,
      );
      final h = lines.length * size * 1.15;
      var fitsW = true;
      for (final l in lines) {
        if (l.isEmpty) continue;
        final w = await measure(
          fontFamily: style.fontFamily,
          fontSize: size,
          bold: style.bold,
          allCaps: style.allCaps,
          text: l,
        );
        if (w > maxWidth) {
          fitsW = false;
          break;
        }
      }
      if (h <= maxHeight && fitsW) return size;
      size -= 1;
    }
    return minSize;
  }

  @override
  Future<List<LetterPt>> balloonPolygon(LetterBalloonDto balloon) async {
    // Deterministic 4-point polygon approximation of the box.
    final cx = balloon.x + balloon.w / 2;
    final cy = balloon.y + balloon.h / 2;
    return [
      LetterPt(x: cx - balloon.w / 2, y: cy),
      LetterPt(x: cx, y: cy - balloon.h / 2),
      LetterPt(x: cx + balloon.w / 2, y: cy),
      LetterPt(x: cx, y: cy + balloon.h / 2),
    ];
  }

  @override
  Future<List<List<LetterPt>>> tailPolylines(LetterBalloonDto balloon) async {
    final t = balloon.tail;
    if (t == null) return const [];
    final cx = balloon.x + balloon.w / 2;
    final cy = balloon.y + balloon.h / 2;
    return [
      [
        LetterPt(x: cx, y: cy),
        LetterPt(x: t.anchor.x, y: t.anchor.y),
      ],
    ];
  }

  @override
  Future<bool> hitTest(double x, double y, LetterBalloonDto balloon) async {
    return x >= balloon.x &&
        x <= balloon.x + balloon.w &&
        y >= balloon.y &&
        y <= balloon.y + balloon.h;
  }

  @override
  Future<List<LetterFontDto>> fonts() async => const [
        LetterFontDto(family: 'Comic Neue', style: 'Regular', bundled: true),
        LetterFontDto(family: 'Bangers', style: 'Regular', bundled: true),
        LetterFontDto(family: 'DejaVu Sans', style: 'Book', bundled: false),
      ];

  @override
  Future<String> balloonJson(LetterBalloonDto balloon) async =>
      '{"id":"${balloon.id}","kind":"balloon","x":${balloon.x}}';

  @override
  Future<String> textJson(LetterTextDto text) async =>
      '{"id":"${text.id}","kind":"text","x":${text.x}}';

  @override
  Future<LetterBalloonDto?> balloonFromJson(String json) async {
    if (!json.contains('"kind":"balloon"')) return null;
    final id = RegExp('"id":"([^"]*)"').firstMatch(json)?.group(1) ?? '';
    final x =
        double.tryParse(RegExp('"x":([-0-9.]+)').firstMatch(json)?.group(1) ?? '') ?? 0;
    return LetterBalloonDto(
      id: id,
      shape: LetterBalloonShape.ellipse,
      x: x,
      y: 0,
      w: 100,
      h: 60,
      rotation: 0,
      fillMode: LetterFillMode.opaque,
      fillColor: const LetterRgb(r: 255, g: 255, b: 255),
      borderColor: const LetterRgb(r: 0, g: 0, b: 0),
      borderWidth: 4,
      tail: null,
      text: const LetterStyleDto(
        content: '',
        fontFamily: 'Comic Neue',
        fontSize: 42,
        color: LetterRgb(r: 0, g: 0, b: 0),
        bold: false,
        allCaps: true,
        smallCaps: false,
        align: LetterTextAlign.center,
        outlineWidth: 0,
        autoFit: true,
      ),
      containInCell: false,
    );
  }

  @override
  Future<LetterTextDto?> textFromJson(String json) async {
    if (!json.contains('"kind":"text"')) return null;
    final id = RegExp('"id":"([^"]*)"').firstMatch(json)?.group(1) ?? '';
    return LetterTextDto(
      id: id,
      x: 0,
      y: 0,
      w: 100,
      h: 40,
      rotation: 0,
      text: const LetterStyleDto(
        content: '',
        fontFamily: 'Comic Neue',
        fontSize: 42,
        color: LetterRgb(r: 0, g: 0, b: 0),
        bold: false,
        allCaps: true,
        smallCaps: false,
        align: LetterTextAlign.center,
        outlineWidth: 0,
        autoFit: true,
      ),
      containInCell: false,
      parent: null,
    );
  }

  @override
  Future<List<String>> objects(String bookId, String pageId) async =>
      List.of(byPage[key(bookId, pageId)] ?? const []);

  @override
  Future<String?> addObject(String bookId, String pageId, String json) async {
    added.add(json);
    byPage.putIfAbsent(key(bookId, pageId), () => []).add(json);
    return RegExp('"id":"([^"]*)"').firstMatch(json)?.group(1);
  }

  @override
  Future<bool> updateObject(String bookId, String pageId, String json) async {
    updated.add(json);
    final list = byPage[key(bookId, pageId)];
    if (list == null) return false;
    final id = RegExp('"id":"([^"]*)"').firstMatch(json)?.group(1);
    final idx = list.indexWhere((o) => o.contains('"id":"$id"'));
    if (idx < 0) return false;
    list[idx] = json;
    return true;
  }

  @override
  Future<bool> deleteObject(String bookId, String pageId, String objectId) async {
    deleted.add(objectId);
    final list = byPage[key(bookId, pageId)];
    if (list == null) return false;
    final before = list.length;
    list.removeWhere((o) => o.contains('"id":"$objectId"'));
    return list.length != before;
  }

  @override
  Future<bool> moveObject(String bookId, String pageId, String objectId, int index) async {
    moved.add((bookId, pageId, objectId, index));
    final list = byPage[key(bookId, pageId)];
    if (list == null) return false;
    final from = list.indexWhere((o) => o.contains('"id":"$objectId"'));
    if (from < 0) return false;
    final obj = list.removeAt(from);
    list.insert(index.clamp(0, list.length), obj);
    return true;
  }
}

void main() {
  group('FakeLetteringBackend', () {
    test('presets list the four comic faces', () async {
      final b = FakeLetteringBackend();
      final presets = await b.presets();
      expect(presets.length, 4);
      expect(presets.map((p) => p.id), containsAll(['plain', 'inked', 'sfx', 'outline-only']));
    });

    test('applyPreset sfx bolds and outlines', () async {
      final b = FakeLetteringBackend();
      const base = LetterStyleDto(
        content: 'pow',
        fontFamily: 'Comic Neue',
        fontSize: 40,
        color: LetterRgb(r: 0, g: 0, b: 0),
        bold: false,
        allCaps: true,
        smallCaps: false,
        align: LetterTextAlign.center,
        outlineWidth: 0,
        autoFit: true,
      );
      final sfx = await b.applyPreset('sfx', base);
      expect(sfx.bold, isTrue);
      expect(sfx.outline, isNotNull);
      expect(sfx.fontSize, greaterThan(base.fontSize));
      // unknown preset = no-op
      expect(await b.applyPreset('nope', base), base);
    });

    test('measure scales with size and chars', () async {
      final b = FakeLetteringBackend();
      final w1 = await b.measure(fontFamily: 'Comic Neue', fontSize: 40, bold: false, allCaps: false, text: 'ab');
      final w2 = await b.measure(fontFamily: 'Comic Neue', fontSize: 80, bold: false, allCaps: false, text: 'ab');
      expect(w2, greaterThan(w1));
      // allCaps transforms before measuring (same width for same length)
      final wCaps = await b.measure(fontFamily: 'Comic Neue', fontSize: 40, bold: false, allCaps: true, text: 'AB');
      expect(wCaps, w1);
    });

    test('wrap breaks long content into lines', () async {
      final b = FakeLetteringBackend();
      final lines = await b.wrap(
        content: 'the quick brown fox jumps over the lazy dog',
        maxWidth: 120,
        fontFamily: 'Comic Neue',
        fontSize: 40,
        bold: false,
        allCaps: false,
      );
      expect(lines.length, greaterThanOrEqualTo(2));
      // every line fits the width
      for (final l in lines) {
        final w = await b.measure(fontFamily: 'Comic Neue', fontSize: 40, bold: false, allCaps: false, text: l);
        expect(w, lessThanOrEqualTo(120));
      }
    });

    test('fitFontSize shrinks until the block fits', () async {
      final b = FakeLetteringBackend();
      const style = LetterStyleDto(
        content: 'a very long piece of lettering that will never fit',
        fontFamily: 'Comic Neue',
        fontSize: 60,
        color: LetterRgb(r: 0, g: 0, b: 0),
        bold: false,
        allCaps: true,
        smallCaps: false,
        align: LetterTextAlign.center,
        outlineWidth: 0,
        autoFit: true,
      );
      final fitted = await b.fitFontSize(style: style, maxWidth: 100, maxHeight: 50, minSize: 8);
      expect(fitted, lessThan(60));
      expect(fitted, greaterThanOrEqualTo(8));
    });

    test('hitTest respects the box', () async {
      final b = FakeLetteringBackend();
      const balloon = LetterBalloonDto(
        id: 'b1',
        shape: LetterBalloonShape.ellipse,
        x: 100,
        y: 100,
        w: 200,
        h: 120,
        rotation: 0,
        fillMode: LetterFillMode.opaque,
        fillColor: LetterRgb(r: 255, g: 255, b: 255),
        borderColor: LetterRgb(r: 0, g: 0, b: 0),
        borderWidth: 4,
        tail: null,
        text: LetterStyleDto(
          content: '',
          fontFamily: 'Comic Neue',
          fontSize: 42,
          color: LetterRgb(r: 0, g: 0, b: 0),
          bold: false,
          allCaps: true,
          smallCaps: false,
          align: LetterTextAlign.center,
          outlineWidth: 0,
          autoFit: true,
        ),
        containInCell: false,
      );
      expect(await b.hitTest(200, 160, balloon), isTrue);
      expect(await b.hitTest(0, 0, balloon), isFalse);
    });

    test('fonts list bundled faces first', () async {
      final b = FakeLetteringBackend();
      final fonts = await b.fonts();
      expect(fonts.first.bundled, isTrue);
      expect(fonts.any((f) => f.bundled && f.family == 'Comic Neue'), isTrue);
      final idx = fonts.indexWhere((f) => !f.bundled);
      expect(fonts.sublist(0, idx).every((f) => f.bundled), isTrue);
    });

    test('object persistence round trip', () async {
      final b = FakeLetteringBackend();
      const balloon = LetterBalloonDto(
        id: 'balloon-9',
        shape: LetterBalloonShape.rect,
        x: 50,
        y: 60,
        w: 180,
        h: 90,
        rotation: 0,
        fillMode: LetterFillMode.opaque,
        fillColor: LetterRgb(r: 255, g: 255, b: 255),
        borderColor: LetterRgb(r: 0, g: 0, b: 0),
        borderWidth: 4,
        tail: null,
        text: LetterStyleDto(
          content: 'hi',
          fontFamily: 'Comic Neue',
          fontSize: 42,
          color: LetterRgb(r: 0, g: 0, b: 0),
          bold: false,
          allCaps: true,
          smallCaps: false,
          align: LetterTextAlign.center,
          outlineWidth: 0,
          autoFit: true,
        ),
        containInCell: false,
      );
      expect(await b.objects('book1', 'p1'), isEmpty);
      final json = await b.balloonJson(balloon);
      final id = await b.addObject('book1', 'p1', json);
      expect(id, 'balloon-9');
      expect(await b.objects('book1', 'p1'), hasLength(1));

      // update moves it
      const moved = LetterBalloonDto(
        id: 'balloon-9',
        shape: LetterBalloonShape.rect,
        x: 300,
        y: 60,
        w: 180,
        h: 90,
        rotation: 0,
        fillMode: LetterFillMode.opaque,
        fillColor: LetterRgb(r: 255, g: 255, b: 255),
        borderColor: LetterRgb(r: 0, g: 0, b: 0),
        borderWidth: 4,
        tail: null,
        text: LetterStyleDto(
          content: 'hi',
          fontFamily: 'Comic Neue',
          fontSize: 42,
          color: LetterRgb(r: 0, g: 0, b: 0),
          bold: false,
          allCaps: true,
          smallCaps: false,
          align: LetterTextAlign.center,
          outlineWidth: 0,
          autoFit: true,
        ),
        containInCell: false,
      );
      expect(await b.updateObject('book1', 'p1', await b.balloonJson(moved)), isTrue);
      final back = await b.balloonFromJson((await b.objects('book1', 'p1')).first);
      expect(back!.x, 300);

      // delete removes it
      expect(await b.deleteObject('book1', 'p1', 'balloon-9'), isTrue);
      expect(await b.objects('book1', 'p1'), isEmpty);
      expect(await b.deleteObject('book1', 'p1', 'balloon-9'), isFalse);
    });

    test('moveObject reorders z-order', () async {
      final b = FakeLetteringBackend();
      await b.addObject('bk', 'pg', '{"id":"a","kind":"balloon","x":1}');
      await b.addObject('bk', 'pg', '{"id":"b","kind":"balloon","x":2}');
      expect(await b.moveObject('bk', 'pg', 'b', 0), isTrue);
      expect(b.moved, [('bk', 'pg', 'b', 0)]);
      expect(await b.moveObject('bk', 'pg', 'nope', 0), isFalse);
    });

    test('balloon/text json parsers reject the wrong kind', () async {
      final b = FakeLetteringBackend();
      expect(await b.balloonFromJson('{"kind":"text"}'), isNull);
      expect(await b.textFromJson('{"kind":"balloon"}'), isNull);
      expect(await b.balloonFromJson('{"id":"x","kind":"balloon","x":5}'), isNotNull);
      expect(await b.textFromJson('{"id":"x","kind":"text"}'), isNotNull);
    });
  });
}