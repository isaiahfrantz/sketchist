import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'balloons.dart';
import 'bridge/selection.dart';
import 'raster.dart';
import 'text_fields.dart';
import 'viewport.dart';

/// Crisp GIMP-inspired tool icon widget: renders custom vector glyphs for the
/// mouse-pointer Select tool and block Eraser, and non-duplicate Material icons
/// for all other tools so every tool is unmistakable on the toolbar and cursor.
class ToolGlyph extends StatelessWidget {
  const ToolGlyph(
    this.toolKey, {
    super.key,
    this.size = 20,
    this.color,
  });

  final String toolKey;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? IconTheme.of(context).color ?? const Color(0xFF101014);
    if (toolKey == 'select') {
      return CustomPaint(
        size: Size.square(size),
        painter: _PointerArrowPainter(c),
      );
    }
    if (toolKey == 'core.eraser') {
      return CustomPaint(
        size: Size.square(size),
        painter: _EraserGlyphPainter(c),
      );
    }
    if (toolKey == 'core.pen') {
      return CustomPaint(
        size: Size.square(size),
        painter: _ClickPenGlyphPainter(c),
      );
    }
    if (toolKey == 'balloon.speech') {
      return CustomPaint(
        size: Size.square(size),
        painter: _SpeechBalloonGlyphPainter(c),
      );
    }
    if (toolKey == 'balloon.thought') {
      return CustomPaint(
        size: Size.square(size),
        painter: _ThoughtCloudGlyphPainter(c),
      );
    }
    if (toolKey == 'text-ibar') {
      return CustomPaint(
        size: Size.square(size),
        painter: _ITextBarGlyphPainter(c),
      );
    }
    return Icon(gimpToolIcon(toolKey), size: size, color: c);
  }
}

/// GIMP-aligned icon mapping for CORE_PACK + mode tools (zero duplicates).
IconData gimpToolIcon(String id) => switch (id) {
      'core.pen' => Icons.history_edu, // GIMP Ink nib
      'core.pencil' => Icons.edit, // GIMP Pencil
      'core.brush' => Icons.brush, // GIMP Paintbrush
      'core.flatbrush' => Icons.format_paint, // Flat / chisel brush
      'core.airbrush' => Icons.air, // GIMP Airbrush
      'core.pastel' => Icons.gesture, // Soft pastel
      'core.chalk' => Icons.texture, // Grainy chalk
      'core.smudge' => Icons.touch_app, // GIMP Smudge finger
      'core.stamp' => Icons.approval, // GIMP Clone / Stamp
      'fill' => Icons.format_color_fill, // GIMP Bucket Fill
      'eyedropper' => Icons.colorize, // GIMP Color Picker
      'magic' => Icons.auto_fix_high, // GIMP Fuzzy / Magic Select
      'cellEdit' => Icons.open_with, // Move / edit cells
      _ => Icons.create,
    };

/// Speech-bubble tool glyph: white balloon with a tapered tail, dark outline.
class _SpeechBalloonGlyphPainter extends CustomPainter {
  const _SpeechBalloonGlyphPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final fill = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeJoin = StrokeJoin.round;
    final tail = Path()
      ..moveTo(w * 0.32, h * 0.58)
      ..lineTo(w * 0.24, h * 0.96)
      ..lineTo(w * 0.56, h * 0.64)
      ..close();
    canvas.drawPath(tail, fill);
    canvas.drawPath(tail, stroke);
    final body = Rect.fromLTWH(w * 0.08, h * 0.06, w * 0.84, h * 0.60);
    canvas.drawOval(body, fill);
    canvas.drawOval(body, stroke);
  }

  @override
  bool shouldRepaint(_SpeechBalloonGlyphPainter old) => old.color != color;
}

/// Thought-bubble tool glyph: soft scalloped cloud + two trail dots.
class _ThoughtCloudGlyphPainter extends CustomPainter {
  const _ThoughtCloudGlyphPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final fill = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeJoin = StrokeJoin.round;
    final c = Offset(w * 0.5, h * 0.40);
    var cloud = Path()
      ..addOval(Rect.fromCenter(
          center: c, width: w * 0.62, height: h * 0.44));
    for (var i = 0; i < 8; i++) {
      final theta = (i / 8) * 2 * math.pi;
      final lc = Offset(
        c.dx + math.cos(theta) * w * 0.26,
        c.dy + math.sin(theta) * h * 0.18,
      );
      cloud = Path.combine(
        PathOperation.union,
        cloud,
        Path()
          ..addOval(Rect.fromCircle(
              center: lc, radius: math.min(w, h) * (i.isEven ? 0.17 : 0.13))),
      );
    }
    canvas.drawPath(cloud, fill);
    canvas.drawPath(cloud, stroke);
    canvas.drawCircle(Offset(w * 0.42, h * 0.78), math.min(w, h) * 0.09, fill);
    canvas.drawCircle(Offset(w * 0.42, h * 0.78), math.min(w, h) * 0.09, stroke);
    canvas.drawCircle(Offset(w * 0.34, h * 0.92), math.min(w, h) * 0.06, fill);
    canvas.drawCircle(Offset(w * 0.34, h * 0.92), math.min(w, h) * 0.06, stroke);
  }

  @override
  bool shouldRepaint(_ThoughtCloudGlyphPainter old) => old.color != color;
}

/// Text-tool glyph: a classic I-beam text-edit bar with top/bottom serifs.
class _ITextBarGlyphPainter extends CustomPainter {
  const _ITextBarGlyphPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;
    // Vertical stem (top-center tip aligns with the cursor hotspot).
    canvas.drawLine(Offset(w * 0.5, h * 0.10), Offset(w * 0.5, h * 0.90), p);
    // Serifs.
    canvas.drawLine(Offset(w * 0.32, h * 0.10), Offset(w * 0.68, h * 0.10), p);
    canvas.drawLine(Offset(w * 0.32, h * 0.90), Offset(w * 0.68, h * 0.90), p);
  }

  @override
  bool shouldRepaint(_ITextBarGlyphPainter old) => old.color != color;
}

