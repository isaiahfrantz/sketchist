import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show
        PointerDeviceKind,
        PointerScrollEvent,
        PointerScaleEvent,
        kMiddleMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyEvent, KeyDownEvent, LogicalKeyboardKey;

import 'bridge/cells.dart';
import 'bridge/library.dart';
import 'bridge/selection.dart';
import 'bridge/stroke.dart';
import 'library.dart';
import 'providers.dart';
import 'export.dart';
import 'raster.dart';
import 'raster_pane.dart';
import 'selection.dart';
import 'shortcuts.dart';
import 'viewport.dart';

/// App entry flow: first run asks to configure storage, then the shelf
/// (open / create / delete books), then the editor for the chosen book.
class HomeGate extends StatefulWidget {
  const HomeGate({
    super.key,
    this.library = const FfiLibraryBackend(),
    this.providers = const FfiProvidersBackend(),
    this.backend = const FfiRasterBackend(),
  });

  final LibraryBackend library;
  final ProvidersBackend providers;
  final RasterBackend backend;

  @override
  State<HomeGate> createState() => _HomeGateState();
}

class _HomeGateState extends State<HomeGate> {
  bool? _configured;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    widget.library.configured().then((v) {
      if (mounted) setState(() => _configured = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    final configured = _configured;
    if (configured == null) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    return configured
        ? BookshelfScreen(
            library: widget.library,
            providers: widget.providers,
            backend: widget.backend,
          )
        : WelcomeScreen(
            library: widget.library,
            onConfigured: _load,
          );
  }
}

/// First run: ask where the library should live before anything else.
class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({
    super.key,
    required this.library,
    required this.onConfigured,
  });

  final LibraryBackend library;
  final VoidCallback onConfigured;

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> {
  final TextEditingController _root = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.library.defaultRoot().then((r) {
      if (mounted) _root.text = r;
    });
  }

  @override
  void dispose() {
    _root.dispose();
    super.dispose();
  }

  Future<void> _configure() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final ok = await widget.library.configureStorage(_root.text);
    if (!mounted) return;
    if (ok) {
      widget.onConfigured();
    } else {
      setState(() {
        _busy = false;
        _error = 'Could not create that folder.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Welcome to GutterPen',
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 12),
                const Text(
                  'GutterPen keeps your books on this device. Choose where the '
                  'library lives; this can be changed later in settings.',
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _root,
                  decoration: const InputDecoration(
                    labelText: 'Storage folder',
                    border: OutlineInputBorder(),
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(_error!),
                ],
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _busy ? null : _configure,
                  child: const Text('Configure storage'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The shelf: existing books to open, plus create / delete.
class BookshelfScreen extends StatefulWidget {
  const BookshelfScreen({
    super.key,
    required this.library,
    this.providers = const FfiProvidersBackend(),
    this.backend = const FfiRasterBackend(),
  });

  final LibraryBackend library;
  final ProvidersBackend providers;
  final RasterBackend backend;

  @override
  State<BookshelfScreen> createState() => _BookshelfScreenState();
}

class _BookshelfScreenState extends State<BookshelfScreen> {
  List<BookMetaDto>? _books;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    widget.library.list().then((b) {
      if (mounted) setState(() => _books = b);
    });
  }

  Future<void> _create() async {
    final result = await showDialog<(String, bool)>(
      context: context,
      builder: (context) {
        final controller = TextEditingController();
        var openAfter = true;
        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('New book'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  decoration: const InputDecoration(labelText: 'Title'),
                ),
                CheckboxListTile(
                  value: openAfter,
                  onChanged: (v) => setDialogState(() => openAfter = v ?? true),
                  title: const Text('Open book after creation'),
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () =>
                    Navigator.of(context).pop((controller.text, openAfter)),
                child: const Text('Create'),
              ),
            ],
          ),
        );
      },
    );
    if (result == null || result.$1.trim().isEmpty) return;
    final book = await widget.library.createBook(result.$1);
    if (book == null) return;
    if (result.$2) {
      // pre-selected "open after creation": give the book its first page
      final page = await widget.library.addPage(book.id);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => EditorShell(
            book: book,
            initialPage: page?.id,
            library: widget.library,
            backend: widget.backend,
          ),
        ),
      );
    }
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Your books'),
        actions: [
          IconButton(
            icon: const Icon(Icons.cloud_sync_outlined),
            tooltip: 'Storage providers',
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => StorageDialog(providers: widget.providers),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _create,
        icon: const Icon(Icons.add),
        label: const Text('New book'),
      ),
      body: Builder(
        builder: (context) {
          final books = _books;
          if (books == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (books.isEmpty) {
            return const Center(
              child: Text('No books yet — create your first one.'),
            );
          }
          return ListView.separated(
            itemCount: books.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, i) {
              final b = books[i];
              return ListTile(
                title: Text(b.title),
                subtitle: Text(formatUpdatedAt(b.updatedAt)),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) =>
                        EditorShell(book: b, backend: widget.backend),
                  ),
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline),
                  // UX-R3-02: never delete a book (and all its pages) on a
                  // single unconfirmed tap.
                  onPressed: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('Delete book?'),
                        content: Text(
                          '"${b.title}" and all of its pages will be '
                          'deleted permanently.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.of(context).pop(false),
                            child: const Text('Cancel'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.of(context).pop(true),
                            child: const Text('Delete'),
                          ),
                        ],
                      ),
                    );
                    if (ok ?? false) {
                      await widget.library.deleteBook(b.id);
                      _load();
                    }
                  },
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// One book's working canvas: page list + toolbar + raster page.
class EditorShell extends StatelessWidget {
  const EditorShell({
    super.key,
    required this.book,
    this.initialPage,
    this.backend = const FfiRasterBackend(),
    this.library = const FfiLibraryBackend(),
    this.exportBackend = const FfiExportBackend(),
    this.shareBackend = const PlatformShareBackend(),
    this.providers = const FfiProvidersBackend(),
    this.templateLoader = loadStockTemplates,
    this.cellShapeLoader = loadStockTemplateShapes,
    this.toolLoader = loadStockTools,
    this.selectionBackend = const FfiSelectionBackend(),
    this.viewport,
  });

  final BookMetaDto book;
  final String? initialPage;
  final RasterBackend backend;

  /// Template-list + per-template shape loaders (injectable for widget
  /// tests; defaults go through FFI and degrade to empty on failure).
  final Future<List<TemplateDto>> Function() templateLoader;
  final Future<List<CellShapeDto>> Function(String id) cellShapeLoader;
  /// Paintable-tool palette loader (injectable for widget tests).
  final Future<List<ToolDto>> Function() toolLoader;
  /// Selection engine (masks + pixel ops); injectable for widget tests.
  final SelectionBackend selectionBackend;
  final LibraryBackend library;
  final ExportBackend exportBackend;
  final ShareBackend shareBackend;
  final ProvidersBackend providers;

  /// Injectable viewport (widget tests assert pan/zoom on it).
  final CanvasViewport? viewport;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(book.title)),
      body: PageEditor(
        book: book,
        initialPage: initialPage,
        backend: backend,
        library: library,
        exportBackend: exportBackend,
        shareBackend: shareBackend,
        providers: providers,
        templateLoader: templateLoader,
        cellShapeLoader: cellShapeLoader,
        toolLoader: toolLoader,
        selectionBackend: selectionBackend,
        viewport: viewport,
      ),
    );
  }
}

/// Page editor with always-visible controls: page list, drawing toolbar and
/// cell controls (review follow-up: controls must be visible when opening a
/// book). Stylus/mouse draw into the Rust stroke session; touch pans/zooms/
/// rotates. Samples flow through a serialized feed queue to keep order.
class PageEditor extends StatefulWidget {
  const PageEditor({
    super.key,
    required this.book,
    this.initialPage,
    this.backend = const FfiRasterBackend(),
    this.library = const FfiLibraryBackend(),
    this.exportBackend = const FfiExportBackend(),
    this.shareBackend = const PlatformShareBackend(),
    this.providers = const FfiProvidersBackend(),
    this.templateLoader = loadStockTemplates,
    this.cellShapeLoader = loadStockTemplateShapes,
    this.toolLoader = loadStockTools,
    this.selectionBackend = const FfiSelectionBackend(),
    this.viewport,
  });

  final BookMetaDto book;
  final String? initialPage;
  final RasterBackend backend;

  /// Template-list + per-template shape loaders (injectable for widget
  /// tests; defaults go through FFI and degrade to empty on failure).
  final Future<List<TemplateDto>> Function() templateLoader;
  final Future<List<CellShapeDto>> Function(String id) cellShapeLoader;
  /// Paintable-tool palette loader (injectable for widget tests).
  final Future<List<ToolDto>> Function() toolLoader;
  /// Selection engine (masks + pixel ops); injectable for widget tests.
  final SelectionBackend selectionBackend;
  final LibraryBackend library;
  final ExportBackend exportBackend;
  final ShareBackend shareBackend;
  final ProvidersBackend providers;

  /// Injectable viewport (widget tests assert pan/zoom on it).
  final CanvasViewport? viewport;

  @override
  State<PageEditor> createState() => _PageEditorState();
}

class _PageEditorState extends State<PageEditor> {
  late final CanvasViewport vp = widget.viewport ?? CanvasViewport();
  FfiTileImages tiles = FfiTileImages();
  StrokeController? _ctrl;
  int? _surface;
  String? _pageId;
  List<PageRefDto> _pages = const [];
  List<String> _cellJson = const [];
  List<List<Offset>> _cellBorders = const [];

  // Cell authoring state: chip selection + vertex drag-edit, and the
  // polygon-placement mode (tap corners on the page, Finish commits).
  String? _selectedCellId;
  bool _vertexEdit = false;
  int? _dragVertex;
  Offset? _dragPos;
  bool _polyMode = false;
  final List<Offset> _polyPts = [];

  bool _drawing = false;
  List<ToolDto> _tools = const [];
  String _toolId = 'core.pen';

  // Slice E: tool modes beyond stroke drawing — fill tap and selection
  // (shape drag / magic flood), plus the marching-ants phase clock.
  String _mode = 'draw'; // draw | fill | select
  String _selShapeTool = 'rect'; // rect | square | ellipse | circle | magic
  SelMaskDto? _selMask;
  ClipDto? _clip;
  Offset? _selDragStart;
  Offset? _selDragNow;
  int _pasteN = 0;
  int _antsPhase = 0;
  Timer? _antsTimer;
  final GlobalKey _selectKey = GlobalKey();

