import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'balloons.dart' show balloonHexColor;
import 'viewport.dart';

/// Horizontal justification of a [TextFieldSpec]'s content.
enum TextFieldAlign { left, center, right }

/// A free (or balloon-attached) text field top object (M5 lettering UI).
///
/// Like BalloonSpec, text fields persist as opaque JSON in
/// `PageVector.objects` (lettering FFI `addObject`/`objects`); `kind` is
/// `"text"`. A field with a non-null [parent] is attached to that balloon and
/// moves with it; a field without a parent lives free on the page as a
/// resizable, moveable box.
class TextFieldSpec {
  const TextFieldSpec({
    required this.id,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.content = '',
    this.fontFamily = 'Comic Neue',
    this.fontSize = 32.0,
    this.align = TextFieldAlign.center,
    this.colorHex = '#101014',
    this.bold = false,
    this.borderHex = '#101014',
    this.borderWidth = 2.0,
    this.parent,
    this.onTop = true,
    this.gutterEnabled = false,
    this.gutterWidth = 0.0,
  });

  final String id;

  /// Page-space bounding box of the field.
  final double x, y, w, h;

  final String content;
  final String fontFamily;
  final double fontSize;
  final TextFieldAlign align;
  final String colorHex;
  final bool bold;
  final String borderHex;
  final double borderWidth;

  /// Id of the balloon this field is attached to (null = free field).
  final String? parent;

  /// True = drawn above cells (default); false = under the cell overlay.
  final bool onTop;

  /// When true, the content is inset from the border by [gutterWidth].
  final bool gutterEnabled;
  final double gutterWidth;

  Rect get rect => Rect.fromLTWH(x, y, w, h);
  Offset get center => Offset(x + w / 2, y + h / 2);

  TextAlign get flutterAlign => switch (align) {
        TextFieldAlign.left => TextAlign.left,
        TextFieldAlign.center => TextAlign.center,
        TextFieldAlign.right => TextAlign.right,
      };

  /// Parse a persisted object JSON; null when not a text field / bad geometry.
  static TextFieldSpec? tryParse(String json) {
    try {
      final m = jsonDecode(json);
      if (m is! Map || m['kind'] != 'text') return null;
      final id = m['id'];
      if (id is! String) return null;
      final x = (m['x'] as num?)?.toDouble();
      final y = (m['y'] as num?)?.toDouble();
      final w = (m['w'] as num?)?.toDouble();
      final h = (m['h'] as num?)?.toDouble();
      if (x == null || y == null || w == null || h == null || w <= 0 || h <= 0) {
        return null;
      }
      return TextFieldSpec(
        id: id,
        x: x,
        y: y,
        w: w,
        h: h,
        content: m['content'] is String ? m['content'] as String : '',
        fontFamily: m['font'] is String ? m['font'] as String : 'Comic Neue',
        fontSize: (m['fontSize'] as num?)?.toDouble() ?? 32.0,
        align: switch (m['align']) {
          'left' => TextFieldAlign.left,
          'right' => TextFieldAlign.right,
          _ => TextFieldAlign.center,
        },
        colorHex: m['color'] is String ? m['color'] as String : '#101014',
        bold: m['bold'] is bool ? m['bold'] as bool : false,
        borderHex: m['border'] is String ? m['border'] as String : '#101014',
        borderWidth: (m['borderWidth'] as num?)?.toDouble() ?? 2.0,
        parent: m['parent'] is String ? m['parent'] as String : null,
        onTop: m['onTop'] is bool ? m['onTop'] as bool : true,
        gutterEnabled:
            m['gutterEnabled'] is bool ? m['gutterEnabled'] as bool : false,
        gutterWidth: (m['gutterWidth'] as num?)?.toDouble() ?? 0.0,
      );
    } catch (_) {
      return null;
    }
  }