/// Classic mouse-pointer arrow whose sharp tip sits at the top-center/top-left
/// active point.
class _PointerArrowPainter extends CustomPainter {
  const _PointerArrowPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    // Tip sits at top-center (w * 0.5, 0) so the active point is always the
    // top point of the icon picture (hover cursor + toolbar match).
    final path = Path()
      ..moveTo(w * 0.50, h * 0.02)
      ..lineTo(w * 0.16, h * 0.78)
      ..lineTo(w * 0.43, h * 0.65)
      ..lineTo(w * 0.54, h * 0.96)
      ..lineTo(w * 0.67, h * 0.90)
      ..lineTo(w * 0.56, h * 0.61)
      ..lineTo(w * 0.85, h * 0.61)
      ..close();
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill,
    );
  }

  @override
  bool shouldRepaint(_PointerArrowPainter old) => old.color != color;
}

/// GIMP-style tilted two-tone block eraser glyph.
class _EraserGlyphPainter extends CustomPainter {
  const _EraserGlyphPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final body = Path()
      ..moveTo(w * 0.50, h * 0.08)
      ..lineTo(w * 0.90, h * 0.44)
      ..lineTo(w * 0.46, h * 0.88)
      ..lineTo(w * 0.10, h * 0.52)
      ..close();
    final sleeve = Path()
      ..moveTo(w * 0.50, h * 0.08)
      ..lineTo(w * 0.90, h * 0.44)
      ..lineTo(w * 0.68, h * 0.66)
      ..lineTo(w * 0.28, h * 0.30)
      ..close();
    canvas.drawPath(
      body,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      sleeve,
      Paint()
        ..color = color.withValues(alpha: 0.75)
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      body,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawLine(
      Offset(w * 0.14, h * 0.90),
      Offset(w * 0.86, h * 0.90),
      Paint()
        ..color = color
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_EraserGlyphPainter old) => old.color != color;
}

/// Retractable click-pen glyph: click plunger button at top-right, pocket clip
/// along the upper barrel, mid grip ring, and tapered ballpoint tip pointing
/// bottom-left.
class _ClickPenGlyphPainter extends CustomPainter {
  const _ClickPenGlyphPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width < size.height ? size.width : size.height;
    final fill = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = (s * 0.08).clamp(1.2, 2.2)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // Rotate 45° clockwise around center so we can draw the click pen upright
    // along the vertical axis: clicker at top, writing tip at bottom.
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.rotate(math.pi / 4);

    // 1. Click plunger button + narrow stem at top
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(0, -s * 0.44), width: s * 0.14, height: s * 0.10),
        Radius.circular(s * 0.03),
      ),
      fill,
    );
    canvas.drawRect(
      Rect.fromCenter(center: Offset(0, -s * 0.36), width: s * 0.08, height: s * 0.07),
      fill,
    );

    // 2. Main cylindrical barrel
    final barrel = RRect.fromRectAndRadius(
      Rect.fromLTRB(-s * 0.12, -s * 0.33, s * 0.12, s * 0.24),
      Radius.circular(s * 0.04),
    );
    canvas.drawRRect(barrel, stroke);

    // Grip band / barrel seam near lower third
    canvas.drawLine(
      Offset(-s * 0.12, s * 0.08),
      Offset(s * 0.12, s * 0.08),
      stroke,
    );

    // 3. Pocket clip on the right side of the upper barrel
    final clip = Path()
      ..moveTo(s * 0.12, -s * 0.27)
      ..lineTo(s * 0.22, -s * 0.23)
      ..lineTo(s * 0.22, s * 0.02)
      ..lineTo(s * 0.16, s * 0.04);
    canvas.drawPath(clip, stroke);

    // 4. Tapered ballpoint cone + fine tip at bottom
    final cone = Path()
      ..moveTo(-s * 0.12, s * 0.24)
      ..lineTo(s * 0.12, s * 0.24)
      ..lineTo(0, s * 0.48)
      ..close();
    canvas.drawPath(cone, fill);

    canvas.restore();
  }

  @override
  bool shouldRepaint(_ClickPenGlyphPainter old) => old.color != color;
}

/// Renders a book title that scales its font size smoothly down from
/// [maxFontSize] to [minFontSize] when the name is long, then truncates with
/// an ellipsis once it hits [minFontSize].
class AdaptiveBookTitle extends StatelessWidget {
  const AdaptiveBookTitle(
    this.text, {
    super.key,
    this.baseStyle,
    this.maxFontSize = 15,
    this.minFontSize = 10,
    this.maxLines = 2,
  });

  final String text;
  final TextStyle? baseStyle;
  final double maxFontSize;
  final double minFontSize;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final style = baseStyle ??
        Theme.of(context).textTheme.titleSmall ??
        const TextStyle();
    final scaler = MediaQuery.textScalerOf(context);
    final dir = Directionality.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth;
        double chosen = maxFontSize;
        if (maxW.isFinite && maxW > 0 && text.isNotEmpty) {
          chosen = minFontSize;
          for (double sz = maxFontSize; sz >= minFontSize; sz -= 0.5) {
            final tp = TextPainter(
              text: TextSpan(text: text, style: style.copyWith(fontSize: sz)),
              maxLines: maxLines,
              textDirection: dir,
              textScaler: scaler,
            )..layout(maxWidth: maxW);
            if (!tp.didExceedMaxLines && tp.width <= maxW + 0.5) {
              chosen = sz;
              break;
            }
          }
        }
        return Text(
          text,
          style: style.copyWith(fontSize: chosen),
          maxLines: maxLines,
          overflow: TextOverflow.ellipsis,
        );
      },
    );
  }
}

/// Floating hover cursor painted inside the canvas Stack: renders the active
/// tool's icon with its **top point** aligned directly to [position] and a
/// light halo so it remains visible over both white paper and pitch-black ink.
class ToolHoverCursor extends StatelessWidget {
  const ToolHoverCursor({
    super.key,
    required this.toolKey,
    required this.position,
    this.size = 24,
    this.dotColor = const Color(0xFF101014),
  });

