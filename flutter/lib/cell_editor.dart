import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'viewport.dart';

/// Shape options offered by the "Add cell" chooser dialog.
enum AddCellShapeKind {
  circle,
  rect,
  triangle,
  trapezoid,
  custom,
  freehand,
}

/// User's confirmed choice from [AddCellDialog].
class AddCellChoice {
  const AddCellChoice(this.kind, {this.pointCount = 4});

  final AddCellShapeKind kind;

  /// Number of points for the trapezoid / N-point polygon option (3..12).
  /// `4` produces a classic trapezoid; other counts produce a regular N-gon.
  final int pointCount;
}

/// Dialog shown when clicking "Add cell": lets the user pick Circle/Oval,
/// Square/Rectangle, Triangle, Trapezoid (with configurable point count),
/// Custom (click-to-place connected segments closed on the start handle), or
/// Freehand (draw closed loop back to the start handle).
class AddCellDialog extends StatefulWidget {
  const AddCellDialog({super.key});

  @override
  State<AddCellDialog> createState() => _AddCellDialogState();
}

class _AddCellDialogState extends State<AddCellDialog> {
  AddCellShapeKind _selected = AddCellShapeKind.rect;
  int _points = 4;

  String _polySubtitle(int n) {
    return switch (n) {
      3 => '3 points (triangle)',
      4 => '4 points (trapezoid)',
      5 => '5 points (pentagon)',
      6 => '6 points (hexagon)',
      7 => '7 points (heptagon)',
      8 => '8 points (octagon)',
      _ => '$n points (polygon)',
    };
  }

