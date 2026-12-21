import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'viewport.dart';

/// Speech-bubble / thought-bubble top objects (M5 lettering UI).
///
/// Balloons are page top objects persisted as opaque JSON in
/// `PageVector.objects` (via the lettering FFI `addObject`/`objects`
/// endpoints). This file owns their Dart model, JSON (de)serialization,
/// hit-testing, and the [BalloonsPainter] that renders them above every
/// other layer (balloons are always topmost — DESIGN §3.2).
///
/// Two balloon types ship now:
///  * [BalloonType.speech] — an ellipse with a **tapered tail** whose anchor
///    can be dragged to point at the speaker.
///  * [BalloonType.thought] — a bumpy **cloud** with a **trail of shrinking
///    round bubbles** pointing at the thinker.
///
/// Geometry is computed here in Dart so the painter stays synchronous; the
/// Rust `sketchist-core::lettering` engine remains the source of truth for
/// persistence and (later) export.
enum BalloonType { speech, thought }

/// A parsed balloon top object (page-space coordinates).
class BalloonSpec {
  const BalloonSpec({
    required this.id,
    required this.type,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.tailX,
    required this.tailY,
    this.fillHex = '#FFFFFF',
    this.borderHex = '#101014',
    this.borderWidth = 4.0,
    this.tailWidth = 44.0,
    this.onTop = true,
    this.trailCount = 3,
  });

  final String id;
  final BalloonType type;

  /// Page-space bounding box.
  final double x, y, w, h;

  /// Tail anchor (page space): the tapered tip for speech, the thinker end
  /// of the bubble trail for thought. Draggable.
  final double tailX, tailY;

  /// Base width of the tapered tail where it meets the balloon body (px).
  final double tailWidth;

  /// True = drawn above cells (default); false = under the cell overlay.
  final bool onTop;

  /// Thought balloons: number of shrinking circles in the trail leading to
  /// the thinker (speech balloons ignore it).
  final int trailCount;

  final String fillHex;
  final String borderHex;
  final double borderWidth;

  Rect get rect => Rect.fromLTWH(x, y, w, h);
  Offset get center => Offset(x + w / 2, y + h / 2);
  Offset get tailAnchor => Offset(tailX, tailY);

  /// Parse a persisted object JSON. Returns null when it is not a balloon or
  /// lacks the geometry we need. Tolerates the lettering-engine `tail.anchor`
  /// shape as well as this app's flat `tailX`/`tailY`.
  static BalloonSpec? tryParse(String json) {
    try {
      final m = jsonDecode(json);
      if (m is! Map || m['kind'] != 'balloon') return null;
      final id = m['id'];
      if (id is! String) return null;
      final x = (m['x'] as num?)?.toDouble();
      final y = (m['y'] as num?)?.toDouble();
      final w = (m['w'] as num?)?.toDouble();
      final h = (m['h'] as num?)?.toDouble();
      if (x == null || y == null || w == null || h == null || w <= 0 || h <= 0) {
        return null;
      }
      double tailX, tailY;
      if (m['tailX'] is num && m['tailY'] is num) {
        tailX = (m['tailX'] as num).toDouble();
        tailY = (m['tailY'] as num).toDouble();
      } else {
        final t = m['tail'];
        if (t is Map && t['anchor'] is List && (t['anchor'] as List).length >= 2) {
          final a = t['anchor'] as List;
          tailX = (a[0] as num).toDouble();
          tailY = (a[1] as num).toDouble();
        } else {
          tailX = x + w * 0.3;
          tailY = y + h + 90;
        }
      }
      final typeRaw = m['balloonType'];
      final type =
          typeRaw == 'thought' ? BalloonType.thought : BalloonType.speech;
      return BalloonSpec(
        id: id,
        type: type,
        x: x,
        y: y,
        w: w,
        h: h,
        tailX: tailX,
        tailY: tailY,
        fillHex: m['fill'] is String ? m['fill'] as String : '#FFFFFF',
        borderHex: m['border'] is String ? m['border'] as String : '#101014',
        borderWidth: (m['borderWidth'] as num?)?.toDouble() ?? 4.0,
        tailWidth: (m['tailWidth'] as num?)?.toDouble() ?? 44.0,
        onTop: m['onTop'] is bool ? m['onTop'] as bool : true,
        trailCount: (m['trailCount'] as num?)?.toInt() ?? 3,
      );
    } catch (_) {
      return null;
    }
  }