  final String toolKey;
  final Offset position;
  final double size;

  /// Colour of the tiny active-point dot (the current tool's colour).
  final Color dotColor;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: position.dx - size / 2,
      top: position.dy,
      child: IgnorePointer(
        child: SizedBox(
          width: size,
          height: size,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // Subtle white halo behind Material icons so dark glyphs stay
              // crisp over black comic ink.
              if (toolKey != 'select' && toolKey != 'core.eraser')
                for (final d in const [
                  Offset(-1, 0),
                  Offset(1, 0),
                  Offset(0, -1),
                  Offset(0, 1),
                ])
                  Positioned(
                    left: d.dx,
                    top: d.dy,
                    child: ToolGlyph(toolKey, size: size, color: Colors.white),
                  ),
              ToolGlyph(toolKey, size: size, color: const Color(0xFF101014)),
              // Exact top-point hotspot indicator: a very small dot in the
              // current tool's colour marks the active point on screen.
              Positioned(
                left: size / 2 - 2,
                top: -2,
                child: Container(
                  key: const Key('tool-hover-dot'),
                  width: 4,
                  height: 4,
                  decoration: BoxDecoration(
                    color: dotColor,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 0.8),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Top-right black quarter-circle handle (with a thin white outline so it stays
/// visible over dark or full-black pages) that reveals the autohidden toolbar.
/// Left-edge tap handle that temporarily shows the pages panel while the
/// toolbar auto-hide option is on (mirrors [AutoHideCornerHandle]).
class AutoHideEdgeHandle extends StatelessWidget {
  const AutoHideEdgeHandle({
    super.key,
    required this.onTap,
  });

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Positioned(
      left: 0,
      top: 0,
      bottom: 0,
      child: Align(
        alignment: Alignment.centerLeft,
        child: Semantics(
          button: true,
          label: 'Show pages panel',
          child: Tooltip(
            message: 'Show pages panel',
            child: GestureDetector(
              key: const Key('sidebar-autohide-handle'),
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: Container(
                width: 12,
                height: 72,
                decoration: BoxDecoration(
                  color: cs.surfaceContainer,
                  borderRadius: const BorderRadius.horizontal(
                    right: Radius.circular(6),
                  ),
                  border: Border.all(color: cs.outlineVariant),
                ),
                child: Icon(Icons.chevron_right, size: 14, color: cs.primary),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class AutoHideCornerHandle extends StatelessWidget {
  const AutoHideCornerHandle({
    super.key,
    required this.onTap,
  });

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 0,
      right: 0,
      child: Semantics(
        button: true,
        label: 'Show toolbar',
        child: Tooltip(
          message: 'Show toolbar',
          child: GestureDetector(
            key: const Key('toolbar-autohide-handle'),
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: const SizedBox(
              width: 44,
              height: 44,
              child: CustomPaint(
                painter: _QuarterCircleHandlePainter(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QuarterCircleHandlePainter extends CustomPainter {
  const _QuarterCircleHandlePainter();

  @override
  void paint(Canvas canvas, Size size) {
    const r = 30.0;
    final center = Offset(size.width, 0);
    final rect = Rect.fromCircle(center: center, radius: r);
    final fillPath = Path()
      ..moveTo(center.dx, center.dy)
      ..lineTo(center.dx - r, center.dy)
      ..arcTo(rect, math.pi, -math.pi / 2, false)
      ..close();
    canvas.drawPath(
      fillPath,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.fill,
    );
    // Very thin white outline along the visible arc so it stands out on
    // full-black / dark comic pages.
    canvas.drawArc(
      rect,
      math.pi / 2,
      math.pi / 2,
      false,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(_QuarterCircleHandlePainter old) => false;
}

/// Narrow vertical divider rail between the left page-thumbnail panel and the
/// drawing area, carrying a small left/right triangle button to collapse or
/// expand the thumbnail sidebar.
class SidebarCollapseRail extends StatelessWidget {
  const SidebarCollapseRail({
    super.key,
    required this.expanded,
    required this.onToggle,
  });

  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: expanded ? 'Collapse pages panel' : 'Expand pages panel',
      child: Tooltip(
        message: expanded ? 'Hide pages panel' : 'Show pages panel',
        child: GestureDetector(
          key: const Key('sidebar-collapse-rail'),
          behavior: HitTestBehavior.opaque,
          onTap: onToggle,
          child: SizedBox(
            width: 16,
            child: Stack(
              alignment: Alignment.center,
              children: [
                // Narrow vertical line spanning full height.
                Positioned.fill(
                  child: Center(
                    child: Container(
                      width: 1,
                      color: cs.outlineVariant,
                    ),
                  ),
                ),
                // Small triangle/play toggle button: points left when shown,
                // points right when collapsed against the left edge.
                Container(
                  width: 16,
                  height: 44,
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest,
                    border: Border.all(color: cs.outlineVariant, width: 1),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Center(
                    child: Transform.flip(
                      flipX: expanded,
                      child: Icon(
                        Icons.play_arrow,
                        key: ValueKey<String>(
                            expanded ? 'sidebar-tri-left' : 'sidebar-tri-right'),
                        size: 13,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Page thumbnail item for the left sidebar: paints a miniature live/cached
/// preview of the page (paper sheet + raster tiles + cell borders) with a
/// collapsible list of that page's cells directly underneath.
class PageThumbnailCard extends StatelessWidget {
  const PageThumbnailCard({
    super.key,
    required this.pageId,
    required this.selected,
    required this.canDelete,
    required this.pageW,
    required this.pageH,
    required this.tileSize,
    required this.borders,
    required this.cellIds,
    required this.cellsExpanded,
    required this.selectedCellId,
    required this.vertexEdit,
    this.liveTiles,
    this.cachedThumb,
    this.topBalloons = const [],
    this.topTexts = const [],
    required this.onSelectPage,
    required this.onDeletePage,
    required this.onToggleCells,
    required this.onSelectCell,
    this.onHoverCell,
    required this.onToggleVertexEdit,
    this.onStyleCell,
    required this.onDeleteCell,
    this.balloonIds = const [],
    this.textIds = const [],
    this.childTextIds = const <String>{},
    this.textParentOf = const <String, String>{},
    this.selectedTopId,
    this.onSelectTop,
    this.onHoverTop,
    this.onStyleTop,
    this.onDeleteTop,
  });

  final String pageId;
  final bool selected;
  final bool canDelete;
  final double pageW;
  final double pageH;
  final int tileSize;
  final List<List<Offset>> borders;
  final List<String> cellIds;
  final bool cellsExpanded;
  final String? selectedCellId;
  final bool vertexEdit;
  final TileImages? liveTiles;
  final ui.Image? cachedThumb;
  final VoidCallback onSelectPage;
  final VoidCallback onDeletePage;
  final VoidCallback onToggleCells;
  final ValueChanged<String> onSelectCell;
  final ValueChanged<String?>? onHoverCell;
  final VoidCallback onToggleVertexEdit;
  final ValueChanged<String>? onStyleCell;
  final ValueChanged<String> onDeleteCell;

  /// Lettering top objects on this page (balloons first, then text fields) so
  /// the thumbnail shows bubbles/text too, not just ink + cell borders.
  final List<BalloonSpec> topBalloons;
  final List<TextFieldSpec> topTexts;

  /// Top objects (balloons / text fields) on this page, listed like cells so
  /// their border / on-top / gutter can be tuned from the sidebar.
  final List<String> balloonIds;
  final List<String> textIds;

  /// child text-field id -> its balloon's id, for sidebar interleaving: each
  /// balloon row is followed by ITS OWN child rows before the next balloon.
  final Map<String, String> textParentOf;

  /// Ids of the text fields attached to a balloon (`parent` set): their rows
  /// indent so the sidebar shows they belong to a balloon.
  final Set<String> childTextIds;
  final String? selectedTopId;
  final void Function(String kind, String id)? onSelectTop;
  final void Function(String? id)? onHoverTop;
  final void Function(String kind, String id)? onStyleTop;
  final void Function(String kind, String id)? onDeleteTop;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: ValueKey<String>('page-thumb-$pageId'),
            borderRadius: BorderRadius.circular(6),
            onTap: selected ? null : onSelectPage,
            child: Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: selected
                    ? cs.primaryContainer.withValues(alpha: 0.35)
                    : cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: selected ? cs.primary : cs.outlineVariant,
                  width: selected ? 2 : 1,
                ),
              ),
              child: Column(
                children: [
                  AspectRatio(
                    aspectRatio: pageW / pageH,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: CustomPaint(
                        painter: _PageThumbPainter(
                            topBalloons: topBalloons,
                            topTexts: topTexts,
                          pageW: pageW,
                          pageH: pageH,
                          tileSize: tileSize,
                          liveTiles: liveTiles,
                          cachedThumb: cachedThumb,
                          borders: borders,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          pageId,
                          style: Theme.of(context).textTheme.labelSmall,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (canDelete)
                        IconButton(
                          tooltip: 'Delete $pageId',
                          icon: const Icon(Icons.close, size: 15),
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(
                            minWidth: 28,
                            minHeight: 28,
                          ),
                          onPressed: onDeletePage,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (cellIds.isNotEmpty) ...[
            InkWell(
              key: ValueKey<String>('cells-toggle-$pageId'),
              onTap: onToggleCells,
              borderRadius: BorderRadius.circular(4),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Row(
                  children: [
                    Icon(
                      cellsExpanded ? Icons.expand_more : Icons.chevron_right,
                      size: 16,
                      color: cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 2),
                    Expanded(
                      child: Text(
                        'Cells (${cellIds.length})',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (cellsExpanded)
              Padding(
                padding: const EdgeInsets.only(left: 10),
                child: Column(
                  children: [
                    for (final cid in cellIds)
                      _CellSidebarRow(
                        cellId: cid,
                        selected: selected && selectedCellId == cid,
                        vertexEdit:
                            selected && selectedCellId == cid && vertexEdit,
                        onTap: () => onSelectCell(cid),
                        onHover: onHoverCell,
                        onToggleVertexEdit: onToggleVertexEdit,
                        onStyle: onStyleCell == null
                            ? null
                            : () => onStyleCell!(cid),
                        onDelete: () => onDeleteCell(cid),
                      ),
                  ],
                ),
              ),
          ],
            if (balloonIds.isNotEmpty || textIds.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 10, top: 4),
                child: Column(
                  // Interleaved ownership order: each balloon is followed by
                  // its own indented children before the next balloon; orphaned
                  // children and free-standing fields trail behind.
                  children: [
                    for (final bid in balloonIds) ...[
                      _TopSidebarRow(
                        rowKey: ValueKey('top-row-$bid'),
                        icon: Icons.chat_bubble_outline,
                        label: 'Balloon',
                        selected: selected && selectedTopId == bid,
                        onTap: onSelectTop == null
                            ? null
                            : () => onSelectTop!('balloon', bid),
                        onHover: onHoverTop,
                        onStyle: onStyleTop == null
                            ? null
                            : () => onStyleTop!('balloon', bid),
                        onDelete: onDeleteTop == null
                            ? null
                            : () => onDeleteTop!('balloon', bid),
                      ),
                      for (final tid in textIds)
                        if (textParentOf[tid] == bid)
                          _topTextRow(tid, true),
                    ],
                    for (final tid in textIds)
                      if (childTextIds.contains(tid) &&
                          !balloonIds.contains(textParentOf[tid]))
                        _topTextRow(tid, true),
                    for (final tid in textIds)
                      if (!childTextIds.contains(tid)) _topTextRow(tid, false),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  _TopSidebarRow _topTextRow(String tid, bool indented) => _TopSidebarRow(
        rowKey: ValueKey('top-row-$tid'),
        icon: Icons.title,
        label: 'Text',
        indented: indented,
        selected: selected && selectedTopId == tid,
        onTap:
            onSelectTop == null ? null : () => onSelectTop!('text', tid),
        onHover: onHoverTop,
        onStyle:
            onStyleTop == null ? null : () => onStyleTop!('text', tid),
        onDelete:
            onDeleteTop == null ? null : () => onDeleteTop!('text', tid),
      );
}

/// Sidebar row for a top object (balloon / text field): hover highlights its
/// border blue on the canvas; tap selects; the brush/delete buttons open the
/// style dialog and delete, mirroring the cell rows.
class _TopSidebarRow extends StatelessWidget {
  const _TopSidebarRow({
    required this.rowKey,
    required this.icon,
    required this.label,
    required this.selected,
    this.onTap,
    this.onHover,
    this.onStyle,
    this.onDelete,
    this.indented = false,
  });

  final Key rowKey;
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final void Function(String? id)? onHover;
  final VoidCallback? onStyle;
  final VoidCallback? onDelete;

  /// True for balloon-child text fields: the row indents to show the object
  /// belongs to a balloon rather than living free on the page.
  final bool indented;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final id = (rowKey as ValueKey<String>).value
        .replaceFirst('top-row-', '');
    return MouseRegion(
      onEnter: (_) => onHover?.call(id),
      onExit: (_) => onHover?.call(null),
      child: InkWell(
        key: rowKey,
        onTap: onTap,
        borderRadius: BorderRadius.circular(4),
        child: Container(
          padding: EdgeInsets.only(
            left: indented ? 20 : 4,
            right: 4,
            top: 2,
            bottom: 2,
          ),
          decoration: BoxDecoration(
            color: selected
                ? cs.primaryContainer.withValues(alpha: 0.35)
                : null,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Row(
            children: [
              Icon(icon, size: 14, color: cs.onSurfaceVariant),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ),
              if (onStyle != null)
                IconButton(
                  key: ValueKey('top-style-$id'),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                  tooltip: 'Style $label',
                  icon: const Icon(Icons.format_color_fill, size: 14),
                  onPressed: onStyle,
                ),
              if (onDelete != null)
                IconButton(
                  key: ValueKey('top-delete-$id'),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                  tooltip: 'Delete $label',
                  icon: const Icon(Icons.delete_outline, size: 14),
                  onPressed: onDelete,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CellSidebarRow extends StatelessWidget {
  const _CellSidebarRow({
    required this.cellId,
    required this.selected,
    required this.vertexEdit,
    required this.onTap,
    this.onHover,
    required this.onToggleVertexEdit,
    this.onStyle,
    required this.onDelete,
  });

  final String cellId;
  final bool selected;
  final bool vertexEdit;
  final VoidCallback onTap;
  final ValueChanged<String?>? onHover;
  final VoidCallback onToggleVertexEdit;
  final VoidCallback? onStyle;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return MouseRegion(
      onEnter: (_) => onHover?.call(cellId),
      onExit: (_) => onHover?.call(null),
      child: Material(
        color: selected
            ? cs.secondaryContainer.withValues(alpha: 0.7)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(4),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(4),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.crop_square,
                    size: 13,
                    color: selected ? cs.primary : cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      cellId,
                      style: Theme.of(context).textTheme.bodySmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (!selected)
                    IconButton(
                      tooltip: 'Delete $cellId',
                      icon: const Icon(Icons.delete_outline, size: 15),
                      padding: EdgeInsets.zero,
                      visualDensity: VisualDensity.compact,
                      style: const ButtonStyle(
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      constraints:
                          const BoxConstraints(minWidth: 24, minHeight: 24),
                      onPressed: onDelete,
                    ),
                ],
              ),
              if (selected)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      IconButton(
                        tooltip: vertexEdit
                            ? 'Done editing vertices'
                            : 'Edit vertices of $cellId',
                        icon: Icon(
                          vertexEdit ? Icons.check : Icons.edit_attributes,
                          size: 15,
                        ),
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        style: const ButtonStyle(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        constraints:
                            const BoxConstraints(minWidth: 26, minHeight: 26),
                        onPressed: onToggleVertexEdit,
                      ),
                      if (onStyle != null)
                        IconButton(
                          tooltip: 'Style $cellId',
                          icon: const Icon(Icons.tune, size: 15),
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                          style: const ButtonStyle(
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          constraints:
                              const BoxConstraints(minWidth: 26, minHeight: 26),
                          onPressed: onStyle,
                        ),
                      IconButton(
                        tooltip: 'Delete $cellId',
                        icon: const Icon(Icons.delete_outline, size: 15),
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        style: const ButtonStyle(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        constraints:
                            const BoxConstraints(minWidth: 26, minHeight: 26),
                        onPressed: onDelete,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        ),
      ),
    );
  }
}

class _PageThumbPainter extends CustomPainter {
  _PageThumbPainter({
    required this.pageW,
    required this.pageH,
    required this.tileSize,
    required this.liveTiles,
    required this.cachedThumb,
    required this.borders,
    this.topBalloons = const [],
    this.topTexts = const [],
  }) : super(repaint: liveTiles?.notifier);

  /// Identity viewport: the lettering painters take a vp only for handle
  /// sizing; unselected drawing uses pure page-space geometry.
  static final CanvasViewport _thumbVp = CanvasViewport();

  final double pageW;
  final double pageH;
  final int tileSize;
  final TileImages? liveTiles;
  final ui.Image? cachedThumb;
  final List<List<Offset>> borders;
  final List<BalloonSpec> topBalloons;
  final List<TextFieldSpec> topTexts;

  static final Paint _imgPaint = Paint()..filterQuality = FilterQuality.low;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    // Paper sheet background
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFF4F1EA),
    );
    final sx = size.width / pageW;
    final sy = size.height / pageH;
    final cached = cachedThumb;
    if (liveTiles != null) {
      canvas.save();
      canvas.scale(sx, sy);
      final step = tileSize.toDouble();
      liveTiles!.loaded.forEach((key, img) {
        final tx = key & 0xffff;
        final ty = (key >> 16) & 0xffff;
        canvas.drawImage(img, Offset(tx * step, ty * step), _imgPaint);
      });
      canvas.restore();
    } else if (cached != null) {
      canvas.drawImageRect(
        cached,
        Rect.fromLTWH(0, 0, cached.width.toDouble(), cached.height.toDouble()),
        Offset.zero & size,
        _imgPaint,
      );
    }
    if (topBalloons.isNotEmpty || topTexts.isNotEmpty) {
      canvas.save();
      canvas.scale(sx, sy);
      for (final b in topBalloons) {
        paintBalloonBody(canvas, b, vp: _thumbVp);
      }
      for (final t in topTexts) {
        paintTextFieldBody(canvas, t, vp: _thumbVp);
      }
      canvas.restore();
    }
    if (borders.isNotEmpty) {
      canvas.save();
      canvas.scale(sx, sy);
      final bp = Paint()
        ..color = const Color(0xFF101014)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0 / math.max(sx, 0.001);
      for (final poly in borders) {
        if (poly.length < 2) continue;
        canvas.drawPath(Path()..addPolygon(poly, true), bp);
      }
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PageThumbPainter old) =>
      old.liveTiles != liveTiles ||
      old.cachedThumb != cachedThumb ||
      old.borders != borders ||
      old.topBalloons.length != topBalloons.length ||
      old.topTexts.length != topTexts.length;
}

/// Snapshot the active page's raster tiles into a small thumbnail [ui.Image]
/// when switching pages so non-active pages retain their visual preview.
Future<ui.Image?> capturePageThumbnail({
  required TileImages tiles,
  required double pageW,
  required double pageH,
  required int tileSize,
  int thumbW = 120,
}) async {
  if (tiles.loaded.isEmpty) return null;
  final thumbH = (thumbW * (pageH / pageW)).round().clamp(1, 320);
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  final sx = thumbW / pageW;
  final sy = thumbH / pageH;
  canvas.scale(sx, sy);
  final step = tileSize.toDouble();
  final paint = Paint()..filterQuality = FilterQuality.low;
  tiles.loaded.forEach((key, img) {
    final tx = key & 0xffff;
    final ty = (key >> 16) & 0xffff;
    canvas.drawImage(img, Offset(tx * step, ty * step), paint);
  });
  final pic = rec.endRecording();
  try {
    return await pic.toImage(thumbW, thumbH);
  } finally {
    pic.dispose();
  }
}

/// Format a book's page count for the bookshelf front page ("1 page", "3 pages").
String formatPageCount(int count) => count == 1 ? '1 page' : '$count pages';

/// Lightweight pure-Dart parser turning stored cell JSON into page-space
/// outline polylines for bookshelf cover thumbnails (works without FFI).
List<List<Offset>> cellOutlinesFromJson(List<String> cellJson) {
  final out = <List<Offset>>[];
  for (final raw in cellJson) {
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final shape = map['shape'] as Map<String, dynamic>?;
      if (shape == null) continue;
      final kind = shape['kind'] as String? ?? 'rect';
      final pts = <Offset>[];
      final flat = shape['points'];
      if (flat is List && flat.length >= 4) {
        for (var i = 0; i + 1 < flat.length; i += 2) {
          pts.add(Offset(
            (flat[i] as num).toDouble(),
            (flat[i + 1] as num).toDouble(),
          ));
        }
      } else if (shape['x'] != null) {
        final x = (shape['x'] as num).toDouble();
        final y = (shape['y'] as num).toDouble();
        final w = (shape['w'] as num).toDouble();
        final h = (shape['h'] as num).toDouble();
        pts.addAll([Offset(x, y), Offset(x + w, y + h)]);
      }
      if (pts.length < 2) continue;
      if (kind == 'rect') {
        final r = Rect.fromPoints(pts[0], pts[1]);
        out.add([r.topLeft, r.topRight, r.bottomRight, r.bottomLeft]);
      } else if (kind == 'ellipse') {
        final r = Rect.fromPoints(pts[0], pts[1]);
        final c = r.center;
        final rx = r.width / 2;
        final ry = r.height / 2;
        out.add([
          for (var i = 0; i < 24; i++)
            Offset(
              c.dx + rx * math.cos(2 * math.pi * i / 24),
              c.dy + ry * math.sin(2 * math.pi * i / 24),
            ),
        ]);
      } else if (pts.length >= 3) {
        out.add(pts);
      }
    } catch (_) {
      // skip malformed cell json
    }
  }
  return out;
}

/// Miniature preview of a book's first page for the bookshelf front page:
/// renders the cream paper sheet, first-page raster artwork (if any), and
/// panel borders at page aspect ratio.
class BookCoverThumbnail extends StatelessWidget {
  const BookCoverThumbnail({
    super.key,
    required this.hasPages,
    this.pageW = 1600,
    this.pageH = 2200,
    this.rasterThumb,
    this.borders = const [],
  });

  final bool hasPages;
  final double pageW;
  final double pageH;
  final ui.Image? rasterThumb;
  final List<List<Offset>> borders;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: 56,
      height: 77,
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: cs.outlineVariant, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.14),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: hasPages
            ? CustomPaint(
                painter: _PageThumbPainter(
                  pageW: pageW,
                  pageH: pageH,
                  tileSize: 256,
                  liveTiles: null,
                  cachedThumb: rasterThumb,
                  borders: borders,
                ),
              )
            : Center(
                child: Icon(
                  Icons.menu_book_outlined,
                  size: 22,
                  color: cs.onSurfaceVariant,
                ),
              ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Floating pasted object with interactive move / resize / rotate handles
// ---------------------------------------------------------------------------

enum FloatingPasteHandle {
  move,
  topLeft,
  topRight,
  bottomLeft,
  bottomRight,
  top,
  bottom,
  left,
  right,
  rotate,
}

class FloatingPaste {
  FloatingPaste({
    required this.clip,
    required this.rect,
    this.image,
    this.rotation = 0,
    this.flipH = false,
    this.flipV = false,
  });

  final ClipDto clip;
  ui.Image? image;
  Rect rect;
  double rotation;
  bool flipH;
  bool flipV;

  void dispose() {
    image?.dispose();
    image = null;
  }
}

/// Decode a straight-alpha [ClipDto] into a premultiplied RGBA8888 [ui.Image]
/// for smooth 60 fps live transform previews.
Future<ui.Image?> decodeClipImage(ClipDto clip) async {
  final w = clip.width;
  final h = clip.height;
  if (w <= 0 || h <= 0 || clip.data.length != w * h * 4) return null;
  final data = clip.data;
  final premul = await Isolate.run(() {
    final out = Uint8List(data.length);
    for (var i = 0; i < data.length; i += 4) {
      final a = data[i + 3];
      out[i] = (data[i] * a + 127) ~/ 255;
      out[i + 1] = (data[i + 1] * a + 127) ~/ 255;
      out[i + 2] = (data[i + 2] * a + 127) ~/ 255;
      out[i + 3] = a;
    }
    return out;
  }, debugName: 'sketchist-clip-premultiply');
  final c = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    premul,
    w,
    h,
    ui.PixelFormat.rgba8888,
    c.complete,
  );
  return c.future;
}

/// Transform a page-space point into [fp]'s unrotated local space (centered at
/// [fp.rect.center]).
Offset floatingToLocal(FloatingPaste fp, Offset pagePt) {
  final d = pagePt - fp.rect.center;
  final cos = math.cos(-fp.rotation);
  final sin = math.sin(-fp.rotation);
  return Offset(d.dx * cos - d.dy * sin, d.dx * sin + d.dy * cos);
}

/// Transform a point from [fp]'s unrotated local space back to page space.
Offset floatingToPage(FloatingPaste fp, Offset localPt) {
  final cos = math.cos(fp.rotation);
  final sin = math.sin(fp.rotation);
  return fp.rect.center +
      Offset(
        localPt.dx * cos - localPt.dy * sin,
        localPt.dx * sin + localPt.dy * cos,
      );
}

/// Hit-test [fp]'s rotation knob, 4 corners, 4 edge midpoints, and interior
/// move region in screen coordinates (handles keep constant ~14 px hit radius).
FloatingPasteHandle? hitTestFloatingPaste(
  FloatingPaste fp,
  CanvasViewport vp,
  Offset localScreenPos,
) {
  final s = vp.scale <= 0 ? 1.0 : vp.scale;
  final pagePt = vp.screenToPage(localScreenPos);
  final local = floatingToLocal(fp, pagePt);
  final hw = fp.rect.width / 2;
  final hh = fp.rect.height / 2;
  final hitR = 16.0 / s;
  final knobY = -hh - 26.0 / s;
  if ((local - Offset(0, knobY)).distance <= hitR) {
    return FloatingPasteHandle.rotate;
  }
  // On very small pasted objects, grabbing the dead center should move the
  // object rather than accidentally catching a corner resize handle.
  final smallBox = hw < hitR || hh < hitR;
  if (smallBox && local.dx.abs() <= math.max(hw * 0.5, 4.0 / s) &&
      local.dy.abs() <= math.max(hh * 0.5, 4.0 / s)) {
    return FloatingPasteHandle.move;
  }
  final corners = <(FloatingPasteHandle, Offset)>[
    (FloatingPasteHandle.topLeft, Offset(-hw, -hh)),
    (FloatingPasteHandle.topRight, Offset(hw, -hh)),
    (FloatingPasteHandle.bottomLeft, Offset(-hw, hh)),
    (FloatingPasteHandle.bottomRight, Offset(hw, hh)),
  ];
  for (final (h, p) in corners) {
    if ((local - p).distance <= hitR) return h;
  }
  final edges = <(FloatingPasteHandle, Offset)>[
    (FloatingPasteHandle.top, Offset(0, -hh)),
    (FloatingPasteHandle.bottom, Offset(0, hh)),
    (FloatingPasteHandle.left, Offset(-hw, 0)),
    (FloatingPasteHandle.right, Offset(hw, 0)),
  ];
  for (final (h, p) in edges) {
    if ((local - p).distance <= hitR) return h;
  }
  if (local.dx.abs() <= hw && local.dy.abs() <= hh) {
    return FloatingPasteHandle.move;
  }
  return null;
}

/// Paints a live [FloatingPaste] under [vp] with bounding box, 4 corner resize
/// squares, 4 edge stretch handles, and a top-center rotation knob.
class FloatingPastePainter extends CustomPainter {
  FloatingPastePainter(this.vp, this.paste) : super(repaint: vp);

  final CanvasViewport vp;
  final FloatingPaste paste;

  @override
  void paint(Canvas canvas, Size size) {
    final s = vp.scale <= 0 ? 1.0 : vp.scale;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(vp.offsetX, vp.offsetY);
    if (vp.rotation != 0) canvas.rotate(vp.rotation);
    canvas.scale(s);

    final c = paste.rect.center;
    final hw = paste.rect.width / 2;
    final hh = paste.rect.height / 2;

    canvas.save();
    canvas.translate(c.dx, c.dy);
    if (paste.rotation != 0) canvas.rotate(paste.rotation);

    // Draw pasted artwork preview (with live scale + flip)
    final img = paste.image;
    if (img != null) {
      canvas.save();
      canvas.scale(paste.flipH ? -1.0 : 1.0, paste.flipV ? -1.0 : 1.0);
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        Rect.fromLTRB(-hw, -hh, hw, hh),
        Paint()..filterQuality = FilterQuality.medium,
      );
      canvas.restore();
    }

    // Bounding frame (white halo + blue outline)
    final box = Rect.fromLTRB(-hw, -hh, hw, hh);
    canvas.drawRect(
      box,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0 / s,
    );
    canvas.drawRect(
      box,
      Paint()
        ..color = const Color(0xFF2563EB)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5 / s,
    );

    // Rotation stem + circular knob above top-center
    final knobY = -hh - 26.0 / s;
    canvas.drawLine(
      Offset(0, -hh),
      Offset(0, knobY),
      Paint()
        ..color = const Color(0xFF2563EB)
        ..strokeWidth = 1.5 / s,
    );
    final knobR = 6.0 / s;
    canvas.drawCircle(
      Offset(0, knobY),
      knobR,
      Paint()..color = const Color(0xFF2563EB),
    );
    canvas.drawCircle(
      Offset(0, knobY),
      knobR,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5 / s,
    );

    // 4 corner + 4 edge midpoint square handles
    final hr = 5.0 / s;
    final handleFill = Paint()..color = Colors.white;
    final handleStroke = Paint()
      ..color = const Color(0xFF2563EB)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 / s;
    final pts = <Offset>[
      Offset(-hw, -hh),
      Offset(hw, -hh),
      Offset(-hw, hh),
      Offset(hw, hh),
      Offset(0, -hh),
      Offset(0, hh),
      Offset(-hw, 0),
      Offset(hw, 0),
    ];
    for (final p in pts) {
      final r = Rect.fromCenter(center: p, width: hr * 2, height: hr * 2);
      canvas.drawRect(r, handleFill);
      canvas.drawRect(r, handleStroke);
    }

    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(FloatingPastePainter old) => true;
}

/// Offload the floating-paste pixel loop without sending a [ui.Image] or any
/// other native-resource object between isolates. The closure captures only
/// typed pixel data and primitive transform values.
Future<ClipDto> resampleFloatingPasteAsync(FloatingPaste fp) async {
  final clip = fp.clip;
  // Avoid isolate startup overhead for small clips; large pixel loops are the
  // ones that benefit from moving off the UI isolate.
  if (clip.width * clip.height <= 262144 &&
      fp.rect.width * fp.rect.height <= 1048576) {
    return resampleFloatingPaste(fp);
  }
  final data = clip.data;
  final width = clip.width;
  final height = clip.height;
  final ox = clip.ox;
  final oy = clip.oy;
  final left = fp.rect.left;
  final top = fp.rect.top;
  final right = fp.rect.right;
  final bottom = fp.rect.bottom;
  final rotation = fp.rotation;
  final flipH = fp.flipH;
  final flipV = fp.flipV;
  return Isolate.run(() {
    final snapshot = FloatingPaste(
      clip: ClipDto(
        data: data,
        width: width,
        height: height,
        ox: ox,
        oy: oy,
      ),
      rect: Rect.fromLTRB(left, top, right, bottom),
      rotation: rotation,
      flipH: flipH,
      flipV: flipV,
    );
    return resampleFloatingPaste(snapshot);
  }, debugName: 'sketchist-floating-paste-resample');
}

/// Resample [fp]'s original straight-alpha [ClipDto] into a page-aligned
/// [ClipDto] reflecting its final position, scale, rotation, and flip flags,
/// ready to commit through `selectionBackend.paste(surface, clip, 0, 0)`.
ClipDto resampleFloatingPaste(FloatingPaste fp) {
  final srcW = fp.clip.width;
  final srcH = fp.clip.height;
  final srcData = fp.clip.data;
  final hw = fp.rect.width / 2;
  final hh = fp.rect.height / 2;
  // Compute page-space AABB of the 4 rotated corners
  final corners = <Offset>[
    floatingToPage(fp, Offset(-hw, -hh)),
    floatingToPage(fp, Offset(hw, -hh)),
    floatingToPage(fp, Offset(-hw, hh)),
    floatingToPage(fp, Offset(hw, hh)),
  ];
  var minX = corners.first.dx;
  var maxX = corners.first.dx;
  var minY = corners.first.dy;
  var maxY = corners.first.dy;
  for (final c in corners.skip(1)) {
    if (c.dx < minX) minX = c.dx;
    if (c.dx > maxX) maxX = c.dx;
    if (c.dy < minY) minY = c.dy;
    if (c.dy > maxY) maxY = c.dy;
  }
  final ox = minX.floor();
  final oy = minY.floor();
  final dstW = (maxX.ceil() - ox).clamp(1, 8192);
  final dstH = (maxY.ceil() - oy).clamp(1, 8192);
  final out = Uint8List(dstW * dstH * 4);
  if (srcW <= 0 || srcH <= 0 || srcData.length != srcW * srcH * 4) {
    return ClipDto(data: out, width: dstW, height: dstH, ox: ox, oy: oy);
  }
  final rectW = fp.rect.width <= 0 ? 1.0 : fp.rect.width;
  final rectH = fp.rect.height <= 0 ? 1.0 : fp.rect.height;
  final cx = fp.rect.center.dx;
  final cy = fp.rect.center.dy;
  final cos = math.cos(-fp.rotation);
  final sin = math.sin(-fp.rotation);

  for (var y = 0; y < dstH; y++) {
    final py = oy + y + 0.5 - cy;
    for (var x = 0; x < dstW; x++) {
      final px = ox + x + 0.5 - cx;
      final lx = px * cos - py * sin;
      final ly = px * sin + py * cos;
      var u = (lx + hw) / rectW;
      var v = (ly + hh) / rectH;
      if (u < 0 || u >= 1 || v < 0 || v >= 1) continue;
      if (fp.flipH) u = 1.0 - u;
      if (fp.flipV) v = 1.0 - v;
      final sx = (u * srcW).floor().clamp(0, srcW - 1);
      final sy = (v * srcH).floor().clamp(0, srcH - 1);
      final si = (sy * srcW + sx) * 4;
      final di = (y * dstW + x) * 4;
      out[di] = srcData[si];
      out[di + 1] = srcData[si + 1];
      out[di + 2] = srcData[si + 2];
      out[di + 3] = srcData[si + 3];
    }
  }
  return ClipDto(data: out, width: dstW, height: dstH, ox: ox, oy: oy);
}
