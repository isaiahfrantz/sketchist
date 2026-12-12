import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show DeviceOrientation, SystemChrome;

typedef PreferredOrientationsSetter = Future<void> Function(
  List<DeviceOrientation> orientations,
);

/// App-wide screen orientation control (DESIGN §6.27 + Flutter desktop/mobile):
///
/// - **Desktop** (Linux, macOS, Windows, Web — monitors without a sensor):
///   manually toggles between Landscape (`0°`, `quarterTurns = 0`) and
///   Portrait (`90°`, `quarterTurns = 1`), rotating the whole app frame.
/// - **Tablet / Phone** (Android, iOS): toggles **orientation lock** so the OS
///   ignores the device's orientation sensor while locked (`SystemChrome`).
class AppOrientationController extends ChangeNotifier {
  AppOrientationController({
    this.isMobileOverride,
    PreferredOrientationsSetter? setPreferredOrientations,
  }) : _setPreferredOrientations =
            setPreferredOrientations ?? SystemChrome.setPreferredOrientations;

  /// Shared default instance used when no [AppOrientationScope] is installed
  /// (e.g. direct widget-test mounts of `BookshelfScreen` / `EditorShell`).
  static final AppOrientationController instance = AppOrientationController();

  /// Test seam: forces mobile (`true`) or desktop (`false`) behavior.
  final bool? isMobileOverride;
  final PreferredOrientationsSetter _setPreferredOrientations;

  /// Desktop manual portrait mode (`true` => rotated 90° / `quarterTurns = 1`).
  bool _desktopPortrait = false;

  /// Mobile orientation lock (`true` => sensor ignored, locked to [_lockedOrientation]).
  bool _mobileLocked = false;
  Orientation? _lockedOrientation;

  bool get isMobile =>
      isMobileOverride ??
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// Active desktop manual orientation state.
  bool get isDesktopPortrait => !isMobile && _desktopPortrait;

  /// Active mobile orientation-lock state.
  bool get isMobileLocked => isMobile && _mobileLocked;

  /// Locked orientation on mobile (`Orientation.portrait` or `landscape`), if locked.
  Orientation? get lockedOrientation => isMobile ? _lockedOrientation : null;

  /// Quarter-turns to apply to the root [RotatedBox] (desktop only).
  int get quarterTurns => isDesktopPortrait ? 1 : 0;

  /// True whenever the toggle is active (desktop portrait OR mobile locked).
  bool get isActive => isMobile ? _mobileLocked : _desktopPortrait;

  /// Toggle orientation mode:
  /// - On desktop: switches between Landscape (`0°`) and Portrait (`90°`).
  /// - On mobile: locks to [currentOrientation] (ignoring sensor) or unlocks.
  Future<void> toggle(Orientation currentOrientation) async {
    if (isMobile) {
      if (_mobileLocked) {
        _mobileLocked = false;
        _lockedOrientation = null;
        notifyListeners();
        await _setPreferredOrientations(const []);
      } else {
        _mobileLocked = true;
        _lockedOrientation = currentOrientation;
        notifyListeners();
        final prefs = currentOrientation == Orientation.portrait
            ? const [
                DeviceOrientation.portraitUp,
                DeviceOrientation.portraitDown,
              ]
            : const [
                DeviceOrientation.landscapeLeft,
                DeviceOrientation.landscapeRight,
              ];
        await _setPreferredOrientations(prefs);
      }
      return;
    }
    _desktopPortrait = !_desktopPortrait;
    notifyListeners();
  }

  /// Reset to defaults (useful for tests).
  void reset() {
    _desktopPortrait = false;
    _mobileLocked = false;
    _lockedOrientation = null;
    notifyListeners();
  }
}

/// Provides an [AppOrientationController] to descendants.
class AppOrientationScope extends InheritedNotifier<AppOrientationController> {
  const AppOrientationScope({
    super.key,
    required AppOrientationController controller,
    required super.child,
  }) : super(notifier: controller);

  static AppOrientationController of(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<AppOrientationScope>();
    return scope?.notifier ?? AppOrientationController.instance;
  }
}

/// Wraps the app root (e.g. inside `MaterialApp.builder`) in a [RotatedBox]
/// driven by [controller] so desktop manual portrait rotates the entire UI
/// (routes, canvas, toolbars, dialogs, menus) cleanly with accurate hit-testing.
class AppOrientationHost extends StatelessWidget {
  const AppOrientationHost({
    super.key,
    required this.controller,
    required this.child,
  });

  final AppOrientationController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AppOrientationScope(
      controller: controller,
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => RotatedBox(
          key: const Key('app-orientation-box'),
          quarterTurns: controller.quarterTurns,
          child: child,
        ),
      ),
    );
  }
}

/// Screen rotate / orientation-lock toolbar button placed on both the Home
/// bookshelf and the Drawing editor page.
class ScreenRotateButton extends StatelessWidget {
  const ScreenRotateButton({super.key, this.controller});

  final AppOrientationController? controller;

  @override
  Widget build(BuildContext context) {
    final ctrl = controller ?? AppOrientationScope.of(context);
    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        final cs = Theme.of(context).colorScheme;
        final IconData icon;
        final String tooltip;
        final bool active = ctrl.isActive;
        if (ctrl.isMobile) {
          if (ctrl.isMobileLocked) {
            final label = ctrl.lockedOrientation == Orientation.portrait
                ? 'portrait'
                : 'landscape';
            icon = Icons.screen_lock_rotation;
            tooltip = 'Orientation locked ($label) — tap to unlock';
          } else {
            icon = Icons.screen_rotation;
            tooltip = 'Lock orientation (ignore device sensor)';
          }
        } else {
          if (ctrl.isDesktopPortrait) {
            icon = Icons.stay_current_portrait;
            tooltip = 'Portrait mode — click to switch to landscape';
          } else {
            icon = Icons.screen_rotation;
            tooltip = 'Landscape mode — click to switch to portrait';
          }
        }
        return IconButton(
          key: const Key('screen-rotate-btn'),
          icon: Icon(icon, color: active ? cs.primary : null),
          tooltip: tooltip,
          onPressed: () => ctrl.toggle(MediaQuery.orientationOf(context)),
        );
      },
    );
  }
}