  /// Serialize for persistence (`page_add_object` requires `id` + `kind`).
  Map<String, dynamic> toJsonMap() => <String, dynamic>{
        'id': id,
        'kind': 'balloon',
        'balloonType': type == BalloonType.thought ? 'thought' : 'speech',
        'x': x,
        'y': y,
        'w': w,
        'h': h,
        'tailX': tailX,
        'tailY': tailY,
        'fill': fillHex,
        'border': borderHex,
        'borderWidth': borderWidth,
        'tailWidth': tailWidth,
        'onTop': onTop,
        'trailCount': trailCount,
      };

  String toJson() => jsonEncode(toJsonMap());

  BalloonSpec copyWith({
    double? x,
    double? y,
    double? w,
    double? h,
    double? tailX,
    double? tailY,
    double? tailWidth,
    BalloonType? type,
    bool? onTop,
    String? borderHex,
    double? borderWidth,
    int? trailCount,
  }) =>
      BalloonSpec(
        id: id,
        type: type ?? this.type,
        x: x ?? this.x,
        y: y ?? this.y,
        w: w ?? this.w,
        h: h ?? this.h,
        tailX: tailX ?? this.tailX,
        tailY: tailY ?? this.tailY,
        tailWidth: tailWidth ?? this.tailWidth,
        onTop: onTop ?? this.onTop,
        trailCount: trailCount ?? this.trailCount,
        fillHex: fillHex,
        borderHex: borderHex ?? this.borderHex,
        borderWidth: borderWidth ?? this.borderWidth,
      );
}

/// Does `pagePt` hit the balloon's draggable tail handle? `handleRadius` is
/// in page space (callers scale it by 1/vp.scale for a constant screen size).
bool balloonHandleHit(Offset pagePt, BalloonSpec b, double handleRadius) =>
    (pagePt - b.tailAnchor).distance <= handleRadius;

/// Does `pagePt` hit the balloon body (ellipse test on the bounding box)?
bool balloonBodyHit(Offset pagePt, BalloonSpec b) {
  final dx = (pagePt.dx - (b.x + b.w / 2)) / (b.w / 2);
  final dy = (pagePt.dy - (b.y + b.h / 2)) / (b.h / 2);
  return dx * dx + dy * dy <= 1.0;
}

/// The four corner resize handles of a balloon (page space), TL, TR, BR, BL.
List<Offset> balloonCornerHandles(BalloonSpec b) => <Offset>[
      Offset(b.x, b.y),
      Offset(b.x + b.w, b.y),
      Offset(b.x + b.w, b.y + b.h),
      Offset(b.x, b.y + b.h),
    ];

/// Which corner (0-3) is under `pagePt`, or null. `radius` is page space.
int? balloonCornerHit(Offset pagePt, BalloonSpec b, double radius) {
  final handles = balloonCornerHandles(b);
  for (var i = 0; i < handles.length; i++) {
    if ((pagePt - handles[i]).distance <= radius) return i;
  }
  return null;
}

