import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'bridge/stroke.dart' show SampleDto;
import 'raster.dart' show LivePreviewSink;
import 'viewport.dart';

/// Tier B — GPU live preview for ACTIVE strokes (DESIGN §11 2026-12-18,
/// HANDOVER Remaining #10).
///
/// Contract (hard invariant): one-way data flow. Dab geometry flows IN,
/// shader pixels are composited on screen and go NOWHERE else — never into
/// tiles, undo, saves or hashes. The CPU `stamp_dab` path remains the sole
/// authoritative renderer and finalizes exactly once at pen-up (see
/// [StrokeController] buffering). If the fragment program cannot load
/// (no/broken GPU, flutter_test Skia, unsupported driver) the overlay is
/// silently skipped and today's CPU tile streaming stays in play.
class PreviewDab {
  const PreviewDab(this.center, this.radius);
  final Offset center;
  final double radius;
}

/// Collects preview dabs for the active stroke and repaints the overlay.
/// Doubles as the StrokeController's [LivePreviewSink].
class DabPreview extends ChangeNotifier implements LivePreviewSink {
  DabPreview() {
    _loadShader();
  }

  final List<PreviewDab> _dabs = <PreviewDab>[];
  double? _baseRadius; // null => preview inactive for this stroke
  bool _disposed = false;
  ui.FragmentProgram? _program;
  static bool _shaderFailed = false;

  /// Hard cap on quads per frame; beyond it we stride so huge strokes keep
  /// the preview at GPU cost O(cap), never O(samples).
  static const int maxQuads = 2048;

  Future<void> _loadShader() async {
    if (_shaderFailed) return;
    try {
      final p = await ui.FragmentProgram.fromAsset('shaders/dab.frag');
      if (_disposed) return;
      _program = p;
      notifyListeners();
    } catch (_) {
      // Tier B absent/broken ⇒ silently skip (contract, not an error).
      _shaderFailed = true;
    }
  }

  @override
  bool get active => _baseRadius != null;

  List<PreviewDab> get dabs => List.unmodifiable(_dabs);

  /// Call at stroke start. `enabled` false (eraser / stamps / textured
  /// tools) keeps the legacy CPU live-stream path untouched.
  void beginStroke({required bool enabled, required double baseSize}) {
    _dabs.clear();
    _last = null;
    _baseRadius = enabled ? baseSize * 0.5 : null;
    notifyListeners();
  }

  Offset? _last;

  @override
  void addSamples(List<SampleDto> samples) {
    final r = _baseRadius;
    if (r == null) return;
    for (final s in samples) {
      // Approximate brush dynamics (CPU model is authoritative): gentle
      // pressure response so the preview reads alive. Deviation is
      // documented and vanishes at pen-up when CPU pixels land.
      final p = s.pressure.isFinite ? s.pressure.clamp(0.0, 1.0) : 0.5;
      final rad = r * (0.35 + 0.65 * p);
      final pos = Offset(s.x, s.y);
      // Field report (AppImage 2026-12-18): raw sample spacing rendered as
      // separate DOTS on slow-pointer devices. Interpolate along the path
      // at ~0.4 x radius so the overlay reads as a continuous stroke.
      final last = _last;
      _last = pos;
      if (last == null) {
        _dabs.add(PreviewDab(pos, rad));
        continue;
      }
      final delta = pos - last;
      final len = delta.distance;
      final step = (rad * 0.4).clamp(1.0, double.infinity);
      if (len <= step) {
        _dabs.add(PreviewDab(pos, rad));
        continue;
      }
      final n = (len / step).ceil();
      for (var i = 1; i <= n; i++) {
        _dabs.add(PreviewDab(last + delta * (i / n), rad));
      }
    }
    notifyListeners();
  }

  @override
  void clear() {
    if (_baseRadius == null && _dabs.isEmpty) return;
    _baseRadius = null;
    _last = null;
    _dabs.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Overlay painting the active stroke's preview dabs above the tile layer.
/// Always in the tree; draws nothing unless the shader loaded AND a
/// previewable stroke is running.
class LivePreviewOverlay extends StatelessWidget {
  const LivePreviewOverlay({
    super.key,
    required this.preview,
    required this.viewport,
  });

  final DabPreview preview;
  final CanvasViewport viewport;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: CustomPaint(
        key: const Key('live-preview-overlay'),
        painter: _LivePreviewPainter(preview, viewport),
      ),
    );
  }
}

class _LivePreviewPainter extends CustomPainter {
  _LivePreviewPainter(this.preview, this.viewport)
      : super(repaint: Listenable.merge([preview, viewport]));

  final DabPreview preview;
  final CanvasViewport viewport;

  // Uniform float offsets in words (see shaders/dab.frag declaration order).
  static const int _iColor = 0;
  static const int _iCenterX = 4;
  static const int _iCenterY = 5;
  static const int _iRadius = 6;
  static const int _iRim = 7;

  @override
  void paint(Canvas canvas, Size size) {
    final prog = preview._program;
    final dabs = preview.dabs;
    if (prog == null || dabs.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    // Same page transform as RasterPainter so dabs sit on the ink space.
    canvas.translate(viewport.offsetX, viewport.offsetY);
    if (viewport.rotation != 0) canvas.rotate(viewport.rotation);
    canvas.scale(viewport.scale);

    final paint = Paint();
    final stride = (dabs.length / DabPreview.maxQuads).ceil();
    final strideSafe = stride < 1 ? 1 : stride;
    const color = Color(0xE6000000); // matches default ink darkness
    for (var i = 0; i < dabs.length; i += strideSafe) {
      final d = dabs[i];
      final rim = (d.radius * 0.45).clamp(0.75, double.infinity);
      // Current stable dart:ui: fragmentShader() returns a fresh
      // FragmentShader per call — required here because each dab needs
      // its own uniforms to coexist in the recorded display list.
      // setFloat indices are SEQUENTIAL float slots in declaration order
      // (samplers excluded): uColor 0..3, uCenter 4..5, uRadius 6, uRim 7.
      final shader = prog.fragmentShader();
      shader
        ..setFloat(_iColor, color.r)
        ..setFloat(_iColor + 1, color.g)
        ..setFloat(_iColor + 2, color.b)
        ..setFloat(_iColor + 3, color.a)
        ..setFloat(_iCenterX, d.center.dx)
        ..setFloat(_iCenterY, d.center.dy)
        ..setFloat(_iRadius, d.radius)
        ..setFloat(_iRim, rim);
      paint.shader = shader;
      canvas.drawOval(
        Rect.fromCircle(center: d.center, radius: d.radius + rim),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LivePreviewPainter oldDelegate) =>
      oldDelegate.preview != preview || oldDelegate.viewport != viewport;
}