  /// Serialize for persistence (`page_add_object` requires `id` + `kind`).
  Map<String, dynamic> toJsonMap() => <String, dynamic>{
        'id': id,
        'kind': 'text',
        'x': x,
        'y': y,
        'w': w,
        'h': h,
        'content': content,
        'font': fontFamily,
        'fontSize': fontSize,
        'align': align.name,
        'color': colorHex,
        'bold': bold,
        'border': borderHex,
        'borderWidth': borderWidth,
        if (parent != null) 'parent': parent,
        'onTop': onTop,
        'gutterEnabled': gutterEnabled,
        'gutterWidth': gutterWidth,
      };

  String toJson() => jsonEncode(toJsonMap());

  TextFieldSpec copyWith({
    double? x,
    double? y,
    double? w,
    double? h,
    String? content,
    String? fontFamily,
    double? fontSize,
    TextFieldAlign? align,
    String? colorHex,
    bool? bold,
    String? borderHex,
    double? borderWidth,
    String? parent,
    bool? onTop,
    bool? gutterEnabled,
    double? gutterWidth,
  }) =>
      TextFieldSpec(
        id: id,
        x: x ?? this.x,
        y: y ?? this.y,
        w: w ?? this.w,
        h: h ?? this.h,
        content: content ?? this.content,
        fontFamily: fontFamily ?? this.fontFamily,
        fontSize: fontSize ?? this.fontSize,
        align: align ?? this.align,
        colorHex: colorHex ?? this.colorHex,
        bold: bold ?? this.bold,
        borderHex: borderHex ?? this.borderHex,
        borderWidth: borderWidth ?? this.borderWidth,
        parent: parent ?? this.parent,
        onTop: onTop ?? this.onTop,
        gutterEnabled: gutterEnabled ?? this.gutterEnabled,
        gutterWidth: gutterWidth ?? this.gutterWidth,
      );
}

/// The four corner resize handles of a text field (page space), TL TR BR BL.
List<Offset> textFieldCornerHandles(TextFieldSpec t) => <Offset>[
      Offset(t.x, t.y),
      Offset(t.x + t.w, t.y),
      Offset(t.x + t.w, t.y + t.h),
      Offset(t.x, t.y + t.h),
    ];

/// Which corner (0-3) is under [pagePt], or null. [radius] is page space.
int? textFieldCornerHit(Offset pagePt, TextFieldSpec t, double radius) {
  final handles = textFieldCornerHandles(t);
  for (var i = 0; i < handles.length; i++) {
    if ((pagePt - handles[i]).distance <= radius) return i;
  }
  return null;
}

/// Does [pagePt] fall inside the text field's box?
bool textFieldBodyHit(Offset pagePt, TextFieldSpec t) =>
    t.rect.contains(pagePt);