  // Undo/redo stack depths (slice F).
  int _histUndo = 0;
  int _histRedo = 0;

  // Slice H: configurable keyboard shortcuts + the focus that receives keys.
  final FocusNode _keyFocus = FocusNode(debugLabel: 'editor');
  Map<String, ShortcutBinding> _shortcuts = defaultShortcuts();

  // Slice J: per-page layout setup (gutter + border thickness).
  double _setupGutter = 20;
  double _borderWidth = 2;
  Color _color = const Color(0xFF101014);
  double _size = 8;
  PointerDeviceKind? _kind;
  bool _userTransformed = false;
  bool _fitted = false;
  double _lastVw = -1;
  double _lastVh = -1;
  double _lastScale = 1;
  double _lastRot = 0;
  // native desktop trackpad pan/zoom state (PointerPanZoomStart/Update/End)
  bool _trackpadPanZoom = false;
  double _lastTrackpadScale = 1;
  double _lastTrackpadRot = 0;
  // middle-button drag pans the page (desktop parity with the old web app)
  bool _panDrag = false;
  Offset? _panLast;
  final Stopwatch _clock = Stopwatch();
  Future<void> _feedQ = Future<void>.value();

  static const double pageW = 1600;
  static const double pageH = 2200;
  static const int tileSize = 256;

  @override
  void initState() {
    super.initState();
    _boot();
    _loadTools();
    _loadShortcuts();
  }

  /// Paintable tool palette from `CORE_PACK` (fill/magic-wand excluded in
  /// core); selecting a tool seeds the size slider with its base size.
  void _loadTools() {
    widget.toolLoader().then((ts) {
      if (!mounted) return;
      setState(() {
        _tools = ts;
        for (final t in ts) {
          if (t.id == _toolId) {
            _size = t.baseSize;
            break;
          }
        }
      });
    });
  }

  // -- slice E: fill / selection modes ------------------------------------

  Future<void> _floodAt(Offset page) async {
    final s = _surface;
    if (s == null) return;
    final dirty = await widget.backend.floodFill(FloodFillDto(
      surface: s,
      x: page.dx,
      y: page.dy,
      r: (_color.r * 255).round(),
      g: (_color.g * 255).round(),
      b: (_color.b * 255).round(),
      tolerance: 32,
      contiguous: true,
      // User report: a fill must not leak across cell borders — the core
      // confines it to the tapped cell (or the background) when given the
      // page context.
      book: widget.book.id,
      page: _pageId,
    ));
    if (dirty.isNotEmpty) await tiles.uploadDirty(dirty, tileSize);
    // Fills join the undo stack; refresh the toolbar Undo/Redo state.
    await _refreshHistory();
  }

  Future<void> _magicSelect(Offset page) async {
    final s = _surface;
    if (s == null) return;
    final m = await widget.selectionBackend
        .flood(s, page.dx.round(), page.dy.round(), 32, 2);
    if (!mounted) return;
    setState(() => _selMask = m);
    if (m != null) _startAnts();
  }

  /// Finish a shape-selection drag: normalize bounds (square/circle force a
  /// square box), then ask the core for the mask.
  Future<void> _commitShapeDrag() async {
    final a = _selDragStart;
    final b = _selDragNow;
    setState(() {
      _selDragStart = null;
      _selDragNow = null;
    });
    if (a == null || b == null) return;
    final s = _surface;
    if (s == null) return;
    var x0 = a.dx.floor();
    var y0 = a.dy.floor();
    var x1 = b.dx.floor();
    var y1 = b.dy.floor();
    final kind =
        _selShapeTool == 'ellipse' || _selShapeTool == 'circle'
            ? 'ellipse'
            : 'rect';
    if (_selShapeTool == 'square' || _selShapeTool == 'circle') {
      final dx = (x1 - x0).abs();
      final dy = (y1 - y0).abs();
      final side = dx > dy ? dx : dy;
      if (x1 < x0) {
        x0 = x1 - side;
      } else {
        x1 = x0 + side;
      }
      if (y1 < y0) {
        y0 = y1 - side;
      } else {
        y1 = y0 + side;
      }
    }
    final m = await widget.selectionBackend.shape(s, kind, x0, y0, x1, y1);
    if (!mounted) return;
    setState(() => _selMask = m);
    if (m != null) _startAnts();
  }

  void _startAnts() {
    _antsTimer ??= Timer.periodic(const Duration(milliseconds: 180), (t) {
      if (!mounted || _selMask == null) {
        t.cancel();
        _antsTimer = null;
        return;
      }
      setState(() => _antsPhase = (_antsPhase + 1) % 4);
    });
  }

  Future<void> _applySelEdit(SelEditDto? r) async {
    if (r == null) return;
    if (r.mask != null) {
      if (!mounted) return;
      setState(() => _selMask = r.mask);
    }
    if (r.dirty.isNotEmpty) await tiles.uploadDirty(r.dirty, tileSize);
  }
  Future<void> _selFlip(bool horizontal) async {
    final s = _surface;
    final m = _selMask;
    if (s == null || m == null) return;
    _applySelEdit(await widget.selectionBackend.flip(s, m, horizontal));
  }

  Future<void> _selRotate() async {
    final s = _surface;
    final m = _selMask;
    if (s == null || m == null) return;
    _applySelEdit(await widget.selectionBackend.rotate(s, m, 90));
  }

  Future<void> _selGrow() async {
    final m = _selMask;
    if (m == null) return;
    final r = await widget.selectionBackend.grow(m, 2, null, null);
    if (!mounted) return;
    setState(() => _selMask = r);
  }

  Future<void> _selShrink() async {
    final m = _selMask;
    if (m == null) return;
    final r = await widget.selectionBackend.shrink(m, 2);
    if (!mounted) return;
    setState(() => _selMask = r);
  }

  Future<void> _selErase() async {
    final s = _surface;
    final m = _selMask;
    if (s == null || m == null) return;
    final dirty = await widget.selectionBackend.erase(s, m);
    if (dirty.isNotEmpty) await tiles.uploadDirty(dirty, tileSize);
  }

  Future<void> _selInvert() async {
    final s = _surface;
    final m = _selMask;
    if (s == null || m == null) return;
    final dirty = await widget.selectionBackend.invert(s, m);
    if (dirty.isNotEmpty) await tiles.uploadDirty(dirty, tileSize);
  }

  Future<void> _selRecolor() async {
    final s = _surface;
    final m = _selMask;
    if (s == null || m == null) return;
    final dirty = await widget.selectionBackend.recolor(
        s,
        m,
        (_color.r * 255).round(),
        (_color.g * 255).round(),
        (_color.b * 255).round());
    if (dirty.isNotEmpty) await tiles.uploadDirty(dirty, tileSize);
  }

  Future<void> _selCopy() async {
    final s = _surface;
    final m = _selMask;
    if (s == null || m == null) return;
    _clip = await widget.selectionBackend.extract(s, m);
  }

  /// Paste the clipboard selection repeatedly; each paste steps the offset so
  /// consecutive pastes tile instead of stacking exactly.
  Future<void> _selPaste() async {
    final s = _surface;
    final c = _clip;
    if (s == null || c == null) return;
    _pasteN++;
    final step = 12 * (_pasteN % 8);
    final dirty = await widget.selectionBackend.paste(s, c, step, step);
    if (dirty.isNotEmpty) await tiles.uploadDirty(dirty, tileSize);
  }

  void _selClear() => setState(() {
        _selMask = null;
        _antsTimer?.cancel();
        _antsTimer = null;
      });

