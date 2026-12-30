import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/scheduler.dart' show SchedulerBinding;

import 'bridge/frb_generated.dart';
import 'font_prewarm.dart';
import 'home.dart';
import 'lab.dart';
import 'native_lib.dart';
import 'orientation.dart';
import 'viewport.dart';

/// Sheet geometry (SPEC §2.1): 1600x2200 page space, 256px tiles.
const double pageW = 1600;
const double pageH = 2200;
const double tile = 256;

Future<void> main() async {
  // BUG-FFI-01: the native library must be initialized before the first
  // pointer event reaches the Rust-backed lab/stroke paths. Prefer a bundled
  // lib next to the executable (relocatable release bundles / iOS Frameworks),
  // falling back to `../rust/target/release/` for desktop dev/test runs
  // (`just ffi-lib`).
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await RustLib.init(externalLibrary: resolveBundledRustLibrary());
  } catch (error, stackTrace) {
    debugPrint('[startup-error] RustLib.init failed: $error\n$stackTrace');
    runApp(StartupErrorApp(error: error, stackTrace: stackTrace));
    return;
  }
  _traceLongFrames();
  runApp(const SketchistApp(home: HomeGate()));
  // Idle-frame font prewarm: enumerate + shape every family once up front so
  // the first text-entry transition never pays for it (see font_prewarm.dart).
  TextFontPrewarm.start();
}

/// Fallback root rendered when native engine initialization fails before the
/// main app can start, preventing an unexplained blank launch screen on devices
/// without a connected debugger (e.g. sideloaded iPad builds).
class StartupErrorApp extends StatelessWidget {
  const StartupErrorApp({
    super.key,
    required this.error,
    this.stackTrace,
  });

