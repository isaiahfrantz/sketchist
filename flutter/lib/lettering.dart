import 'bridge/lettering.dart';
import 'bridge/library.dart';

/// Lettering & top objects (M5): balloons, text, presets, fonts, and object
/// persistence — wrapped behind an injectable interface so flows are testable
/// without the native lib (same pattern as `CellsBackend` / `LibraryBackend`).
abstract class LetteringBackend {
  /// The four lettering style presets (Plain / Inked / SFX / Outline).
  Future<List<LetterPresetDto>> presets();

  /// Apply a preset to a base style (pure generator).
  Future<LetterStyleDto> applyPreset(String presetId, LetterStyleDto base);

  /// Measure a string with the bundled font metrics (R2: one source for
  /// every engine).
  Future<double> measure({
    required String fontFamily,
    required double fontSize,
    required bool bold,
    required bool allCaps,
    required String text,
  });

  /// Word-wrap `content` to `maxWidth` using the bundled metrics.
  Future<List<String>> wrap({
    required String content,
    required double maxWidth,
    required String fontFamily,
    required double fontSize,
    required bool bold,
    required bool allCaps,
  });

  /// Auto-fit: shrink font size until the wrapped block fits.
  Future<double> fitFontSize({
    required LetterStyleDto style,
    required double maxWidth,
    required double maxHeight,
    required double minSize,
  });

  /// Balloon outline as a closed polygon (page space, rotation applied).
  Future<List<LetterPt>> balloonPolygon(LetterBalloonDto balloon);

  /// Tail geometry: polyline(s) from the balloon edge to the anchor.
  Future<List<List<LetterPt>>> tailPolylines(LetterBalloonDto balloon);

  /// Hit test: is the point inside the balloon?
  Future<bool> hitTest(double x, double y, LetterBalloonDto balloon);

  /// The pickable font list: ten bundled comic faces first, then system
  /// fonts (fontconfig; empty inside a container without it).
  Future<List<LetterFontDto>> fonts();

  /// Serialize a balloon DTO to its persisted JSON shape.
  Future<String> balloonJson(LetterBalloonDto balloon);

  /// Serialize a text DTO to its persisted JSON shape.
  Future<String> textJson(LetterTextDto text);

  /// Parse a persisted balloon JSON into a DTO (null when not a balloon).
  Future<LetterBalloonDto?> balloonFromJson(String json);

  /// Parse a persisted text JSON into a DTO (null when not text).
  Future<LetterTextDto?> textFromJson(String json);

  // -- object persistence (PageVector.objects, opaque JSON) ----------------

  /// All top objects on a page as JSON strings (z-order: bottom first).
  Future<List<String>> objects(String bookId, String pageId);

  /// Add a top object; returns its id (null on failure).
  Future<String?> addObject(String bookId, String pageId, String json);

  /// Replace a top object by id (full JSON).
  Future<bool> updateObject(String bookId, String pageId, String json);

  /// Remove a top object by id.
  Future<bool> deleteObject(String bookId, String pageId, String objectId);

  /// Move a top object to a new z-order index (0 = bottom).
  Future<bool> moveObject(String bookId, String pageId, String objectId, int index);
}
class FfiLetteringBackend implements LetteringBackend {
  const FfiLetteringBackend();

  @override
  Future<List<LetterPresetDto>> presets() => letteringPresets();

  @override
  Future<LetterStyleDto> applyPreset(String presetId, LetterStyleDto base) =>
      letteringApplyPreset(presetId: presetId, base: base);

  @override
  Future<double> measure({
    required String fontFamily,
    required double fontSize,
    required bool bold,
    required bool allCaps,
    required String text,
  }) =>
      letteringMeasure(
        fontFamily: fontFamily,
        fontSize: fontSize,
        bold: bold,
        allCaps: allCaps,
        text: text,
      );

  @override
  Future<List<String>> wrap({
    required String content,
    required double maxWidth,
    required String fontFamily,
    required double fontSize,
    required bool bold,
    required bool allCaps,
  }) =>
      letteringWrap(
        content: content,
        maxWidth: maxWidth,
        fontFamily: fontFamily,
        fontSize: fontSize,
        bold: bold,
        allCaps: allCaps,
      );

  @override
  Future<double> fitFontSize({
    required LetterStyleDto style,
    required double maxWidth,
    required double maxHeight,
    required double minSize,
  }) =>
      letteringFitFontSize(
        style: style,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
        minSize: minSize,
      );

  @override
  Future<List<LetterPt>> balloonPolygon(LetterBalloonDto balloon) =>
      letteringBalloonPolygon(balloon: balloon);

  @override
  Future<List<List<LetterPt>>> tailPolylines(LetterBalloonDto balloon) =>
      letteringTailPolylines(balloon: balloon);

  @override
  Future<bool> hitTest(double x, double y, LetterBalloonDto balloon) =>
      letteringHitTest(x: x, y: y, balloon: balloon);

  @override
  Future<List<LetterFontDto>> fonts() => letteringFonts();

  @override
  Future<String> balloonJson(LetterBalloonDto balloon) =>
      letteringObjectJson(balloon: balloon);

  @override
  Future<String> textJson(LetterTextDto text) => letteringTextJson(text: text);

  @override
  Future<LetterBalloonDto?> balloonFromJson(String json) =>
      letteringBalloonFromJson(json: json);

  @override
  Future<LetterTextDto?> textFromJson(String json) =>
      letteringTextFromJson(json: json);

  @override
  Future<List<String>> objects(String bookId, String pageId) =>
      libraryObjects(bookId: bookId, pageId: pageId);

  @override
  Future<String?> addObject(String bookId, String pageId, String json) =>
      pageAddObject(bookId: bookId, pageId: pageId, json: json);

  @override
  Future<bool> updateObject(String bookId, String pageId, String json) =>
      pageUpdateObject(bookId: bookId, pageId: pageId, json: json);

  @override
  Future<bool> deleteObject(String bookId, String pageId, String objectId) =>
      pageDeleteObject(bookId: bookId, pageId: pageId, objectId: objectId);

  @override
  Future<bool> moveObject(String bookId, String pageId, String objectId, int index) =>
      pageMoveObject(bookId: bookId, pageId: pageId, objectId: objectId, index: index);
}