  /// Long-press popup on the Select button: shape presets + magic select.
  Future<void> _showSelMenu() async {
    final box = _selectKey.currentContext?.findRenderObject() as RenderBox?;
    final origin = box?.localToGlobal(Offset.zero) ?? Offset.zero;
    final tool = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
          origin.dx, origin.dy + 48, origin.dx + 220, origin.dy),
      items: const [
        PopupMenuItem(value: 'rect', child: Text('Rectangle')),
        PopupMenuItem(value: 'square', child: Text('Square')),
        PopupMenuItem(value: 'ellipse', child: Text('Oval')),
        PopupMenuItem(value: 'circle', child: Text('Circle')),
        PopupMenuItem(value: 'magic', child: Text('Magic select')),
      ],
    );
    if (tool != null && mounted) {
      setState(() {
        _mode = 'select';
        _selShapeTool = tool;
      });
    }
  }

  Widget _selBtn(String label, IconData icon, VoidCallback onPressed) {
    return IconButton(tooltip: label, icon: Icon(icon), onPressed: onPressed);
  }

  // -- slice F: undo / redo ------------------------------------------------

  Future<void> _refreshHistory() async {
    final s = _surface;
    if (s == null) return;
    final h = await widget.backend.history(s);
    if (!mounted) return;
    setState(() {
      _histUndo = h.undo;
      _histRedo = h.redo;
    });
  }

  Future<void> _undo() async {
    final s = _surface;
    if (s == null) return;
    final dirty = await widget.backend.undo(s);
    if (dirty.isNotEmpty) await tiles.uploadDirty(dirty, tileSize);
    await _refreshHistory();
  }

  /// Gutter clip (slice I): ink inside the content box but outside every
  /// cell is cleared in the surface; run after strokes and cell changes.
  Future<void> _clipGutters() async {
    final s = _surface;
    final pid = _pageId;
    if (s == null || pid == null) return;
    try {
      final dirty =
          await cellsClipPage(bookId: widget.book.id, pageId: pid, surface: s);
      if (dirty.isNotEmpty) await tiles.uploadDirty(dirty, tileSize);
    } catch (_) {
      // native lib absent (widget tests): clipping is a no-op there
    }
  }

  Future<void> _redo() async {
    final s = _surface;
    if (s == null) return;
    final dirty = await widget.backend.redo(s);
    if (dirty.isNotEmpty) await tiles.uploadDirty(dirty, tileSize);
    await _refreshHistory();
  }

  /// Full ink palette (slice G): swatch grid + HSV custom picker, GIMP
  /// Colors-dialog / Inkscape fill-dialog convention.
  Future<void> _openInkPalette() async {
    final c = await showDialog<Color>(
      context: context,
      builder: (context) => _InkPaletteDialog(initial: _color),
    );
    if (c != null && mounted) setState(() => _color = c);
  }

  // -- slice H: keyboard shortcuts ----------------------------------------

  Future<void> _loadShortcuts() async {
    try {
      final all = await appSettingsAll();
      final raw = all['shortcuts'];
      if (raw == null || raw.isEmpty || !mounted) return;
      final over = shortcutsDecode(raw);
      if (over.isEmpty) return;
      setState(() => _shortcuts = {...defaultShortcuts(), ...over});
    } catch (_) {
      // native lib absent (widget tests): keep the defaults in memory
    }
  }

  Future<void> _saveShortcuts() async {
    try {
      await appSettingsWrite(
          key: 'shortcuts', value: shortcutsEncode(_shortcuts));
    } catch (_) {
      // native lib absent (widget tests): in-memory only
    }
  }

  void _onKey(KeyEvent event) {
    if (event is! KeyDownEvent) return;
    final hw = HardwareKeyboard.instance;
    final ctrl = hw.isControlPressed || hw.isMetaPressed;
    final shift = hw.isShiftPressed;
    final key = event.logicalKey;
    // Handle common keyboard aliases for Ctrl++ / numpad zoom chords even when
    // Shift is held to type '+' on US layouts.
    if (ctrl) {
      if (key == LogicalKeyboardKey.add ||
          key == LogicalKeyboardKey.numpadAdd ||
          (shift && key == LogicalKeyboardKey.equal)) {
        _runAction('zoomIn');
        return;
      }
      if (key == LogicalKeyboardKey.numpadSubtract) {
        _runAction('zoomOut');
        return;
      }
      if (key == LogicalKeyboardKey.numpad0) {
        _runAction('zoomReset');
        return;
      }
    }
    for (final e in _shortcuts.entries) {
      final b = e.value;
      if (b.keyId == key.keyId &&
          b.ctrl == ctrl &&
          b.shift == shift) {
        _runAction(e.key);
        return;
      }
    }
  }

  void _zoomStep(double factor) {
    final cx = _lastVw > 0 ? _lastVw / 2 : 400.0;
    final cy = _lastVh > 0 ? _lastVh / 2 : 300.0;
    _userTransformed = true;
    vp.zoomAt(factor, cx, cy);
  }

  void _fitPage() {
    if (_lastVw > 0 && _lastVh > 0) {
      _userTransformed = false;
      vp.fit(pageW, pageH, _lastVw, _lastVh);
    }
  }

  void _runAction(String action) {
    switch (action) {
      case 'undo':
        _undo();
      case 'redo':
        _redo();
      case 'pen':
        setState(() {
          _mode = 'draw';
          _toolId = 'core.pen';
        });
      case 'eraser':
        setState(() {
          _mode = 'draw';
          _toolId = 'core.eraser';
        });
      case 'fill':
        setState(() => _mode = 'fill');
      case 'select':
        setState(() => _mode = 'select');
      case 'copy':
        _selCopy();
      case 'paste':
        _selPaste();
      case 'eraseSel':
        _selErase();
      case 'deselect':
        _selClear();
      case 'sizeDown':
        setState(() => _size = (_size - 1).clamp(2, 32).toDouble());
      case 'sizeUp':
        setState(() => _size = (_size + 1).clamp(2, 32).toDouble());
      case 'flipH':
        _selFlip(true);
      case 'flipV':
        _selFlip(false);
      case 'rotate':
        _selRotate();
      case 'zoomIn':
        _zoomStep(1.25);
      case 'zoomOut':
        _zoomStep(1 / 1.25);
      case 'zoomReset':
        _fitPage();
      case 'help':
        _openHelp();
    }
  }

  /// Slice J: per-page gutter + border thickness dialog.
  Future<void> _openPageSetup() async {
    final pid = _pageId;
    if (pid == null) return;
    final res = await showDialog<(double, double)>(
      context: context,
      builder: (context) =>
          _PageSetupDialog(gutter: _setupGutter, border: _borderWidth),
    );
    if (res == null) return;
    await widget.library
        .applyPageSetup(widget.book.id, pid, res.$1, res.$2);
    setState(() {
      _setupGutter = res.$1;
      _borderWidth = res.$2;
    });
    await _refreshCells();
  }

  Future<void> _openHelp() async {
    await showDialog<void>(
      context: context,
      builder: (context) => _HelpDialog(
        shortcuts: _shortcuts,
        onRebind: () async {
          final updated = await showDialog<Map<String, ShortcutBinding>>(
            context: context,
            builder: (context) => _RebindDialog(shortcuts: Map.of(_shortcuts)),
          );
          if (updated != null && mounted) {
            setState(() => _shortcuts = updated);
            await _saveShortcuts();
          }
        },
      ),
    );
  }

  Future<void> _boot() async {
    var pages = await widget.library.pages(widget.book.id);
    if (pages.isEmpty) {
      final p = await widget.library.addPage(widget.book.id);
      if (p != null) pages = <PageRefDto>[p];
    }
    if (!mounted) return;
    setState(() => _pages = pages);
    final initial = widget.initialPage;
    final String? first = pages.any((p) => p.id == initial)
        ? initial
        : (pages.isEmpty ? null : pages.first.id);
    if (first != null) await _openPage(first);
  }

  Future<void> _openPage(String id) async {
    await _saveAndCloseCurrent();
    final surface = await widget.library.pageOpen(widget.book.id, id);
    if (!mounted) return;
    tiles = FfiTileImages();
    // BUG-R3-01: upload the tiles restored from disk so a reopened page
    // renders before any new stroke.
    final initial = await widget.backend.surfaceTiles(surface);
    if (!mounted) return;
    if (initial.isNotEmpty) {
      await tiles.uploadDirty(initial, tileSize);
    }
    _ctrl = StrokeController(
      backend: widget.backend,
      surface: surface,
      images: tiles,
    );
    _surface = surface;
    _pageId = id;
    // slice J: page setup (gutter + border thickness) precedes border render
    final st = await widget.library.fetchPageSetup(widget.book.id, id);
    if (st != null) {
      _setupGutter = st.gutter;
      _borderWidth = st.borderWidth;
    }
    final cellJson = await widget.library.cells(widget.book.id, id);
    final borders = await _bordersFor(cellJson);
    if (!mounted) return;
    setState(() {
      _cellJson = cellJson;
      _cellBorders = borders;
    });
    await _refreshHistory();
    await _clipGutters();
  }

  /// Cell JSON -> border polylines over FFI. Shape schema (unified with
  /// `gpen-core::cells`): `{kind, points: [flat x,y,...]}` where rect/ellipse
  /// carry two diagonal corners and polygon/freehand a vertex list; the
  /// legacy `{x,y,w,h}` rect form from `library_add_cell` is still accepted.
  Future<List<List<Offset>>> _bordersFor(List<String> cellJson) async {
    final out = <List<Offset>>[];
    for (final raw in cellJson) {
      try {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        final shape = map['shape'] as Map<String, dynamic>?;
        if (shape == null) continue;
        final kind = switch (shape['kind'] as String?) {
          'ellipse' => CellKindDto.ellipse,
          'polygon' => CellKindDto.polygon,
          'freehand' => CellKindDto.freehand,
          _ => CellKindDto.rect,
        };
        final pts = <PtDto>[];
        final flat = shape['points'];
        if (flat is List && flat.length >= 4) {
          for (var i = 0; i + 1 < flat.length; i += 2) {
            pts.add(PtDto(
              x: (flat[i] as num).toDouble(),
              y: (flat[i + 1] as num).toDouble(),
            ));
          }
        } else if (shape['x'] != null) {
          // legacy rect {x, y, w, h} -> two diagonal corners
          final x = (shape['x'] as num).toDouble();
          final y = (shape['y'] as num).toDouble();
          final w = (shape['w'] as num).toDouble();
          final h = (shape['h'] as num).toDouble();
          pts.addAll([PtDto(x: x, y: y), PtDto(x: x + w, y: y + h)]);
        } else {
          continue;
        }
        if (pts.length < 2) continue;
        final lines = await cellBorderPolylines(
          shape: CellShapeDto(kind: kind, points: pts),
          border: CellBorderDto(
              style: BorderStyleDto.solid,
              width: _borderWidth,
              texture: false),
          seed: 7,
        );
        for (final flat in lines) {
          final poly = <Offset>[];
          for (var i = 0; i + 1 < flat.length; i += 2) {
            poly.add(Offset(flat[i], flat[i + 1]));
          }
          if (poly.length >= 2) out.add(poly);
        }
      } catch (_) {
        // foreign cell json: skip rather than crash the editor
      }
    }
    return out;
  }

  Future<void> _saveAndCloseCurrent() async {
    final s = _surface;
    final pid = _pageId;
    _surface = null;
    _pageId = null;
    _ctrl = null;
    tiles.dispose();
    tiles = FfiTileImages();
    if (s != null && pid != null) {
      await widget.library.pageSave(s, widget.book.id, pid);
      await widget.backend.closeSurface(s);
    }
  }

  @override
  void dispose() {
    _antsTimer?.cancel();
    _antsTimer = null;
    _keyFocus.dispose();
    final s = _surface;
    final pid = _pageId;
    final c = _ctrl;
    _surface = null;
    _pageId = null;
    if (c != null && _drawing) {
      _feedQ = _feedQ.then((_) => c.end());
    }
    if (s != null && pid != null) {
      // BUG-R3-04/BUG-16: flush behind the feed queue, then release the Rust
      // surface so a fast reopen cannot race an unawaited save.
      _feedQ = _feedQ.then((_) async {
        await widget.library.pageSave(s, widget.book.id, pid);
        await widget.backend.closeSurface(s);
      });
    }
    tiles.dispose();
    super.dispose();
  }

  /// UX-R3-02: confirmation gate for destructive page deletes.
  Future<bool> _confirmDelete(String title, String body) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _newPage() async {
    final p = await widget.library.addPage(widget.book.id);
    if (p == null || !mounted) return;
    setState(() => _pages = <PageRefDto>[..._pages, p]);
    await _openPage(p.id);
  }

  Future<void> _removePage(String id) async {
    if (_pages.length <= 1) return;
    await widget.library.deletePage(widget.book.id, id);
    if (!mounted) return;
    final pages = await widget.library.pages(widget.book.id);
    setState(() => _pages = pages);
    if (id == _pageId && pages.isNotEmpty) {
      await _openPage(pages.first.id);
    }
  }

  Future<void> _refreshCells() async {
    final pid = _pageId;
    if (pid == null) return;
    final cellJson = await widget.library.cells(widget.book.id, pid);
    final borders = await _bordersFor(cellJson);
    if (!mounted) return;
    setState(() {
      _cellJson = cellJson;
      _cellBorders = borders;
    });
    await _clipGutters();
  }

  Future<void> _addCell() async {
    final pid = _pageId;
    if (pid == null) return;
    await widget.library.addCell(widget.book.id, pid);
    await _refreshCells();
  }

  /// Stock panel-grid template picker (gpen-core cells templates).
  Future<void> _pickLayout() async {
    final pid = _pageId;
    if (pid == null) return;
    final templateId = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _TemplatePickerSheet(
        templates: widget.templateLoader(),
        shapesOf: widget.cellShapeLoader,
      ),
    );
    if (templateId == null) return;
    await widget.library.applyTemplate(widget.book.id, pid, templateId);
    await _refreshCells();
  }

  /// Custom rows×cols grid with a consistent gutter (comic-convention
  /// layout: uniform gutters inside the safe content box).
  Future<void> _pickGrid() async {
    final pid = _pageId;
    if (pid == null) return;
    final res = await showDialog<(int, int, double)>(
      context: context,
      builder: (context) =>
          _GridDialog(initialGutter: _setupGutter),
    );
    if (res == null) return;
    await widget.library.addGrid(widget.book.id, pid, res.$1, res.$2, res.$3);
    await _refreshCells();
  }

  void _cancelPolygon() => setState(() {
        _polyMode = false;
        _polyPts.clear();
      });

  Future<void> _finishPolygon() async {
    final pid = _pageId;
    if (pid == null || _polyPts.length < 3) return;
    final pts = <double>[
      for (final p in _polyPts) ...[p.dx, p.dy],
    ];
    await widget.library.addShape(widget.book.id, pid, 'polygon', pts);
    setState(() {
      _polyMode = false;
      _polyPts.clear();
    });
    await _refreshCells();
  }

  /// Page-space vertices of the selected cell (for the drag-edit overlay).
  List<Offset>? get _selectedVertices {
    final id = _selectedCellId;
    if (id == null) return null;
    for (final raw in _cellJson) {
      if (_cellId(raw) != id) continue;
      try {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        final shape = map['shape'] as Map<String, dynamic>?;
        final flat = shape?['points'];
        if (flat is! List) return const [];
        return [
          for (var i = 0; i + 1 < flat.length; i += 2)
            Offset(
              (flat[i] as num).toDouble(),
              (flat[i + 1] as num).toDouble(),
            ),
        ];
      } catch (_) {
        return const [];
      }
    }
    return null;
  }

  /// Vertex handles to draw (selected cell + live drag preview).
  List<Offset> _vertexHandles() {
    if (!_vertexEdit) return const [];
    final pts = _selectedVertices;
    if (pts == null || pts.isEmpty) return const [];
    final drag = _dragVertex;
    final pos = _dragPos;
    if (drag == null || pos == null) return pts;
    return [
      for (var i = 0; i < pts.length; i++) i == drag ? pos : pts[i],
    ];
  }

  /// Nearest vertex handle to a screen point, within 16px, or null.
  int? _nearestVertex(Offset local) {
    final pts = _selectedVertices;
    if (!_vertexEdit || pts == null) return null;
    int best = -1;
    var bestD = 16.0;
    for (var i = 0; i < pts.length; i++) {
      final d = (vp.pageToScreen(pts[i]) - local).distance;
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    return best < 0 ? null : best;
  }

  Future<void> _commitVertex(int index, Offset pos) async {
    final pid = _pageId;
    final id = _selectedCellId;
    if (pid == null || id == null) return;
    await widget.library.moveVertex(widget.book.id, pid, id, index, pos.dx, pos.dy);
    await _refreshCells();
  }

  Future<void> _deleteCell(String id) async {
    final pid = _pageId;
    if (pid == null) return;
    await widget.library.deleteCell(widget.book.id, pid, id);
    await _refreshCells();
  }

  void _feedSample(PointerEvent e) {
    final c = _ctrl;
    if (c == null) return;
    final now = _clock.elapsedMicroseconds / 1000.0;
    final page = vp.screenToPage(e.localPosition);
    // BUG-R3-04: real platform samples (pressure/tilt/kind/buttons) with the
    // 0.5 sentinel for mouse / pressure-less devices, mirroring StylusLabPage.
    final mouseLike = e.kind == PointerDeviceKind.mouse || e.pressure == 0.0;
    final sample = SampleDto(
      x: page.dx,
      y: page.dy,
      t: now,
      pressure: mouseLike ? 0.5 : e.pressure.clamp(0.0, 1.0),
      pointerKind: switch (e.kind) {
        PointerDeviceKind.stylus => PointerKindDto.pen,
        PointerDeviceKind.touch => PointerKindDto.touch,
        PointerDeviceKind.invertedStylus => PointerKindDto.invertedStylus,
        _ => PointerKindDto.mouse,
      },
      buttons: e.buttons,
      // Flutter exposes scalar tilt/orientation on PointerEvent (no axis
      // components); feed tilt as X, keep Y neutral until platform data lands.
      tiltX: e.tilt,
      tiltY: 0.0,
    );
    _feedQ = _feedQ.then((_) => c.feed([sample]));
  }

  bool _isDrawKind(PointerDeviceKind k) =>
      k == PointerDeviceKind.stylus ||
      k == PointerDeviceKind.mouse ||
      k == PointerDeviceKind.invertedStylus;

  ToolConfigDto _config() => ToolConfigDto(
        colorR: (_color.r * 255).round(),
        colorG: (_color.g * 255).round(),
        colorB: (_color.b * 255).round(),
        size: _size,
      );

  @override
  Widget build(BuildContext context) {
    // Slice H: the editor owns keyboard focus so shortcuts dispatch here.
    return KeyboardListener(
      focusNode: _keyFocus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Column(
        children: [
          _toolbar(context),
        Expanded(
          child: Row(
            children: [
              _pageList(),
              const VerticalDivider(width: 1),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final vw = constraints.maxWidth;
                    final vh = constraints.maxHeight;
                    // Pan clamp bounds: the page can never be panned out of
                    // this pane (user report: it slid toward the bars).
                    vp.setBounds(vw, vh, pageW, pageH);
                    if (vw > 120 && vh > 120) {
                      if (!_fitted ||
                          (!_userTransformed &&
                              (vw != _lastVw || vh != _lastVh))) {
                        vp.fit(pageW, pageH, vw, vh, notify: false);
                        _fitted = true;
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) vp.notify();
                        });
                      }
                      _lastVw = vw;
                      _lastVh = vh;
                    }
                    return ClipRect(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                        // UX-R3-01: comic-paper sheet under the raster so
                        // dark ink stays visible; repaints on vp transforms.
                        CustomPaint(
                          painter: _PaperPainter(vp, pageW, pageH),
                        ),
                        Listener(
                          onPointerDown: (e) {
                            _kind = e.kind;
                            if (e.buttons == kMiddleMouseButton) {
                              // Desktop parity (old web app): middle-drag
                              // pans the page in any mode, never strokes.
                              _userTransformed = true;
                              _panDrag = true;
                              _panLast = e.position;
                              return;
                            }
                            if (_polyMode) {
                              // polygon placement: every tap is a corner
                              _polyPts.add(vp.screenToPage(e.localPosition));
                              setState(() {});
                              return;
                            }
                            if (_mode == 'fill') {
                              _floodAt(vp.screenToPage(e.localPosition));
                              return;
                            }
                            if (_mode == 'select') {
                              final p = vp.screenToPage(e.localPosition);
                              if (_selShapeTool == 'magic') {
                                _magicSelect(p);
                              } else {
                                setState(() {
                                  _selDragStart = p;
                                  _selDragNow = p;
                                });
                              }
                              return;
                            }
                            if (_vertexEdit && _isDrawKind(e.kind)) {
                              final idx = _nearestVertex(e.localPosition);
                              if (idx != null) {
                                setState(() {
                                  _dragVertex = idx;
                                  _dragPos = vp.screenToPage(e.localPosition);
                                });
                                return;
                              }
                            }
                            if (_isDrawKind(e.kind)) {
                              _drawing = true;
                              _clock
                                ..reset()
                                ..start();
                              final tool =
                                  e.kind == PointerDeviceKind.invertedStylus
                                      ? 'core.eraser'
                                      : _toolId;
                              final c = _ctrl;
                              if (c != null) {
                                // BUG-R3-04: queue begin + the down sample so
                                // fast strokes never feed a null session and
                                // taps place a dot.
                                _feedQ = _feedQ
                                    .then((_) => c.begin(tool, config: _config()));
                                _feedSample(e);
                              }
                            }
                          },
                          onPointerMove: (e) {
                            if (_panDrag) {
                              final last = _panLast;
                              if (last != null) {
                                vp.panBy(e.position.dx - last.dx,
                                    e.position.dy - last.dy);
                              }
                              _panLast = e.position;
                              return;
                            }
                            if (_selDragStart != null) {
                              setState(() => _selDragNow =
                                  vp.screenToPage(e.localPosition));
                              return;
                            }
                            if (_dragVertex != null) {
                              setState(() =>
                                  _dragPos = vp.screenToPage(e.localPosition));
                              return;
                            }
                            if (_drawing) _feedSample(e);
                          },
                          onPointerUp: (_) {
                            if (_panDrag) {
                              _panDrag = false;
                              _panLast = null;
                              return;
                            }
                            if (_selDragStart != null) {
                              _commitShapeDrag();
                              return;
                            }
                            if (_dragVertex != null) {
                              final idx = _dragVertex!;
                              final pos = _dragPos;
                              setState(() {
                                _dragVertex = null;
                                _dragPos = null;
                              });
                              if (pos != null) _commitVertex(idx, pos);
                              return;
                            }
                            if (_drawing) {
                              _drawing = false;
                              final c = _ctrl;
                              if (c != null) {
                                // undo depth refreshes once the stroke closed,
                                // then the gutter clip trims stray ink
                                c.end().then((_) async {
                                  await _refreshHistory();
                                  await _clipGutters();
                                });
                              }
                            }
                          },
                          onPointerCancel: (_) {
                            // BUG-R3-04: palm rejection / system takeover must
                            // not leave the stroke session open.
                            _panDrag = false;
                            _panLast = null;
                            if (_drawing) {
                              _drawing = false;
                              final c = _ctrl;
                              if (c != null) {
                                _feedQ = _feedQ
                                    .then((_) => c.end())
                                    .then((_) => _refreshHistory());
                              }
                            }
                          },
                          onPointerPanZoomStart: (e) {
                            // Native desktop (Linux/macOS/Windows) trackpads
                            // deliver two-finger pan/pinch via PanZoom events
                            // without firing onPointerDown — handle them here
                            // so a prior mouse click never leaves _kind stuck
                            // on mouse and drops trackpad pinch zoom.
                            _kind = e.kind;
                            _trackpadPanZoom = true;
                            _lastTrackpadScale = 1.0;
                            _lastTrackpadRot = 0.0;
                          },
                          onPointerPanZoomUpdate: (e) {
                            _userTransformed = true;
                            if (e.panDelta != Offset.zero) {
                              vp.panBy(e.panDelta.dx, e.panDelta.dy);
                            }
                            if (e.scale.isFinite &&
                                e.scale > 0 &&
                                _lastTrackpadScale > 0 &&
                                e.scale != _lastTrackpadScale) {
                              vp.zoomAt(
                                e.scale / _lastTrackpadScale,
                                e.localPosition.dx,
                                e.localPosition.dy,
                              );
                            }
                            if (e.rotation.isFinite &&
                                e.rotation != _lastTrackpadRot) {
                              vp.rotateAt(
                                e.rotation - _lastTrackpadRot,
                                e.localPosition.dx,
                                e.localPosition.dy,
                              );
                            }
                            _lastTrackpadScale =
                                e.scale.isFinite && e.scale > 0 ? e.scale : 1.0;
                            _lastTrackpadRot =
                                e.rotation.isFinite ? e.rotation : 0.0;
                          },
                          onPointerPanZoomEnd: (_) {
                            _trackpadPanZoom = false;
                            _lastTrackpadScale = 1.0;
                            _lastTrackpadRot = 0.0;
                          },
                          onPointerSignal: (e) {
                            _userTransformed = true;
                            if (e is PointerScaleEvent) {
                              // Web engine converts trackpad pinch and
                              // ctrl+wheel into a SCALE signal; InteractiveViewer
                              // convention: `scale` is the per-event factor.
                              if (e.scale.isFinite && e.scale > 0) {
                                vp.zoomAt(
                                  e.scale,
                                  e.localPosition.dx,
                                  e.localPosition.dy,
                                );
                              }
                              return;
                            }
                            if (e is! PointerScrollEvent) return;
                            // Browser convention: a plain wheel / two-finger
                            // trackpad scroll PANS the page; Ctrl/Cmd+wheel
                            // zooms smoothly at the cursor.
                            final hw = HardwareKeyboard.instance;
                            if (hw.isControlPressed || hw.isMetaPressed) {
                              if (e.scrollDelta.dy != 0) {
                                final factor = math
                                    .exp(-e.scrollDelta.dy * 0.002)
                                    .clamp(0.5, 2.0);
                                vp.zoomAt(
                                  factor,
                                  e.localPosition.dx,
                                  e.localPosition.dy,
                                );
                              }
                            } else {
                              vp.panBy(-e.scrollDelta.dx, -e.scrollDelta.dy);
                            }
                          },
                          child: GestureDetector(
                            onScaleStart: (_) {
                              _lastScale = 1;
                              _lastRot = 0;
                            },
                            onScaleUpdate: (s) {
                              // Trackpad pan/pinch is already applied by
                              // Listener.onPointerPanZoomUpdate; avoid double
                              // scaling/panning.
                              if (_trackpadPanZoom ||
                                  _kind == PointerDeviceKind.trackpad) {
                                return;
                              }
                              if (_polyMode || _mode == 'select') {
                                return; // taps/drag place corners + shapes
                              }
                              final kind = _kind;
                              if (kind != null && _isDrawKind(kind)) return;
                              _userTransformed = true;
                              vp.panBy(
                                  s.focalPointDelta.dx, s.focalPointDelta.dy);
                              if (_lastScale > 0 && s.scale != _lastScale) {
                                vp.zoomAt(s.scale / _lastScale,
                                    s.localFocalPoint.dx, s.localFocalPoint.dy);
                              }
                              if (s.rotation != _lastRot) {
                                vp.rotateAt(s.rotation - _lastRot,
                                    s.localFocalPoint.dx, s.localFocalPoint.dy);
                              }
                              _lastScale = s.scale > 0 ? s.scale : 1;
                              _lastRot = s.rotation;
                            },
                            child: RepaintBoundary(
                              child: RasterPane(
                                tiles: tiles,
                                tileSize: tileSize,
                                viewport: vp,
                              ),
                            ),
                          ),
                        ),
                        IgnorePointer(
                          child: CustomPaint(
                            painter: _CellOverlayPainter(
                              _cellBorders,
                              vp,
                              polyPts: _polyPts,
                              handles: _vertexHandles(),
                              selRect: _selDragStart != null &&
                                      _selDragNow != null
                                  ? Rect.fromPoints(
                                      _selDragStart!, _selDragNow!)
                                  : null,
                            ),
                          ),
                        ),
                        if (_polyMode)
                          Positioned(
                            top: 8,
                            left: 0,
                            right: 0,
                            child: Center(
                              child: Material(
                                color:
                                    Theme.of(context).colorScheme.inverseSurface,
                                borderRadius: BorderRadius.circular(8),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 6),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        'Polygon cell: tap to add corners '
                                        '(${_polyPts.length})',
                                        style: TextStyle(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onInverseSurface,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      TextButton(
                                        onPressed: _polyPts.length >= 3
                                            ? _finishPolygon
                                            : null,
                                        child: const Text('Finish'),
                                      ),
                                      TextButton(
                                        onPressed: _cancelPolygon,
                                        child: const Text('Cancel'),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (_selMask != null ||
                            (_selDragStart != null && _selDragNow != null))
                          IgnorePointer(
                            child: CustomPaint(
                              painter: _AntsHostPainter(
                                vp,
                                AntsPainter(
                                  edges: _selMask == null
                                      ? const []
                                      : maskEdgeOffsets(_selMask!),
                                  phase: _antsPhase,
                                  scale: vp.scale,
                                ),
                              ),
                            ),
                          ),
                        if (_selMask != null)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 8,
                            child: Center(
                              child: Material(
                                elevation: 4,
                                borderRadius: BorderRadius.circular(10),
                                color: Theme.of(context)
                                    .colorScheme
                                    .surfaceContainer,
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      _selBtn('Copy selection', Icons.copy,
                                          _selCopy),
                                      _selBtn(
                                          'Paste selection',
                                          Icons.content_paste,
                                          _selPaste),
                                      _selBtn('Flip horizontal', Icons.flip,
                                          () => _selFlip(true)),
                                      _selBtn(
                                          'Flip vertical',
                                          Icons.flip,
                                          () => _selFlip(false)),
                                      _selBtn('Rotate 90',
                                          Icons.rotate_90_degrees_cw, _selRotate),
                                      _selBtn('Grow',
                                          Icons.add_circle_outline, _selGrow),
                                      _selBtn('Shrink',
                                          Icons.remove_circle_outline,
                                          _selShrink),
                                      _selBtn(
                                          'Erase', Icons.delete_outline, _selErase),
                                      _selBtn(
                                          'Invert', Icons.invert_colors, _selInvert),
                                      _selBtn('Recolor with ink',
                                          Icons.colorize, _selRecolor),
                                      _selBtn(
                                          'Deselect', Icons.close, _selClear),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
            if (_cellJson.isNotEmpty) _cellStrip(context),
          ],
        ),
      );
  }

  Widget _toolbar(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            IconButton(
              tooltip: 'Undo',
              onPressed: _histUndo > 0 ? _undo : null,
              icon: const Icon(Icons.undo),
            ),
            IconButton(
              tooltip: 'Redo',
              onPressed: _histRedo > 0 ? _redo : null,
              icon: const Icon(Icons.redo),
            ),
            IconButton(
              tooltip: 'Shortcuts & settings',
              onPressed: _openHelp,
              icon: const Icon(Icons.help_outline),
            ),
            IconButton(
              tooltip: 'Page setup',
              onPressed: _pageId == null ? null : _openPageSetup,
              icon: const Icon(Icons.tune),
            ),
            IconButton(
              tooltip: 'Zoom out (Ctrl+-)',
              onPressed: () => _zoomStep(1 / 1.25),
              icon: const Icon(Icons.zoom_out),
            ),
            ListenableBuilder(
              listenable: vp,
              builder: (context, _) => Tooltip(
                message: 'Fit page width (Ctrl+0)',
                child: TextButton(
                  onPressed: _fitPage,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(52, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  child: Text('${(vp.scale * 100).round()}%'),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Zoom in (Ctrl+=)',
              onPressed: () => _zoomStep(1.25),
              icon: const Icon(Icons.zoom_in),
            ),
            // Tool palette (UX-R3-03): paintable CORE_PACK tools; the active
            // one seeds the size slider, inverted stylus still forces eraser.
            for (final t in _tools)
              Semantics(
                button: true,
                selected: _toolId == t.id,
                label: 'Tool: ${t.name}',
                child: Tooltip(
                  message: t.name,
                  // UX-R3-02: >= 44dp hit box per DESIGN §6.26
                  child: InkWell(
                    onTap: () => setState(() {
                      _toolId = t.id;
                      // User report: picking a palette tool must exit fill/
                      // select mode, otherwise the canvas keeps flooding.
                      _mode = 'draw';
                    }),
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: Icon(
                          toolIcon(t.id),
                          color: _toolId == t.id
                              ? Theme.of(context).colorScheme.primary
                              : null,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            // Fill tap + selection tool (long-press opens the shape popup).
            Semantics(
              button: true,
              selected: _mode == 'fill',
              label: 'Tool: fill',
              child: Tooltip(
                message: 'Fill',
                child: InkWell(
                  onTap: () => setState(
                      () => _mode = _mode == 'fill' ? 'draw' : 'fill'),
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: Icon(
                        Icons.format_color_fill,
                        color: _mode == 'fill'
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Semantics(
              button: true,
              selected: _mode == 'select',
              label: 'Tool: select (long-press for shapes)',
              child: Tooltip(
                message: 'Select — long-press for shapes',
                child: InkWell(
                  key: _selectKey,
                  onTap: () => setState(() =>
                      _mode = _mode == 'select' ? 'draw' : 'select'),
                  onLongPress: _showSelMenu,
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: Icon(
                        Icons.crop_free,
                        color: _mode == 'select'
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // Current ink chip: opens the full palette dialog (GIMP/Inkscape
            // convention: swatch grid + HSV custom picker).
            Tooltip(
              message: 'Ink: ${colorName(_color)}',
              child: InkWell(
                onTap: _openInkPalette,
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: _color,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Theme.of(context).colorScheme.primary,
                          width: 2,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(
              width: 110,
              child: Slider(
                value: _size,
                min: 2,
                max: 32,
                label: _size.toStringAsFixed(0),
                onChanged: (v) => setState(() => _size = v),
              ),
            ),
            Text('${_size.toStringAsFixed(0)}px'),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.note_add),
              label: const Text('New page'),
              onPressed: _newPage,
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.delete_outline),
              label: const Text('Delete page'),
              onPressed: _pages.length > 1 && _pageId != null
                  ? () async {
                      if (await _confirmDelete(
                        'Delete page?',
                        'Page $_pageId and its raster tiles will be '
                            'deleted permanently.',
                      )) {
                        await _removePage(_pageId!);
                      }
                    }
                  : null,
            ),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.crop_square),
              label: const Text('Add cell'),
              onPressed: _pageId == null ? null : _addCell,
            ),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.grid_view),
              label: const Text('Layout'),
              onPressed: _pageId == null ? null : _pickLayout,
            ),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.grid_on),
              label: const Text('Grid'),
              onPressed: _pageId == null ? null : _pickGrid,
            ),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.polyline),
              label: const Text('Polygon'),
              onPressed: _pageId == null
                  ? null
                  : () => setState(() {
                        _polyMode = !_polyMode;
                        _polyPts.clear();
                      }),
            ),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.file_download_outlined),
              label: const Text('Export'),
              onPressed: _pageId == null
                  ? null
                  : () async {
                      // BUG-R3-05: exports read from disk, so flush the
                      // open surface's live ink before showing the dialog.
                      final s = _surface;
                      final pid = _pageId;
                      if (s != null && pid != null) {
                        await widget.library.pageSave(s, widget.book.id, pid);
                      }
                      if (!context.mounted) return;
                      await showDialog<void>(
                        context: context,
                        builder: (_) => _ExportDialog(
                          book: widget.book,
                          pageId: pid!,
                          exportBackend: widget.exportBackend,
                          shareBackend: widget.shareBackend,
                          providers: widget.providers,
                        ),
                      );
                    },
            ),
          ],
        ),
      ),
    );
  }

  Widget _pageList() {
    return SizedBox(
      width: 150,
      child: ListView.builder(
        itemCount: _pages.length,
        itemBuilder: (context, i) {
          final p = _pages[i];
          return ListTile(
            dense: true,
            selected: p.id == _pageId,
            title: Text(p.id),
            onTap: p.id == _pageId ? null : () => _openPage(p.id),
            trailing: _pages.length > 1
                ? IconButton(
                    icon: const Icon(Icons.close, size: 16),
                    // UX-R3-02: 44dp tap target + confirmation
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    onPressed: () async {
                      if (await _confirmDelete(
                        'Delete page?',
                        'Page ${p.id} and its raster tiles will be '
                            'deleted permanently.',
                      )) {
                        await _removePage(p.id);
                      }
                    },
                  )
                : null,
          );
        },
      ),
    );
  }

  Widget _cellStrip(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Wrap(
          spacing: 6,
          children: [
            for (final raw in _cellJson)
              InputChip(
                label: Text(_cellId(raw)),
                selected: _selectedCellId == _cellId(raw),
                onSelected: (_) => setState(() {
                  _selectedCellId =
                      _selectedCellId == _cellId(raw) ? null : _cellId(raw);
                  _vertexEdit = false;
                }),
                onDeleted: () => _deleteCell(_cellId(raw)),
              ),
            if (_selectedCellId != null)
              IconButton(
                tooltip: _vertexEdit
                    ? 'Done editing vertices'
                    : 'Edit vertices of $_selectedCellId',
                icon: Icon(_vertexEdit ? Icons.check : Icons.edit_attributes),
                onPressed: () => setState(() => _vertexEdit = !_vertexEdit),
              ),
          ],
        ),
      ),
    );
  }

  static String _cellId(String raw) {
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return map['id'] as String? ?? 'cell';
    } catch (_) {
      return 'cell';
    }
  }
}

/// Cell borders over the raster, under the same viewport transform.
class _CellOverlayPainter extends CustomPainter {
  _CellOverlayPainter(
    this.borders,
    this.vp, {
    this.polyPts = const [],
    this.handles = const [],
    this.selRect,
  }) : super(repaint: vp);

  final List<List<Offset>> borders;
  final CanvasViewport vp;

  /// In-progress polygon placement (page space).
  final List<Offset> polyPts;

  /// Vertex handles of the cell being drag-edited (page space).
  final List<Offset> handles;

  /// In-progress shape-selection drag box (page space).
  final Rect? selRect;

  @override
  void paint(Canvas canvas, Size size) {
    final s = vp.scale == 0 ? 1.0 : vp.scale;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(vp.offsetX, vp.offsetY);
    if (vp.rotation != 0) canvas.rotate(vp.rotation);
    canvas.scale(s);
    if (borders.isNotEmpty) {
      final paint = Paint()
        ..color = const Color(0xFF101014)
        ..style = PaintingStyle.stroke
        // Constant on-screen width: the canvas is scaled by vp.scale, so divide
        // the desired screen width back out (same trick as _PaperPainter).
        ..strokeWidth = 2 / s;
      for (final poly in borders) {
        if (poly.length < 2) continue;
        canvas.drawPath(Path()..addPolygon(poly, true), paint);
      }
    }
    if (polyPts.length >= 2) {
      final paint = Paint()
        ..color = const Color(0xFF1E88E5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2 / s;
      final path = Path()
        ..moveTo(polyPts.first.dx, polyPts.first.dy);
      for (final p in polyPts.skip(1)) {
        path.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(path, paint);
    }
    if (handles.isNotEmpty) {
      final dot = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill;
      final ring = Paint()
        ..color = const Color(0xFF101014)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5 / s;
      for (final h in handles) {
        canvas.drawCircle(h, 6 / s, dot);
        canvas.drawCircle(h, 6 / s, ring);
      }
    }
    final sel = selRect;
    if (sel != null) {
      canvas.drawRect(
        sel,
        Paint()
          ..color = const Color(0xFF3B82F6)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 / s,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CellOverlayPainter old) =>
      old.borders != borders ||
      old.polyPts != polyPts ||
      old.handles != handles ||
      old.selRect != selRect;
}

/// Draws an [AntsPainter] under the viewport transform so marching ants track
/// the page like every other overlay (stroke widths stay screen-constant).
class _AntsHostPainter extends CustomPainter {
  _AntsHostPainter(this.vp, this.ants) : super(repaint: vp);

  final CanvasViewport vp;
  final AntsPainter ants;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(vp.offsetX, vp.offsetY);
    if (vp.rotation != 0) canvas.rotate(vp.rotation);
    canvas.scale(vp.scale);
    ants.paint(canvas, size);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_AntsHostPainter old) => old.ants != ants;
}

/// Slice J: per-page gutter + border thickness dialog.
class _PageSetupDialog extends StatefulWidget {
  const _PageSetupDialog({required this.gutter, required this.border});

  final double gutter;
  final double border;

  @override
  State<_PageSetupDialog> createState() => _PageSetupDialogState();
}

class _PageSetupDialogState extends State<_PageSetupDialog> {
  late double _gutter = widget.gutter.clamp(0, 80);
  late double _border = widget.border.clamp(0, 12);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Page setup'),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                SizedBox(width: 110, child: Text('Gutter: ${_gutter.round()}')),
                Expanded(
                  child: Slider(
                    min: 0,
                    max: 80,
                    value: _gutter,
                    divisions: 80,
                    label: '${_gutter.round()}',
                    onChanged: (v) => setState(() => _gutter = v),
                  ),
                ),
              ],
            ),
            Row(
              children: [
                SizedBox(
                    width: 110, child: Text('Border: ${_border.toStringAsFixed(1)}')),
                Expanded(
                  child: Slider(
                    min: 0,
                    max: 12,
                    value: _border,
                    divisions: 24,
                    label: _border.toStringAsFixed(1),
                    onChanged: (v) => setState(() => _border = v),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, (_gutter, _border)),
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

/// Custom panel grid builder: rows/cols + one consistent gutter; the core
/// endpoint enforces the safe content box and uniform cell sizes.
class _GridDialog extends StatefulWidget {
  const _GridDialog({this.initialGutter = 20});

  /// Seeded from the page setup gutter (slice J).
  final double initialGutter;

  @override
  State<_GridDialog> createState() => _GridDialogState();
}

class _GridDialogState extends State<_GridDialog> {
  double _rows = 3;
  double _cols = 2;
  late double _gutter;

  @override
  void initState() {
    super.initState();
    _gutter = widget.initialGutter.clamp(0, 60);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Panel grid'),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _slider('Rows', _rows, 1, 8, (v) => setState(() => _rows = v)),
            _slider('Columns', _cols, 1, 8, (v) => setState(() => _cols = v)),
            _slider('Gutter (px)', _gutter, 0, 60,
                (v) => setState(() => _gutter = v)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            (_rows.round(), _cols.round(), _gutter.roundToDouble()),
          ),
          child: const Text('Add grid'),
        ),
      ],
    );
  }

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged,
  ) {
    return Row(
      children: [
        SizedBox(width: 96, child: Text('$label: ${value.round()}')),
        Expanded(
          child: Slider(
            value: value,
            min: min,
            max: max,
            divisions: (max - min).round(),
            label: '${value.round()}',
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}

/// Stock panel-grid picker: template names + mini page previews.
class _TemplatePickerSheet extends StatelessWidget {
  const _TemplatePickerSheet({required this.templates, required this.shapesOf});

  final Future<List<TemplateDto>> templates;
  final Future<List<CellShapeDto>> Function(String id) shapesOf;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.6,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                'Page layout',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            Expanded(
              child: FutureBuilder(
                future: templates,
                builder: (context, snap) {
                  final templates = snap.data ?? const <TemplateDto>[];
                  if (!snap.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  return ListView.separated(
                    itemCount: templates.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final t = templates[i];
                      return ListTile(
                        leading: _TemplatePreview(id: t.id, shapesOf: shapesOf),
                        title: Text(t.name),
                        onTap: () => Navigator.pop(context, t.id),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Mini page preview of a template's cell shapes (page space scaled down).
class _TemplatePreview extends StatelessWidget {
  const _TemplatePreview({required this.id, required this.shapesOf});

  final String id;
  final Future<List<CellShapeDto>> Function(String id) shapesOf;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: shapesOf(id),
      builder: (context, snap) => CustomPaint(
        size: const Size(36, 50),
        painter: _TemplatePreviewPainter(snap.data ?? const <CellShapeDto>[]),
      ),
    );
  }
}

class _TemplatePreviewPainter extends CustomPainter {
  _TemplatePreviewPainter(this.shapes);

  final List<CellShapeDto> shapes;

  @override
  void paint(Canvas canvas, Size size) {
    const pageW = 1600.0;
    const pageH = 2200.0;
    final outline = Paint()
      ..color = const Color(0xFF101014)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final fill = Paint()..color = const Color(0x11000000);
    canvas.scale(size.width / pageW);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, pageW, pageH),
      Paint()
        ..color = const Color(0xFFEEEEEE)
        ..style = PaintingStyle.fill,
    );
    for (final shape in shapes) {
      final pts = shape.points;
      if (pts.isEmpty) continue;
      if (shape.kind == CellKindDto.rect || shape.kind == CellKindDto.ellipse) {
        if (pts.length < 2) continue;
        final r = Rect.fromPoints(
          Offset(pts[0].x, pts[0].y),
          Offset(pts[1].x, pts[1].y),
        );
        final draw = shape.kind == CellKindDto.ellipse
            ? canvas.drawOval
            : canvas.drawRect;
        draw(r, fill);
        draw(r, outline);
      } else {
        final path = Path()
          ..moveTo(pts[0].x, pts[0].y);
        for (var i = 1; i < pts.length; i++) {
          path.lineTo(pts[i].x, pts[i].y);
        }
        path.close();
        canvas.drawPath(path, fill);
        canvas.drawPath(path, outline);
      }
    }
  }

  @override
  bool shouldRepaint(_TemplatePreviewPainter old) => old.shapes != shapes;
}

/// Default template/shape loaders (FFI), guarded so a missing native lib
/// degrades to an empty list instead of throwing inside build.
Future<List<TemplateDto>> loadStockTemplates() async {
  try {
    return await cellTemplates();
  } catch (_) {
    return const [];
  }
}

/// Paintable tool palette loader (see [loadStockTemplates]).
Future<List<ToolDto>> loadStockTools() async {
  try {
    return await toolsList();
  } catch (_) {
    return const [];
  }
}

/// Toolbar icon per CORE_PACK tool id (palette falls back for new tools).
IconData toolIcon(String id) => switch (id) {
      'core.pen' => Icons.edit,
      'core.pencil' => Icons.create,
      'core.brush' => Icons.brush,
      'core.eraser' => Icons.cleaning_services,
      'core.pastel' => Icons.palette,
      'core.chalk' => Icons.gradient,
      'core.flatbrush' => Icons.format_color_fill,
      'core.airbrush' => Icons.air,
      'core.stamp' => Icons.star_border,
      'core.smudge' => Icons.blur_on,
      _ => Icons.create,
    };

Future<List<CellShapeDto>> loadStockTemplateShapes(String id) async {
  try {
    return await cellTemplateShapes(id: id, w: 1600, h: 2200);
  } catch (_) {
    return const [];
  }
}

/// Storage provider picker: kind dropdown, per-kind fields, save+activate and
/// sync-now with a plain-text report. iCloud shows its capability probe state
/// instead of fields (native-shell only, AGENTS.md rule 5).
class StorageDialog extends StatefulWidget {
  const StorageDialog({super.key, required this.providers});

  final ProvidersBackend providers;

  @override
  State<StorageDialog> createState() => _StorageDialogState();
}

class _StorageDialogState extends State<StorageDialog> {
  List<ProviderRow> _rows = const [];
  String _active = 'local';
  String _kind = 'local';
  final TextEditingController _url = TextEditingController();
  final TextEditingController _user = TextEditingController();
  final TextEditingController _pass = TextEditingController();
  final TextEditingController _token = TextEditingController();
  final TextEditingController _folder = TextEditingController();
  String _report = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _url.dispose();
    _user.dispose();
    _pass.dispose();
    _token.dispose();
    _folder.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final rows = await widget.providers.list();
    final active = await widget.providers.active();
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _active = active;
      _kind = active;
    });
  }

  /// UX-R3-02: prefill the form from the saved (non-secret) config so users
  /// never re-type url/user/folder on reopen.
  void _prefill() {
    ProviderRow? row;
    for (final r in _rows) {
      if (r.kind == _kind) row = r;
    }
    if (row == null) return;
    _url.text = row.url;
    _user.text = row.user;
    _folder.text = row.folder;
  }

  Future<void> _save() async {
    // UX-R3-02: refuse to activate a provider this platform can't serve.
    ProviderRow? row;
    for (final r in _rows) {
      if (r.kind == _kind) row = r;
    }
    if (row != null && !row.available && _kind != 'local') {
      setState(() => _report = '$_kind is unavailable on this platform');
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.providers.configure(
        _kind,
        url: _url.text,
        user: _user.text,
        pass: _pass.text,
        token: _token.text,
        folder: _folder.text,
      );
      if (!mounted) return;
      setState(() => _report = 'Saved and activated: $_kind');
    } catch (e) {
      if (!mounted) return;
      setState(() => _report = 'Save failed: $e');
    }
    if (mounted) setState(() => _busy = false);
    await _load();
  }

  Future<void> _sync() async {
    setState(() => _busy = true);
    try {
      final r = await widget.providers.sync();
      if (!mounted) return;
      setState(() => _report = 'Synced: pushed ${r.pushed}, pulled ${r.pulled}'
          '${r.conflicts.isEmpty ? '' : ', conflicts ${r.conflicts.join(", ")}'}'
          '${r.errors.isEmpty ? '' : ', errors ${r.errors.join(", ")}'}');
    } catch (e) {
      if (!mounted) return;
      setState(() => _report = 'Sync failed: $e');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Storage providers'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownButtonFormField<String>(
              value: _rows.any((r) => r.kind == _kind) ? _kind : 'local',
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Provider'),
              items: [
                for (final r in _rows)
                  DropdownMenuItem(
                    // UX-R3-02: unavailable providers stay selectable for
                    // viewing but cannot be saved/activated.
                    enabled: r.available || r.kind == 'local',
                    value: r.kind,
                    child: Text(
                      '${r.label}'
                      '${r.kind == _active ? ' (active)' : ''}'
                      '${r.available ? '' : ' [unavailable]'}',
                    ),
                  ),
              ],
              onChanged: (v) {
                setState(() => _kind = v ?? 'local');
                _prefill();
              },
            ),
            if (_kind == 'webdav') ...[
              TextField(
                controller: _url,
                decoration: const InputDecoration(labelText: 'URL'),
              ),
              TextField(
                controller: _user,
                decoration: const InputDecoration(labelText: 'User'),
              ),
              TextField(
                controller: _pass,
                decoration: const InputDecoration(labelText: 'Password'),
                obscureText: true,
              ),
            ],
            if (_kind == 'googleDrive') ...[
              TextField(
                controller: _token,
                decoration: const InputDecoration(
                  labelText: 'Access token',
                  helperText: 'OAuth consent flow deferred; paste a token',
                ),
                obscureText: true,
              ),
              TextField(
                controller: _folder,
                decoration: const InputDecoration(labelText: 'Folder id'),
              ),
            ],
            if (_kind == 'iCloud')
              const Text(
                'iCloud Drive syncs through the native iOS shell (CloudKit). '
                'On this platform the provider reports unavailable.',
              ),
            if (_kind == 'local')
              const Text('Books live in the local library folder.'),
            if (_report.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_report),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
        OutlinedButton(
          onPressed: _busy ? null : _sync,
          child: const Text('Sync now'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: const Text('Save & activate'),
        ),
      ],
    );
  }
}

/// Export dialog: PNG/SVG/PDF radios, quality slider, destination dropdown
/// (local temp file or a storage provider, synced after storing) and email
/// via the OS share sheet. Gear opens the provider settings dialog.
class _ExportDialog extends StatefulWidget {
  const _ExportDialog({
    required this.book,
    required this.pageId,
    required this.exportBackend,
    required this.shareBackend,
    required this.providers,
  });

  final BookMetaDto book;
  final String pageId;
  final ExportBackend exportBackend;
  final ShareBackend shareBackend;
  final ProvidersBackend providers;

  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  String _format = 'png';
  bool _paper = true;
  bool _bleed = false;
  double _quality = 92;
  String _dest = 'local';
  List<ProviderRow> _rows = const [];
  String _report = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.providers.list().then((rows) {
      if (mounted) setState(() => _rows = rows);
    });
  }

  String get _ext => _format;

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      // UX-R3-02/BUG-R3-05: exports land in the user's library (exports/),
      // reachable from a file manager on every platform; remote destinations
      // additionally sync that provider and surface its errors.
      final rel = 'exports/${widget.book.id}-${widget.pageId}.$_ext';
      await widget.exportBackend.save(
          widget.book.id, widget.pageId, _format, _quality.round(), rel,
          paper: _paper, bleed: _bleed);
      if (_dest == 'local') {
        if (!mounted) return;
        setState(() => _report = 'Saved to library: $rel');
      } else {
        final r = await widget.providers.sync(kind: _dest);
        if (!mounted) return;
        setState(() => _report = r.errors.isEmpty
            ? 'Synced $_dest: pushed ${r.pushed}, pulled ${r.pulled}'
            : 'Sync errors: ${r.errors.join(", ")}');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _report = 'Export failed: $e');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _email() async {
    setState(() => _busy = true);
    try {
      final f = await widget.exportBackend.export(
          widget.book.id, widget.pageId, _format, _quality.round(),
          paper: _paper, bleed: _bleed);
      final path = await writeTempExport(f);
      await widget.shareBackend.share(
          path, f.mime, 'GutterPen export: ${widget.book.title}');
      await cleanupTempExport(path);
      if (!mounted) return;
      setState(() => _report = 'Handed to share sheet: $path');
    } catch (e) {
      if (!mounted) return;
      setState(() => _report = 'Email failed: $e');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Export page'),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
            for (final f in const ['png', 'svg', 'pdf'])
              RadioListTile<String>(
                value: f,
                groupValue: _format,
                title: Text(f.toUpperCase()),
                dense: true,
                onChanged: (v) => setState(() => _format = v ?? _format),
              ),
            CheckboxListTile(
              value: _paper,
              dense: true,
              title: const Text('Paper background'),
              onChanged: (v) => setState(() => _paper = v ?? _paper),
            ),
            CheckboxListTile(
              value: _bleed,
              dense: true,
              title: const Text('Bleed margin (3 mm print)'),
              onChanged: (v) => setState(() => _bleed = v ?? _bleed),
            ),
            Row(
              children: [
                const Text('Quality'),
                Expanded(
                  child: Slider(
                    value: _quality,
                    min: 10,
                    max: 100,
                    label: _quality.round().toString(),
                    onChanged: (v) => setState(() => _quality = v),
                  ),
                ),
                Text('${_quality.round()}%'),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    value: _rows.any((r) => r.kind == _dest) || _dest == 'local'
                        ? _dest
                        : 'local',
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Destination'),
                    items: [
                      const DropdownMenuItem(
                          value: 'local', child: Text('Local file')),
                      for (final r in _rows)
                        if (r.kind != 'local')
                          DropdownMenuItem(
                            value: r.kind,
                            child: Text(
                              '${r.label}${r.available ? '' : ' [unavailable]'}',
                            ),
                          ),
                    ],
                    onChanged: (v) => setState(() => _dest = v ?? 'local'),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.settings),
                  tooltip: 'Storage providers',
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => StorageDialog(providers: widget.providers),
                  ),
                ),
              ],
            ),
            if (_report.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_report),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
        OutlinedButton(
          onPressed: _busy ? null : _email,
          child: const Text('Email'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: const Text('Save export'),
        ),
      ],
    );
  }
}

/// UX-R3-01: the comic-paper sheet (#F4F1EA) drawn under the raster layer so
/// near-black ink and cell borders stay visible; shares the viewport transform.
class _PaperPainter extends CustomPainter {
  _PaperPainter(this.vp, this.w, this.h) : super(repaint: vp);

  final CanvasViewport vp;
  final double w;
  final double h;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(vp.offsetX, vp.offsetY);
    if (vp.rotation != 0) canvas.rotate(vp.rotation);
    canvas.scale(vp.scale);
    final rect = Rect.fromLTWH(0, 0, w, h);
    canvas.drawRect(rect, Paint()..color = const Color(0xFFF4F1EA));
    // constant on-screen border width regardless of zoom
    final border = Paint()
      ..color = const Color(0xFF1A1A1E)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 / vp.scale;
    canvas.drawRect(rect, border);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PaperPainter old) =>
      old.vp.offsetX != vp.offsetX ||
      old.vp.offsetY != vp.offsetY ||
      old.vp.scale != vp.scale ||
      old.vp.rotation != vp.rotation;
}

/// UX-R3-02: human-readable timestamp from epoch milliseconds (the shelf
/// used to print raw epoch ms).
String formatUpdatedAt(String raw) {
  final ms = int.tryParse(raw);
  if (ms == null) return 'Updated $raw';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  const months = <String>[
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return 'Updated ${months[d.month - 1]} ${d.day}, ${d.year}';
}

/// UX-R3-02: screen-reader-friendly ink names for the swatch Semantics.
/// Ink palette dialog: named swatch grid + HSV custom picker (GIMP Colors /
/// Inkscape fill-dialog convention). Pops the chosen [Color] or null.
class _InkPaletteDialog extends StatefulWidget {
  const _InkPaletteDialog({required this.initial});

  final Color initial;

  @override
  State<_InkPaletteDialog> createState() => _InkPaletteDialogState();
}

class _InkPaletteDialogState extends State<_InkPaletteDialog> {
  late HSVColor _hsv = HSVColor.fromColor(widget.initial);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Ink palette'),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final (name, c) in kInkSwatches)
                    Tooltip(
                      message: 'Swatch: $name',
                      child: InkWell(
                        onTap: () => Navigator.pop(context, c),
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: Center(
                            child: Container(
                              width: 30,
                              height: 30,
                              decoration: BoxDecoration(
                                color: c,
                                shape: BoxShape.circle,
                                border: Border.all(color: Colors.black26),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const Divider(height: 24),
              Text(
                'Custom (HSV)',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: _hsv.toColor(),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.black26),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Slider(
                      min: 0,
                      max: 360,
                      value: _hsv.hue,
                      label: 'H',
                      onChanged: (v) =>
                          setState(() => _hsv = _hsv.withHue(v)),
                    ),
                  ),
                ],
              ),
              Row(
                children: [
                  const SizedBox(width: 44, child: Text('Sat')),
                  Expanded(
                    child: Slider(
                      min: 0,
                      max: 1,
                      value: _hsv.saturation,
                      label: 'S',
                      onChanged: (v) => setState(
                          () => _hsv = _hsv.withSaturation(v)),
                    ),
                  ),
                ],
              ),
              Row(
                children: [
                  const SizedBox(width: 44, child: Text('Val')),
                  Expanded(
                    child: Slider(
                      min: 0,
                      max: 1,
                      value: _hsv.value,
                      label: 'V',
                      onChanged: (v) =>
                          setState(() => _hsv = _hsv.withValue(v)),
                    ),
                  ),
                ],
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
          onPressed: () => Navigator.pop(context, _hsv.toColor()),
          child: const Text('Use color'),
        ),
      ],
    );
  }
}

/// Slice H help popup: current shortcut table + common settings + rebind.
class _HelpDialog extends StatelessWidget {
  const _HelpDialog({required this.shortcuts, required this.onRebind});

  final Map<String, ShortcutBinding> shortcuts;
  final Future<void> Function() onRebind;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Shortcuts & settings'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final d in kShortcuts)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(child: Text(d.label)),
                      Text(
                        shortcuts[d.action]?.display ?? d.def.display,
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ],
                  ),
                ),
              const Divider(height: 24),
              Text(
                'Common settings',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const Text('Page 1600×2200 px · tile 256 px'),
              const Text('Fill tolerance 32 · magic-select gap 2'),
              const Text('Print bleed 3 mm (~36 px at 300 dpi)'),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        FilledButton(
          onPressed: () {
            Navigator.pop(context);
            onRebind();
          },
          child: const Text('Rebind…'),
        ),
      ],
    );
  }
}