  final Object error;
  final StackTrace? stackTrace;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sketchist',
      theme: ThemeData(brightness: Brightness.dark, useMaterial3: true),
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Sketchist failed to initialize',
                      key: ValueKey<String>('startup-error-title'),
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'The native drawing engine could not be loaded on this device.',
                    ),
                    const SizedBox(height: 16),
                    Flexible(
                      child: SingleChildScrollView(
                        child: SelectableText(
                          stackTrace == null ? '$error' : '$error\n\n$stackTrace',
                          key: const ValueKey<String>('startup-error-details'),
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Freeze-hunt diagnostics (debug only): log any frame whose build+raster
/// cost exceeds 500ms. The FFI side has its own [ffi-slow] tracer in
/// raster.dart; this one catches Dart-side or compositing stalls — together
/// they say whether a GNOME "not responding" dialog comes from inside the
/// engine or from the app's own isolate.
void _traceLongFrames() {
  if (!kDebugMode) return;
  const budget = Duration(milliseconds: 500);
  SchedulerBinding.instance.addTimingsCallback((frames) {
    for (final f in frames) {
      final total = f.buildDuration + f.rasterDuration;
      if (total > budget) {
        debugPrint('[frame-slow] ${total.inMilliseconds}ms frame '
            '(build ${f.buildDuration.inMilliseconds}ms, raster '
            '${f.rasterDuration.inMilliseconds}ms)');
      }
    }
  });
}

class SketchistApp extends StatelessWidget {
  const SketchistApp({
    super.key,
    this.stats = const FfiStatsBackend(),
    this.home,
    this.orientation,
  });

  /// Injectable so widget tests run without the native library (M1c).
  final StatsBackend stats;

  /// Optional root override (tests inject the lab sheet); defaults to the
  /// launch flow: welcome → shelf → editor.
  final Widget? home;

  /// Injectable orientation controller (defaults to the shared singleton).
  final AppOrientationController? orientation;

  @override
  Widget build(BuildContext context) {
    final ctrl = orientation ?? AppOrientationController.instance;
    return MaterialApp(
      title: 'Sketchist',
      theme: ThemeData(brightness: Brightness.dark, useMaterial3: true),
      builder: (context, child) => AppOrientationHost(
        controller: ctrl,
        child: child ?? const SizedBox.shrink(),
      ),
      home: home ?? Scaffold(body: CanvasPane(stats: stats)),
    );
  }
}

/// M1 canvas: pan / pinch-zoom / rotate over the blank sheet, with the
/// Stylus-Lab readout (sample Hz + gap p50/p95) fed through Rust (M1c).
class CanvasPane extends StatefulWidget {
  const CanvasPane({super.key, this.stats = const FfiStatsBackend()});

  final StatsBackend stats;

  @override
  State<CanvasPane> createState() => _CanvasPaneState();
}

class _CanvasPaneState extends State<CanvasPane> {
  final CanvasViewport vp = CanvasViewport();
  // scale/rotation arrive cumulative-since-gesture-start; keep per-event deltas
  double _lastScale = 1;
  double _lastRot = 0;
  // lab clock: unambiguous ms source for the Rust RateCounter/Quantile
  final Stopwatch _clock = Stopwatch();
  double _lastMs = -1;
  final ValueNotifier<LabStats?> _labN = ValueNotifier<LabStats?>(null);
  bool _fitted = false;
  bool _userTransformed = false;
  double _lastVw = -1;
  double _lastVh = -1;

  @override
  void dispose() {
    _labN.dispose();
    super.dispose();
  }

  void _tickLab(PointerEvent e) {
    if (!_clock.isRunning) _clock.start();
    final double now = _clock.elapsedMicroseconds / 1000.0;
    final double? gap = _lastMs < 0 ? null : now - _lastMs;
    _lastMs = now;
    widget.stats.tick(now, gap).then((s) {
      // UX-02.3: ValueNotifier repaints only the readout subtree, never
      // the whole CanvasPane (setState per sample rebuilt the sheet)
      if (mounted) _labN.value = s;
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Full-width top-aligned fit on first layout (DESIGN §6.29), refit on
        // resize until the user transforms manually (UX-04); tiny constraints
        // never fit (UX-04.1). Mutation is idempotent, so build stays safe.
        final double vw = constraints.maxWidth;
        final double vh = constraints.maxHeight;
        if (vw > 120 && vh > 120) {
          if (!_fitted ||
              (!_userTransformed && (vw != _lastVw || vh != _lastVh))) {
            vp.fit(pageW, pageH, vw, vh);
            _fitted = true;
          }
          _lastVw = vw;
          _lastVh = vh;
        }
        return Stack(
          // expand: a childless CustomPaint collapses under loose constraints,
          // which would leave the Listener/CanvasPane with a zero-size box
          fit: StackFit.expand,
          children: [
            Listener(
              onPointerDown: _tickLab,
              onPointerMove: _tickLab,
              child: GestureDetector(
                onScaleStart: (_) {
                  _lastScale = 1;
                  _lastRot = 0;
                },
                onScaleUpdate: (s) {
                  // PERF-NEW-04.2: mutate the viewport and let its
                  // ChangeNotifier repaint the painter — no setState per frame.
                  _userTransformed = true;
                  vp.panBy(s.focalPointDelta.dx, s.focalPointDelta.dy);
                  vp.zoomAt(
                      s.scale / _lastScale, s.localFocalPoint.dx, s.localFocalPoint.dy);
                  vp.rotateAt(s.rotation - _lastRot, s.localFocalPoint.dx, s.localFocalPoint.dy);
                  _lastScale = s.scale;
                  _lastRot = s.rotation;
                },
                child: CustomPaint(
                  key: const ValueKey<String>('sheet'),
                  painter: _SheetPainter(vp),
                ),
              ),
            ),
            ValueListenableBuilder<LabStats?>(
              valueListenable: _labN,
              builder: (context, lab, _) => lab == null
                  ? const SizedBox.shrink()
                  : Positioned(
                      left: 8,
                      bottom: 8,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: const Color(0xCC14161A),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          child: Text(
                            'lab hz ${lab.hz.toStringAsFixed(0)} · '
                            'p50 ${lab.p50.toStringAsFixed(1)}ms · '
                            'p95 ${lab.p95.toStringAsFixed(1)}ms · n ${lab.count}',
                            key: const ValueKey<String>('lab-readout'),
                            style: const TextStyle(
                                color: Color(0xFF9AA4B2), fontSize: 12),
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _SheetPainter extends CustomPainter {
  _SheetPainter(this.vp) : super(repaint: vp);

  final CanvasViewport vp;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF14161A));
    canvas.save();
    canvas.translate(vp.offsetX, vp.offsetY);
    canvas.rotate(vp.rotation);
    canvas.scale(vp.scale);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, pageW, pageH),
      Paint()..color = const Color(0xFFF4F1EA),
    );
    final grid = Paint()
      ..color = const Color(0x11000000)
      ..strokeWidth = 1 / vp.scale;
    for (double x = tile; x < pageW; x += tile) {
      canvas.drawLine(Offset(x, 0), Offset(x, pageH), grid);
    }
    for (double y = tile; y < pageH; y += tile) {
      canvas.drawLine(Offset(0, y), Offset(pageW, y), grid);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SheetPainter old) => true;
}