  Widget _tile({
    required Key key,
    required AddCellShapeKind kind,
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    final cs = Theme.of(context).colorScheme;
    final active = _selected == kind;
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(8),
      onTap: () => setState(() => _selected = kind),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: active
              ? cs.primaryContainer.withValues(alpha: 0.5)
              : cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: active ? cs.primary : cs.outlineVariant,
            width: active ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(icon, size: 22, color: active ? cs.primary : cs.onSurface),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title, style: Theme.of(context).textTheme.titleSmall),
                  Text(
                    subtitle,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add cell'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _tile(
                key: const Key('add-cell-circle'),
                kind: AddCellShapeKind.circle,
                icon: Icons.circle_outlined,
                title: 'Circle / Oval',
                subtitle: 'Starts as a circle with handles to stretch into an oval',
              ),
              const SizedBox(height: 6),
              _tile(
                key: const Key('add-cell-rect'),
                kind: AddCellShapeKind.rect,
                icon: Icons.crop_square,
                title: 'Square / Rectangle',
                subtitle: '4-corner panel with draggable corners and resize handles',
              ),
              const SizedBox(height: 6),
              _tile(
                key: const Key('add-cell-triangle'),
                kind: AddCellShapeKind.triangle,
                icon: Icons.change_history,
                title: 'Triangle',
                subtitle: '3-point polygon panel',
              ),
              const SizedBox(height: 6),
              _tile(
                key: const Key('add-cell-trapezoid'),
                kind: AddCellShapeKind.trapezoid,
                icon: Icons.hexagon_outlined,
                title: 'Trapezoid / Multi-point',
                subtitle: _polySubtitle(_points),
              ),
              if (_selected == AddCellShapeKind.trapezoid)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
                  child: Row(
                    children: [
                      Text('Points: $_points',
                          style: Theme.of(context).textTheme.labelLarge),
                      Expanded(
                        child: Slider(
                          key: const Key('add-cell-points-slider'),
                          min: 3,
                          max: 12,
                          divisions: 9,
                          value: _points.toDouble(),
                          label: '$_points',
                          onChanged: (v) =>
                              setState(() => _points = v.round().clamp(3, 12)),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 6),
              _tile(
                key: const Key('add-cell-custom'),
                kind: AddCellShapeKind.custom,
                icon: Icons.polyline,
                title: 'Custom polygon',
                subtitle:
                    'Click points on the page; click the start handle to close',
              ),
              const SizedBox(height: 6),
              _tile(
                key: const Key('add-cell-freehand'),
                kind: AddCellShapeKind.freehand,
                icon: Icons.gesture,
                title: 'Freehand',
                subtitle:
                    'Draw from the start handle back to it (resize, rotate, flip)',
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('add-cell-confirm'),
          onPressed: () => Navigator.pop(
            context,
            AddCellChoice(_selected, pointCount: _points),
          ),
          child: Text(
            _selected == AddCellShapeKind.custom ||
                    _selected == AddCellShapeKind.freehand
                ? 'Start drawing'
                : 'Add',
          ),
        ),
      ],
    );
  }
}

/// Build the initial `(kind, flatPoints)` in page coordinates for any preset
/// shape selected in [AddCellDialog].
(String, List<double>) buildPresetCellShape(
  AddCellChoice choice, {
  required double pageW,
  required double pageH,
  required int existingCount,
}) {
  // Place near page center with a gentle cascade so repeated adds stay distinct.
  final shift = (existingCount % 6) * 32.0;
  final cx = (pageW * 0.5 + shift - 64).clamp(260.0, pageW - 260.0);
  final cy = (pageH * 0.42 + shift - 64).clamp(260.0, pageH - 260.0);
  const half = 220.0;

  switch (choice.kind) {
    case AddCellShapeKind.circle:
      return (
        'ellipse',
        [cx - half, cy - half, cx + half, cy + half],
      );
    case AddCellShapeKind.rect:
      return (
        'rect',
        [cx - half, cy - half * 0.85, cx + half, cy + half * 0.85],
      );
    case AddCellShapeKind.triangle:
      return (
        'polygon',
        [
          cx,
          cy - half,
          cx + half,
          cy + half * 0.85,
          cx - half,
          cy + half * 0.85,
        ],
      );
    case AddCellShapeKind.trapezoid:
      final n = choice.pointCount.clamp(3, 12);
      if (n == 4) {
        // Classic comic trapezoid: narrower top edge, wider base.
        return (
          'polygon',
          [
            cx - half * 0.65,
            cy - half * 0.8,
            cx + half * 0.65,
            cy - half * 0.8,
            cx + half,
            cy + half * 0.8,
            cx - half,
            cy + half * 0.8,
          ],
        );
      }
      final pts = <double>[];
      for (var i = 0; i < n; i++) {
        final angle = -math.pi / 2 + (2 * math.pi * i) / n;
        pts
          ..add(cx + math.cos(angle) * half)
          ..add(cy + math.sin(angle) * half);
      }
      return ('polygon', pts);
    case AddCellShapeKind.custom:
    case AddCellShapeKind.freehand:
      return ('polygon', const []);
  }
}

/// Decimated freehand path so drawn loops stay crisp, compact, and responsive
/// when reforming neighbor cells.
List<Offset> simplifyFreehandPath(
  List<Offset> raw, {
  double minStep = 8.0,
  int maxPoints = 96,
}) {
  if (raw.length <= 3) return List<Offset>.of(raw);
  final out = <Offset>[raw.first];
  for (var i = 1; i < raw.length; i++) {
    if ((raw[i] - out.last).distance >= minStep) {
      out.add(raw[i]);
    }
  }
  // Drop trailing point if it sits essentially on top of the start handle.
  if (out.length > 3 && (out.last - out.first).distance < minStep) {
    out.removeLast();
  }
  if (out.length > maxPoints) {
    final step = out.length / maxPoints;
    return [
      for (var i = 0; i < maxPoints; i++) out[(i * step).floor()],
    ];
  }
  return out;
}

// ---------------------------------------------------------------------------
// Parsed cell model + direct-manipulation geometry helpers
// ---------------------------------------------------------------------------

class ParsedCell {
  const ParsedCell({
    required this.id,
    required this.kind,
    required this.points,
    String? baseKind,
    List<Offset>? basePoints,
    this.borderWidth,
    this.borderColorHex,
    this.gutterEnabled = true,
    this.gutterWidth,
    this.onTop = true,
  })  : baseKind = baseKind ?? kind,
        basePoints = basePoints ?? points;