/// Does `pagePt` hit the balloon's tail (the part pointing at the speaker):
/// the tapered triangle for speech, any trail bubble for thought? Uses the
/// same geometry [BalloonsPainter] draws (pure; unit-tested).
bool balloonTailHit(Offset pagePt, BalloonSpec b) {
  final c = b.center;
  if (b.type == BalloonType.thought) {
    // Trail: circles between the cloud edge and the anchor (mirrors
    // _paintThought's placement).
    final anchor = b.tailAnchor;
    final toAnchor = anchor - c;
    if (toAnchor.distance <= 1) return false;
    final theta = math.atan2(toAnchor.dy, toAnchor.dx);
    final rx = b.w / 2;
    final ry = b.h / 2;
    final edgePt =
        Offset(c.dx + math.cos(theta) * rx * 0.95, c.dy + math.sin(theta) * ry * 0.95);
    final minDim = math.min(b.w, b.h);
    final n = b.trailCount.clamp(1, 8);
    for (var i = 0; i < n; i++) {
      final frac = n == 1 ? 0.6 : 0.35 + 0.55 * (i / (n - 1));
      final pos = Offset.lerp(edgePt, anchor, frac) ?? edgePt;
      final r = minDim * math.max(0.035, 0.11 - 0.02 * i);
      if ((pagePt - pos).distance <= r + 4) return true;
    }
    return false;
  }
  // Speech: point-in-triangle over the tapered tail (e1, e2, anchor), the
  // same construction _paintSpeech uses.
  final rx = b.w / 2;
  final ry = b.h / 2;
  final anchor = b.tailAnchor;
  final theta = math.atan2(anchor.dy - c.dy, anchor.dx - c.dx);
  final halfBase = (b.tailWidth / 2).clamp(4.0, 240.0);
  final delta = halfBase / math.max(24.0, (rx + ry) / 2);
  Offset edge(double a) =>
      Offset(c.dx + rx * math.cos(a), c.dy + ry * math.sin(a));
  final e1 = edge(theta - delta);
  final e2 = edge(theta + delta);
  // Barycentric sign test on (e1, e2, anchor).
  double sign(Offset p1, Offset p2, Offset p3) =>
      (p1.dx - p3.dx) * (p2.dy - p3.dy) - (p2.dx - p3.dx) * (p1.dy - p3.dy);
  final d1 = sign(pagePt, e1, e2);
  final d2 = sign(pagePt, e2, anchor);
  final d3 = sign(pagePt, anchor, e1);
  final hasNeg = d1 < 0 || d2 < 0 || d3 < 0;
  final hasPos = d1 > 0 || d2 > 0 || d3 > 0;
  return !(hasNeg && hasPos);
}

/// Does `pagePt` fall in the balloon's *hover* region: the body (grown by
/// [pad]), the tail anchor handle, or any corner resize handle (each grown
/// by [pad])? This is the "still on the object" boundary for auto tool
/// switching — leaving the core only counts as off-object once the pointer
/// passes the handles. `pad` is page space (callers scale by 1/vp.scale).
bool balloonHoverHit(Offset pagePt, BalloonSpec b, double pad) {
  final rx = b.w / 2 + pad;
  final ry = b.h / 2 + pad;
  if (rx > 0 && ry > 0) {
    final dx = (pagePt.dx - (b.x + b.w / 2)) / rx;
    final dy = (pagePt.dy - (b.y + b.h / 2)) / ry;
    if (dx * dx + dy * dy <= 1.0) return true;
  }
  if ((pagePt - b.tailAnchor).distance <= pad * 2) return true;
  for (final h in balloonCornerHandles(b)) {
    if ((pagePt - h).distance <= pad * 1.5) return true;
  }
  return false;
}

/// Resize [b] so corner [corner] follows [newCorner] while the opposite
/// corner stays pinned at [fixed] (min 8x8). The dragged corner is clamped
/// to its own side of the pinned one so the box can never mirror/invert
/// mid-drag. Pure; unit-tested.
BalloonSpec balloonResize(
  BalloonSpec b,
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
  return b.copyWith(x: left, y: top, w: w, h: h);
}

final _balloonHexPattern = RegExp(r'^#([0-9a-fA-F]{6})$');

/// Parses `#RRGGBB` (falls back to [fallback] on anything else).
Color balloonHexColor(String s, Color fallback) {
  final m = _balloonHexPattern.firstMatch(s.trim());
  if (m == null) return fallback;
  final v = int.tryParse(m.group(1)!, radix: 16);
  return v == null ? fallback : Color(0xFF000000 | v);
}

/// Renders balloons above every other page layer (they are topmost).
///
/// Paints in page space through the shared [CanvasViewport] transform (same
/// contract as `RasterPainter`). Speech balloons get an ellipse + tapered
/// tail; thought balloons get a bumpy cloud + a trail of shrinking bubbles.
/// When [showHandles] is set (letter mode / selected), each balloon's tail
/// anchor gets a draggable handle and the body a highlight outline.
class BalloonsPainter extends CustomPainter {
  const BalloonsPainter({
    required this.balloons,
    required this.vp,
    this.selectedId,
    this.showHandles = false,
  }) : super(repaint: vp);