/// Rebind dialog: pick an action, press the new combo; Apply persists.
class _RebindDialog extends StatefulWidget {
  const _RebindDialog({required this.shortcuts});

  final Map<String, ShortcutBinding> shortcuts;

  @override
  State<_RebindDialog> createState() => _RebindDialogState();
}

class _RebindDialogState extends State<_RebindDialog> {
  late Map<String, ShortcutBinding> _map = Map.of(widget.shortcuts);
  String? _capturing;
  final FocusNode _focus = FocusNode(debugLabel: 'rebind');

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Rebind shortcuts'),
      content: SizedBox(
        width: 420,
        child: KeyboardListener(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: (event) {
            if (event is! KeyDownEvent || _capturing == null) return;
            final hw = HardwareKeyboard.instance;
            setState(() {
              _map[_capturing!] = ShortcutBinding(
                event.logicalKey.keyId,
                event.logicalKey.keyLabel,
                hw.isControlPressed || hw.isMetaPressed,
                hw.isShiftPressed,
              );
              _capturing = null;
            });
          },
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_capturing != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      'Press the new key combo for $_capturing…',
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                  ),
                for (final d in kShortcuts)
                  ListTile(
                    dense: true,
                    title: Text(d.label),
                    trailing: Text(_map[d.action]?.display ?? d.def.display),
                    onTap: () => setState(() => _capturing = d.action),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => setState(() {
            _map = defaultShortcuts();
            _capturing = null;
          }),
          child: const Text('Reset defaults'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _map),
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

/// Named comic-ink swatches for the palette dialog (slice G).
const List<(String, Color)> kInkSwatches = <(String, Color)>[
  ('black', Color(0xFF101014)),
  ('white', Color(0xFFFFFFFF)),
  ('red', Color(0xFFD32F2F)),
  ('orange', Color(0xFFF57C00)),
  ('yellow', Color(0xFFFBC02D)),
  ('green', Color(0xFF388E3C)),
  ('teal', Color(0xFF00796B)),
  ('cyan', Color(0xFF00ACC1)),
  ('blue', Color(0xFF1976D2)),
  ('indigo', Color(0xFF303F9F)),
  ('purple', Color(0xFF7B1FA2)),
  ('magenta', Color(0xFFC2185B)),
  ('pink', Color(0xFFF06292)),
  ('brown', Color(0xFF6D4C41)),
  ('sepia', Color(0xFF8D6E63)),
  ('olive', Color(0xFF827717)),
  ('navy', Color(0xFF0D47A1)),
  ('maroon', Color(0xFF880E4F)),
  ('slate', Color(0xFF607D8B)),
  ('gray dark', Color(0xFF424242)),
  ('gray mid', Color(0xFF757575)),
  ('gray light', Color(0xFFBDBDBD)),
  ('paper gray', Color(0xFFE0E0E0)),
  ('skin', Color(0xFFE8B88A)),
];

String colorName(Color c) {
  int hex(Color x) =>
      ((x.r * 255).round() << 16) |
      ((x.g * 255).round() << 8) |
      (x.b * 255).round();
  const names = <int, String>{
    0x101014: 'black',
    0xD32F2F: 'red',
    0x1976D2: 'blue',
    0xFFFFFF: 'white',
  };
  final v = hex(c);
  return names[v] ?? '#${v.toRadixString(16).padLeft(6, '0')}';
}