  final String id;

  /// `'rect' | 'ellipse' | 'polygon' | 'freehand'` (currently displayed shape)
  final String kind;

  /// Raw stored points of displayed shape.
  final List<Offset> points;

  /// Original un-carved shape (`baseShape`), preserved across neighbor reforms
  /// so moving/resizing/rotating/flipping a cell never bakes another cell's
  /// temporary cutout into it.
  final String baseKind;
  final List<Offset> basePoints;
  final double? borderWidth;
  final String? borderColorHex;
  final bool gutterEnabled;
  final double? gutterWidth;
  final bool onTop;

  /// View of this cell using its clean un-carved `baseShape`.
  ParsedCell asBase() => ParsedCell(
        id: id,
        kind: baseKind,
        points: basePoints,
        borderWidth: borderWidth,
        borderColorHex: borderColorHex,
        gutterEnabled: gutterEnabled,
        gutterWidth: gutterWidth,
        onTop: onTop,
      );

  int get layer => gutterEnabled ? 1 : (onTop ? 2 : 0);

  /// True for shapes whose individual vertices can be dragged (`rect`, `polygon`).
  /// False for `freehand` (resize/rotate/flip/move only) and `ellipse` (uses
  /// bounding-box handles to form circles/ovals).
  bool get allowsVertexEdit => kind == 'rect' || kind == 'polygon';

  /// Editable vertex positions (`4` corners for `rect`, raw vertices for `polygon`,
  /// empty for `freehand` and `ellipse`).
  List<Offset> editableVertices() {
    if (kind == 'rect' && points.length >= 2) {
      final minX = math.min(points[0].dx, points[1].dx);
      final maxX = math.max(points[0].dx, points[1].dx);
      final minY = math.min(points[0].dy, points[1].dy);
      final maxY = math.max(points[0].dy, points[1].dy);
      return [
        Offset(minX, minY),
        Offset(maxX, minY),
        Offset(maxX, maxY),
        Offset(minX, maxY),
      ];
    }
    if (kind == 'polygon') return List<Offset>.of(points);
    return const [];
  }

  /// Closed outline polygon in page space (for hit-testing & bounds).
  List<Offset> outlinePolygon() {
    if (kind == 'rect' && points.length >= 2) {
      return editableVertices();
    }
    if (kind == 'ellipse' && points.length >= 2) {
      final cx = (points[0].dx + points[1].dx) / 2;
      final cy = (points[0].dy + points[1].dy) / 2;
      final rx = (points[1].dx - points[0].dx).abs() / 2;
      final ry = (points[1].dy - points[0].dy).abs() / 2;
      const segs = 48;
      return [
        for (var i = 0; i < segs; i++)
          Offset(
            cx + math.cos(2 * math.pi * i / segs) * rx,
            cy + math.sin(2 * math.pi * i / segs) * ry,
          ),
      ];
    }
    return points;
  }