  final List<BalloonSpec> balloons;
  final CanvasViewport vp;
  final String? selectedId;
  final bool showHandles;

  static const Color _kHandle = Color(0xFFFF7043);

  @override
  void paint(Canvas canvas, Size size) {
    if (balloons.isEmpty) return;
    canvas.save();
    canvas.translate(vp.offsetX, vp.offsetY);
    if (vp.rotation != 0) canvas.rotate(vp.rotation);
    canvas.scale(vp.scale);
    for (final b in balloons) {
      paintBalloon(canvas, b);
    }
    canvas.restore();
  }

  void paintBalloon(Canvas canvas, BalloonSpec b) {
    final fill = balloonHexColor(b.fillHex, const Color(0xFFFFFFFF));
    final border = balloonHexColor(b.borderHex, const Color(0xFF101014));
    final fillPaint = Paint()
      ..color = fill
      ..style = PaintingStyle.fill;
    final borderPaint = Paint()
      ..color = border
      ..style = PaintingStyle.stroke
      ..strokeWidth = b.borderWidth
      ..strokeJoin = StrokeJoin.round;

    if (b.type == BalloonType.speech) {
      _paintSpeech(canvas, b, fillPaint, borderPaint);
    } else {
      _paintThought(canvas, b, fillPaint, borderPaint);
    }

    if (showHandles || b.id == selectedId) {
      paintTailHandle(canvas, b);
    }
    if (b.id == selectedId) {
      paintResizeHandles(canvas, b);
    }
  }