/// Paints one text field (border + wrapped content + selection handles) in
/// **page space** (no viewport transform applied).
void paintTextFieldBody(
  Canvas canvas,
  TextFieldSpec t, {
  required CanvasViewport vp,
  String? selectedId,
  bool showHandles = false,
  /// Skip the painted content (an inline editor overlays live text there).
  bool hideContent = false,
}) {
  if (t.borderWidth > 0) {
    final bp = Paint()
      ..color = balloonHexColor(t.borderHex, const Color(0xFF101014))
      ..style = PaintingStyle.stroke
      ..strokeWidth = t.borderWidth;
    canvas.drawRect(t.rect, bp);
  }
  if (t.content.isNotEmpty && !hideContent) {
    final inset = t.gutterEnabled ? t.gutterWidth : 0.0;
    final tp = TextPainter(
      text: TextSpan(
        text: t.content,
        style: TextStyle(
          fontFamily: t.fontFamily,
          fontSize: t.fontSize,
          color: balloonHexColor(t.colorHex, const Color(0xFF101014)),
          fontWeight: t.bold ? FontWeight.bold : FontWeight.normal,
          height: 1.15,
        ),
      ),
      textDirection: TextDirection.ltr,
      textAlign: t.flutterAlign,
  )
    // Flutter 3.50 quirk: layout(maxWidth:) alone shrinks the paragraph to
    // the text's intrinsic width, which makes textAlign a no-op (everything
    // looked left-aligned). Forcing the block to the field's inner width
    // restores center/right alignment — wrapping still breaks at that width.
    ..layout(
        minWidth: math.max(8.0, t.w - 8 - inset * 2),
        maxWidth: math.max(8.0, t.w - 8 - inset * 2));
    final ty = t.y +
        inset +
        ((t.h - inset * 2 - tp.height) / 2).clamp(
            inset, math.max(inset, t.h - inset - 2));
    tp.paint(canvas, Offset(t.x + 4 + inset, ty));
  }
  if (selectedId == t.id) {
    final s = vp.scale <= 0 ? 1.0 : vp.scale;
    final hs = 5 / s;
    final fill = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    final stroke = Paint()
      ..color = const Color(0xFF1E88E5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 / s;
    for (final pt in textFieldCornerHandles(t)) {
      final r = Rect.fromCenter(center: pt, width: hs * 2, height: hs * 2);
      canvas.drawRect(r, fill);
      canvas.drawRect(r, stroke);
    }
  }
}

/// Resize [t] so corner [corner] follows [newCorner] while the opposite
/// corner stays pinned at [fixed] (min 8x8). The dragged corner is clamped
/// to its own side of the pinned one so the box can never mirror/invert
/// mid-drag. Pure; unit-tested.
TextFieldSpec textFieldResize(
  TextFieldSpec t,
  int corner,
  Offset fixed,
  Offset newCorner,
) {
  var nx = newCorner.dx;
  var ny = newCorner.dy;
  switch (corner) {
    case 0: // TL: stays up-left of the pinned BR
      nx = math.min(nx, fixed.dx);
      ny = math.min(ny, fixed.dy);
    case 1: // TR
      nx = math.max(nx, fixed.dx);
      ny = math.min(ny, fixed.dy);
    case 2: // BR
      nx = math.max(nx, fixed.dx);
      ny = math.max(ny, fixed.dy);
    default: // BL
      nx = math.min(nx, fixed.dx);
      ny = math.max(ny, fixed.dy);
  }
  final left = math.min(fixed.dx, nx);
  final top = math.min(fixed.dy, ny);
  final w = math.max((fixed.dx - nx).abs(), 8.0);
  final h = math.max((fixed.dy - ny).abs(), 8.0);
  return t.copyWith(x: left, y: top, w: w, h: h);
}

/// Smallest font size fit-to-content shrinks to before a text field counts
/// as "full" (mirrors the font-size stepper's lower clamp).
const double kTextFieldMinFontSize = 8.0;

/// True when [t]'s content laid out at [fontSize] fits its box: measured with
/// the same width constraint [paintTextFieldBody] paints under (border/padding
/// + gutter insets), the wrapped height must also stay inside vertically.
bool textFieldContentFitsAt(TextFieldSpec t, double fontSize) {
  if (t.content.isEmpty) return true;
  final inset = t.gutterEnabled ? t.gutterWidth : 0.0;
  final tp = TextPainter(
    text: TextSpan(
      text: t.content,
      style: TextStyle(
        fontFamily: t.fontFamily,
        fontSize: fontSize,
        fontWeight: t.bold ? FontWeight.bold : FontWeight.normal,
        height: 1.15,
      ),
    ),
    textDirection: TextDirection.ltr,
    textAlign: t.flutterAlign,
  )..layout(maxWidth: math.max(8.0, t.w - 8 - inset * 2));
  return tp.height <= math.max(0.0, t.h - inset * 2);
}

/// Result of shrinking a text field's font to fit its content: [field] carries
/// the (possibly unchanged) spec, [full] is true when the content still does
/// not fit even at [kTextFieldMinFontSize].
class TextFieldFitResult {
  const TextFieldFitResult({required this.field, required this.full});

  /// The field with `fontSize` shrunk to the largest size that fits.
  final TextFieldSpec field;

  /// True when even [kTextFieldMinFontSize] overflows — the caller should tell
  /// the user the field is full ("remove some text or resize the field").
  final bool full;
}

/// Fit-to-content for a text field whose **box stays fixed**: shrink-only —
/// returns [t] with `fontSize` reduced (never grown) to the largest integer
/// size in `[kTextFieldMinFontSize, t.fontSize]` that fits, or `t` unchanged
/// when it already fits. When nothing down to the minimum size fits, the font
/// is pinned at [kTextFieldMinFontSize] and [TextFieldFitResult.full] is true.
/// Pure; unit-tested.
TextFieldFitResult fitTextFieldToContent(TextFieldSpec t) {
  final minSize = kTextFieldMinFontSize.round();
  if (t.content.isEmpty || textFieldContentFitsAt(t, t.fontSize)) {
    return TextFieldFitResult(field: t, full: false);
  }
  if (textFieldContentFitsAt(t, minSize.toDouble())) {
    // Binary search the largest fitting size; the fit predicate is monotone
    // in font size, so the largest fitting size is unique.
    var lo = minSize;
    var hi = math.max(minSize, t.fontSize.floor());
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      if (textFieldContentFitsAt(t, mid.toDouble())) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return TextFieldFitResult(
        field: t.copyWith(fontSize: lo.toDouble()), full: false);
  }
  // Full: pin at the minimum and let the caller prompt the user.
  return TextFieldFitResult(
      field: t.copyWith(fontSize: minSize.toDouble()), full: true);
}

/// Keeps [t] **fully inside** the ellipse centred at [center] with semi-axes
/// [rx]/[ry]: oversized fields shrink, and the field is pulled toward the
/// centre along its own offset direction until its farthest corner satisfies
/// the ellipse equation `((|dx|+w/2)/rx)^2 + ((|dy|+h/2)/ry)^2 <= 1` (the
/// pull-back factor solves the corresponding quadratic, clipped to [0,1]).
/// This is the "always fully embedded" contract for balloon child text
/// fields — the bounding-box clamp let corner-fitted fields poke out of the
/// visible ellipse. Pure; unit-tested.
TextFieldSpec containTextFieldInEllipse(
  TextFieldSpec t,
  Offset center,
  double rx,
  double ry,
) {
  if (rx <= 0 || ry <= 0) return t;
  var w = math.max(t.w, 8.0);
  var h = math.max(t.h, 8.0);
  // A field only fits somewhere if it fits centred; shrink proportionally.
  final s = math.sqrt(
      (w / 2 / rx) * (w / 2 / rx) + (h / 2 / ry) * (h / 2 / ry));
  if (s > 1) {
    w /= s;
    h /= s;
  }
  final dx = t.center.dx - center.dx;
  final dy = t.center.dy - center.dy;
  final a = dx.abs();
  final b = dy.abs();
  final c1 = w / 2;
  final c2 = h / 2;
  final A = (a / rx) * (a / rx) + (b / ry) * (b / ry);
  var k = 1.0;
  if (A > 0) {
    // Solve A k^2 + B k + C = 0 for the root in (0, 1] (C <= 0 after the
    // shrink, so exactly one root is non-negative); scale the offset by it.
    final B = 2 * ((a * c1) / (rx * rx) + (b * c2) / (ry * ry));
    final C = (c1 * c1) / (rx * rx) + (c2 * c2) / (ry * ry) - 1;
    final disc = math.max(0.0, B * B - 4 * A * C);
    final root = (-B + math.sqrt(disc)) / (2 * A);
    k = root.isNaN || root < 0 ? 0.0 : math.min(root, 1.0);
  }
  final nx = center.dx + dx * k - c1;
  final ny = center.dy + dy * k - c2;
  if (nx == t.x && ny == t.y && w == t.w && h == t.h) return t;
  return t.copyWith(x: nx, y: ny, w: w, h: h);
}