  /// Axis-aligned bounding box in page space.
  Rect bounds() {
    final poly = outlinePolygon();
    if (poly.isEmpty) return Rect.zero;
    var minX = poly.first.dx;
    var maxX = poly.first.dx;
    var minY = poly.first.dy;
    var maxY = poly.first.dy;
    for (final p in poly.skip(1)) {
      if (p.dx < minX) minX = p.dx;
      if (p.dx > maxX) maxX = p.dx;
      if (p.dy < minY) minY = p.dy;
      if (p.dy > maxY) maxY = p.dy;
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }
}

(String, List<Offset>)? _parseShapeMap(Map<String, dynamic>? shape) {
  if (shape == null) return null;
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
  } else {
    return null;
  }
  if (pts.length < 2) return null;
  return (kind, pts);
}

ParsedCell? parseCellJson(String raw) {
  try {
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final id = map['id'] as String? ?? 'cell';
    final parsed = _parseShapeMap(map['shape'] as Map<String, dynamic>?);
    if (parsed == null) return null;
    final base = _parseShapeMap(map['baseShape'] as Map<String, dynamic>?);
    return ParsedCell(
      id: id,
      kind: parsed.$1,
      points: parsed.$2,
      baseKind: base?.$1,
      basePoints: base?.$2,
      borderWidth: map['borderWidth'] is num
          ? (map['borderWidth'] as num).toDouble()
          : null,
      borderColorHex: map['borderColor'] as String?,
      gutterEnabled:
          map['gutterEnabled'] is bool ? map['gutterEnabled'] as bool : true,
      gutterWidth: map['gutterWidth'] is num
          ? (map['gutterWidth'] as num).toDouble()
          : null,
      onTop: map['onTop'] is bool ? map['onTop'] as bool : true,
    );
  } catch (_) {
    return null;
  }
}

bool pointInPolygon(Offset p, List<Offset> poly) {
  final n = poly.length;
  if (n < 3) return false;
  var inside = false;
  var j = n - 1;
  for (var i = 0; i < n; i++) {
    final a = poly[i];
    final b = poly[j];
    if ((a.dy > p.dy) != (b.dy > p.dy) &&
        p.dx < ((b.dx - a.dx) * (p.dy - a.dy)) / (b.dy - a.dy) + a.dx) {
      inside = !inside;
    }
    j = i;
  }
  return inside;
}

/// Topmost cell under [pagePt], checking higher stacking layers first and
/// reverse z-order within each layer.
ParsedCell? hitTestCells(Offset pagePt, List<ParsedCell> cells) {
  if (cells.isEmpty) return null;
  final ordered = List<ParsedCell>.of(cells);
  // Stable sort by layer ascending, then walk in reverse so topmost wins.
  ordered.sort((a, b) => a.layer.compareTo(b.layer));
  for (var i = ordered.length - 1; i >= 0; i--) {
    final c = ordered[i];
    if (pointInPolygon(pagePt, c.outlinePolygon())) return c;
  }
  return null;
}

enum CellHandleKind {
  move,
  vertex,
  resizeNW,
  resizeN,
  resizeNE,
  resizeE,
  resizeSE,
  resizeS,
  resizeSW,
  resizeW,
  rotate,
}

class CellHandleHit {
  const CellHandleHit(this.kind, {this.vertexIndex});

  final CellHandleKind kind;
  final int? vertexIndex;
}

/// Visual & hit-test descriptor for a selected cell's transform handles in
/// page space.
class CellTransformGizmo {
  const CellTransformGizmo({
    required this.boxRect,
    required this.resizeHandles,
    required this.rotateHandle,
    required this.vertexHandles,
  });

  /// Outer transform rectangle (padded for rect/polygon so outer resize
  /// squares never collide with inner vertex circles; exact bounds for
  /// ellipse/freehand).
  final Rect boxRect;

  /// Map of resize handle kind -> page-space position.
  final Map<CellHandleKind, Offset> resizeHandles;

  /// Top-center rotate handle position in page space.
  final Offset rotateHandle;

  /// Individual vertex handles in page space (empty for freehand & ellipse).
  final List<Offset> vertexHandles;