  /// Corner resize squares for the selected balloon (cell-gizmo look).
  void paintResizeHandles(Canvas canvas, BalloonSpec b) {
    final s = vp.scale <= 0 ? 1.0 : vp.scale;
    final hs = 5 / s;
    final fill = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    final stroke = Paint()
      ..color = const Color(0xFF1E88E5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 / s;
    for (final pt in balloonCornerHandles(b)) {
      final r = Rect.fromCenter(center: pt, width: hs * 2, height: hs * 2);
      canvas.drawRect(r, fill);
      canvas.drawRect(r, stroke);
    }
  }

  /// Ellipse body + tapered tail pointing at the anchor (tail drawn behind
  /// the body so its base tucks under the balloon).
  void _paintSpeech(
      Canvas canvas, BalloonSpec b, Paint fillPaint, Paint borderPaint) {
    final c = b.center;
    final rx = b.w / 2;
    final ry = b.h / 2;
    final anchor = b.tailAnchor;
    final theta = math.atan2(anchor.dy - c.dy, anchor.dx - c.dx);
    // Tail base half-width in px -> angular half-spread on the ellipse, so
    // the base width is tunable while the tip stays a point at the anchor.
    final halfBase = (b.tailWidth / 2).clamp(4.0, 240.0);
    final delta = halfBase / math.max(24.0, (rx + ry) / 2);
    Offset edge(double a) =>
        Offset(c.dx + rx * math.cos(a), c.dy + ry * math.sin(a));
    final e1 = edge(theta - delta);
    final e2 = edge(theta + delta);

    final tail = Path()
      ..moveTo(e1.dx, e1.dy)
      ..lineTo(anchor.dx, anchor.dy)
      ..lineTo(e2.dx, e2.dy)
      ..close();
    canvas.drawPath(tail, fillPaint);
    canvas.drawPath(tail, borderPaint);

    final body = Rect.fromLTWH(b.x, b.y, b.w, b.h);
    canvas.drawOval(body, fillPaint);
    canvas.drawOval(body, borderPaint);
  }

  /// Soft Garfield-style thought cloud: the union of a core ellipse and
  /// rounded lobes around it (a scalloped "conversation cloud" outline),
  /// plus a trail of [BalloonSpec.trailCount] shrinking bubbles toward the
  /// anchor (the thinker).
  void _paintThought(
      Canvas canvas, BalloonSpec b, Paint fillPaint, Paint borderPaint) {
    final c = b.center;
    final rx = b.w / 2;
    final ry = b.h / 2;
    var cloud = Path()
      ..addOval(Rect.fromCenter(center: c, width: rx * 1.5, height: ry * 1.5));
    const lobes = 10;
    for (var i = 0; i < lobes; i++) {
      final theta = (i / lobes) * 2 * math.pi;
      final lobeR = math.min(rx, ry) * (i.isEven ? 0.42 : 0.32);
      final lc = Offset(
        c.dx + math.cos(theta) * rx * 0.72,
        c.dy + math.sin(theta) * ry * 0.72,
      );
      cloud = Path.combine(
        PathOperation.union,
        cloud,
        Path()..addOval(Rect.fromCircle(center: lc, radius: lobeR)),
      );
    }
    canvas.drawPath(cloud, fillPaint);
    canvas.drawPath(cloud, borderPaint);

    // Trail: shrinking bubbles between the cloud edge and the anchor; the
    // count is tunable from the balloon bar.
    final anchor = b.tailAnchor;
    final toAnchor = anchor - c;
    final dist = toAnchor.distance;
    if (dist > 1) {
      final theta = math.atan2(toAnchor.dy, toAnchor.dx);
      final edgePt = Offset(
        c.dx + math.cos(theta) * rx * 0.95,
        c.dy + math.sin(theta) * ry * 0.95,
      );
      final minDim = math.min(b.w, b.h);
      final n = b.trailCount.clamp(1, 8);
      for (var i = 0; i < n; i++) {
        final frac = n == 1 ? 0.6 : 0.35 + 0.55 * (i / (n - 1));
        final pos = Offset.lerp(edgePt, anchor, frac) ?? edgePt;
        final r = minDim * math.max(0.035, 0.11 - 0.02 * i);
        canvas.drawCircle(pos, r, fillPaint);
        canvas.drawCircle(pos, r, borderPaint);
      }
    }
  }

  /// Draggable tail-anchor handle (constant screen size via 1/vp.scale).
  void paintTailHandle(Canvas canvas, BalloonSpec b) {
    final r = 9 / (vp.scale <= 0 ? 1 : vp.scale);
    final a = b.tailAnchor;
    final fill = Paint()
      ..color = _kHandle
      ..style = PaintingStyle.fill;
    final ring = Paint()
      ..color = const Color(0xFF101014)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 / (vp.scale <= 0 ? 1 : vp.scale);
    canvas.drawCircle(a, r, fill);
    canvas.drawCircle(a, r, ring);
  }

  @override
  bool shouldRepaint(covariant BalloonsPainter old) {
    if (old.showHandles != showHandles ||
        old.selectedId != selectedId ||
        old.balloons.length != balloons.length) {
      return true;
    }
    for (var i = 0; i < balloons.length; i++) {
      final a = old.balloons[i];
      final b = balloons[i];
      if (a.id != b.id ||
          a.type != b.type ||
          a.x != b.x ||
          a.y != b.y ||
          a.w != b.w ||
          a.h != b.h ||
          a.tailX != b.tailX ||
          a.tailY != b.tailY ||
          a.tailWidth != b.tailWidth ||
          a.onTop != b.onTop ||
          a.trailCount != b.trailCount ||
          a.fillHex != b.fillHex ||
          a.borderHex != b.borderHex ||
          a.borderWidth != b.borderWidth) {
        return true;
      }
    }
    return false;
  }
}

/// Paints one balloon (body + tail + selection handles) in **page space**
/// (no viewport transform applied) — used by the unified top-object painter
/// so balloons and text interleave by z-order.
void paintBalloonBody(
  Canvas canvas,
  BalloonSpec b, {
  required CanvasViewport vp,
  String? selectedId,
  bool showHandles = false,
}) {
  BalloonsPainter(
    balloons: <BalloonSpec>[b],
    vp: vp,
    selectedId: selectedId,
    showHandles: showHandles,
  ).paintBalloon(canvas, b);
}