  static CellTransformGizmo forCell(
    ParsedCell cell,
    double viewportScale, {
    bool showTransformBox = true,
  }) {
    final s = viewportScale <= 0 ? 1.0 : viewportScale;
    final b = cell.bounds();
    final verts = cell.editableVertices();
    // Pad the resize box slightly outside rect/polygon cells so the 4 outer
    // scale handles never sit on top of the corner vertex circles.
    final pad = verts.isNotEmpty ? 16.0 / s : 0.0;
    final box = b.inflate(pad);
    final handles = <CellHandleKind, Offset>{};
    if (showTransformBox) {
      handles[CellHandleKind.resizeNW] = box.topLeft;
      handles[CellHandleKind.resizeNE] = box.topRight;
      handles[CellHandleKind.resizeSE] = box.bottomRight;
      handles[CellHandleKind.resizeSW] = box.bottomLeft;
      // Edge-midpoint handles on ellipses (circle -> oval!) and freehand.
      if (cell.kind == 'ellipse' || cell.kind == 'freehand') {
        handles[CellHandleKind.resizeN] = box.topCenter;
        handles[CellHandleKind.resizeE] = box.centerRight;
        handles[CellHandleKind.resizeS] = box.bottomCenter;
        handles[CellHandleKind.resizeW] = box.centerLeft;
      }
    }
    final rotate = Offset(box.center.dx, box.top - 26.0 / s);
    return CellTransformGizmo(
      boxRect: box,
      resizeHandles: handles,
      rotateHandle: rotate,
      vertexHandles: verts,
    );
  }
}

/// Hit-test a selected cell's handles in priority order:
/// 1. Individual vertex circles (for rect / polygon)
/// 2. Rotate knob
/// 3. Bounding-box resize squares (corners & ellipse/freehand edges)
/// 4. Cell body (move)
CellHandleHit? hitTestCellGizmo(
  ParsedCell cell,
  CanvasViewport vp,
  Offset screenLocal, {
  bool allowTransformBox = true,
  double hitRadiusPx = 16.0,
}) {
  final gizmo = CellTransformGizmo.forCell(
    cell,
    vp.scale,
    showTransformBox: allowTransformBox,
  );

  // 1. Individual vertex handles (highest priority so corners are easy to pull).
  var bestV = -1;
  var bestVD = hitRadiusPx;
  for (var i = 0; i < gizmo.vertexHandles.length; i++) {
    final d = (vp.pageToScreen(gizmo.vertexHandles[i]) - screenLocal).distance;
    if (d < bestVD) {
      bestVD = d;
      bestV = i;
    }
  }
  if (bestV >= 0) {
    return CellHandleHit(CellHandleKind.vertex, vertexIndex: bestV);
  }

  if (allowTransformBox) {
    // 2. Rotate knob.
    if ((vp.pageToScreen(gizmo.rotateHandle) - screenLocal).distance <=
        hitRadiusPx) {
      return const CellHandleHit(CellHandleKind.rotate);
    }

    // 3. Resize handles.
    CellHandleKind? bestH;
    var bestHD = hitRadiusPx;
    for (final entry in gizmo.resizeHandles.entries) {
      final d = (vp.pageToScreen(entry.value) - screenLocal).distance;
      if (d < bestHD) {
        bestHD = d;
        bestH = entry.key;
      }
    }
    if (bestH != null) {
      return CellHandleHit(bestH);
    }

    // 4. Inside cell body -> Move.
    final pagePt = vp.screenToPage(screenLocal);
    if (pointInPolygon(pagePt, cell.outlinePolygon())) {
      return const CellHandleHit(CellHandleKind.move);
    }
  }
  return null;
}

List<double> _flattenOffsets(List<Offset> pts) => [
      for (final p in pts) ...[p.dx, p.dy],
    ];

(String, List<double>) translateCellShape(ParsedCell start, Offset delta) {
  final base = start.asBase();
  return (
    base.kind,
    _flattenOffsets([for (final p in base.points) p + delta]),
  );
}

(String, List<double>) moveCellVertex(
  ParsedCell start,
  int vertexIndex,
  Offset pagePt,
) {
  final verts = start.editableVertices();
  if (vertexIndex < 0 || vertexIndex >= verts.length) {
    return (start.kind, _flattenOffsets(start.points));
  }
  final next = [
    for (var i = 0; i < verts.length; i++) i == vertexIndex ? pagePt : verts[i],
  ];
  final nextKind = start.kind == 'rect' ? 'polygon' : start.kind;
  return (nextKind, _flattenOffsets(next));
}

(String, List<double>) resizeCellShape(
  ParsedCell start,
  Rect startBounds,
  CellHandleKind handle,
  Offset pagePt,
) {
  final base = start.asBase();
  const minSize = 24.0;
  var left = startBounds.left;
  var top = startBounds.top;
  var right = startBounds.right;
  var bottom = startBounds.bottom;

  switch (handle) {
    case CellHandleKind.resizeNW:
      left = math.min(pagePt.dx, right - minSize);
      top = math.min(pagePt.dy, bottom - minSize);
    case CellHandleKind.resizeNE:
      right = math.max(pagePt.dx, left + minSize);
      top = math.min(pagePt.dy, bottom - minSize);
    case CellHandleKind.resizeSE:
      right = math.max(pagePt.dx, left + minSize);
      bottom = math.max(pagePt.dy, top + minSize);
    case CellHandleKind.resizeSW:
      left = math.min(pagePt.dx, right - minSize);
      bottom = math.max(pagePt.dy, top + minSize);
    case CellHandleKind.resizeN:
      top = math.min(pagePt.dy, bottom - minSize);
    case CellHandleKind.resizeS:
      bottom = math.max(pagePt.dy, top + minSize);
    case CellHandleKind.resizeW:
      left = math.min(pagePt.dx, right - minSize);
    case CellHandleKind.resizeE:
      right = math.max(pagePt.dx, left + minSize);
    case CellHandleKind.move:
    case CellHandleKind.vertex:
    case CellHandleKind.rotate:
      return (base.kind, _flattenOffsets(base.points));
  }

  if (base.kind == 'rect' || base.kind == 'ellipse') {
    return (base.kind, [left, top, right, bottom]);
  }
  final baseBounds = base.bounds();
  final oldW = baseBounds.width.abs() < 1e-3 ? 1.0 : baseBounds.width;
  final oldH = baseBounds.height.abs() < 1e-3 ? 1.0 : baseBounds.height;
  final newW = right - left;
  final newH = bottom - top;
  final scaled = [
    for (final p in base.points)
      Offset(
        left + ((p.dx - baseBounds.left) / oldW) * newW,
        top + ((p.dy - baseBounds.top) / oldH) * newH,
      ),
  ];
  return (base.kind, _flattenOffsets(scaled));
}

(String, List<double>) rotateCellShape(
  ParsedCell start,
  Offset center,
  double dAngle,
) {
  final base = start.asBase();
  final cos = math.cos(dAngle);
  final sin = math.sin(dAngle);
  Offset rot(Offset p) {
    final dx = p.dx - center.dx;
    final dy = p.dy - center.dy;
    return Offset(
      center.dx + dx * cos - dy * sin,
      center.dy + dx * sin + dy * cos,
    );
  }

  if (base.kind == 'rect') {
    final corners = base.editableVertices();
    return ('polygon', _flattenOffsets([for (final p in corners) rot(p)]));
  }
  if (base.kind == 'ellipse') {
    final poly = base.outlinePolygon();
    return ('polygon', _flattenOffsets([for (final p in poly) rot(p)]));
  }
  return (base.kind, _flattenOffsets([for (final p in base.points) rot(p)]));
}

(String, List<double>) flipCellShape(
  ParsedCell start, {
  required bool horizontal,
}) {
  final base = start.asBase();
  final b = base.bounds();
  final cx = b.center.dx;
  final cy = b.center.dy;
  Offset mirror(Offset p) => horizontal
      ? Offset(2 * cx - p.dx, p.dy)
      : Offset(p.dx, 2 * cy - p.dy);
  if (base.kind == 'rect' || base.kind == 'ellipse') {
    // Axis-aligned rect/ellipse are symmetric around their own center.
    return (base.kind, _flattenOffsets(base.points));
  }
  final flipped = [for (final p in base.points) mirror(p)];
  return (base.kind, _flattenOffsets(flipped));
}
