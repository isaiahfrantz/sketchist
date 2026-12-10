import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';

import 'bridge/library.dart';
import 'bridge/stroke.dart';
import 'library.dart';
import 'raster.dart';
import 'raster_pane.dart';
import 'viewport.dart';

/// App entry flow: first run asks to configure storage, then the shelf
/// (open / create / delete books), then the editor for the chosen book.
class HomeGate extends StatefulWidget {
  const HomeGate({super.key, this.library = const FfiLibraryBackend()});

  final LibraryBackend library;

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
        ? BookshelfScreen(library: widget.library)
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
  const BookshelfScreen({super.key, required this.library});

  final LibraryBackend library;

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
    final title = await showDialog<String>(
      context: context,
      builder: (context) {
        final controller = TextEditingController();
        return AlertDialog(
          title: const Text('New book'),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Title'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(controller.text),
              child: const Text('Create'),
            ),
          ],
        );
      },
    );
    if (title == null || title.trim().isEmpty) return;
    final book = await widget.library.createBook(title);
    if (book != null) _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Your books')),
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
                subtitle: Text('Updated ${b.updatedAt}'),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => EditorShell(book: b)),
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () async {
                    await widget.library.deleteBook(b.id);
                    _load();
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

/// One book's working canvas: raster tiles under [CanvasViewport].
class EditorShell extends StatelessWidget {
  const EditorShell({
    super.key,
    required this.book,
    this.backend = const FfiRasterBackend(),
  });

  final BookMetaDto book;
  final RasterBackend backend;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(book.title)),
      body: PageEditor(book: book, backend: backend),
    );
  }
}

/// The page editor with input routing (review UX-02): stylus/mouse draw into
/// the Rust stroke session; touch pans/zooms/rotates the viewport. Drawing
/// samples flow through a serialized feed queue so batches keep order.
class PageEditor extends StatefulWidget {
  const PageEditor({
    super.key,
    required this.book,
    this.backend = const FfiRasterBackend(),
  });

  final BookMetaDto book;
  final RasterBackend backend;

  @override
  State<PageEditor> createState() => _PageEditorState();
}

class _PageEditorState extends State<PageEditor> {
  final CanvasViewport vp = CanvasViewport();
  final FfiTileImages tiles = FfiTileImages();
  StrokeController? _ctrl;
  int? _surface;
  bool _drawing = false;
  PointerDeviceKind? _kind;
  bool _userTransformed = false;
  bool _fitted = false;
  double _lastVw = -1;
  double _lastVh = -1;
  double _lastScale = 1;
  double _lastRot = 0;
  final Stopwatch _clock = Stopwatch();
  Future<void> _feedQ = Future<void>.value();

  static const double pageW = 1600;
  static const double pageH = 2200;
  static const int tileSize = 256;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    final surface =
        await widget.backend.openSurface(pageW.round(), pageH.round());
    _ctrl = StrokeController(
      backend: widget.backend,
      surface: surface,
      images: tiles,
    );
    _surface = surface;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _ctrl?.end();
    tiles.dispose();
    final s = _surface;
    if (s != null) widget.backend.closeSurface(s);
    super.dispose();
  }

  void _feedSample(Offset local) {
    final c = _ctrl;
    if (c == null) return;
    final now = _clock.elapsedMicroseconds / 1000.0;
    final page = vp.screenToPage(local);
    final sample = SampleDto(
      x: page.dx,
      y: page.dy,
      t: now,
      pressure: 1.0,
      pointerKind: PointerKindDto.pen,
      buttons: 0,
      tiltX: 0.0,
      tiltY: 0.0,
    );
    _feedQ = _feedQ.then((_) => c.feed([sample]));
  }

  bool _isDrawKind(PointerDeviceKind k) =>
      k == PointerDeviceKind.stylus ||
      k == PointerDeviceKind.mouse ||
      k == PointerDeviceKind.invertedStylus;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Listener(
          onPointerDown: (e) {
            _kind = e.kind;
            if (_isDrawKind(e.kind)) {
              _drawing = true;
              _clock
                ..reset()
                ..start();
              _ctrl?.begin('core.pen');
            }
          },
          onPointerMove: (e) {
            if (_drawing) _feedSample(e.localPosition);
          },
          onPointerUp: (_) {
            if (_drawing) {
              _drawing = false;
              _ctrl?.end();
            }
          },
          child: GestureDetector(
            onScaleStart: (_) {
              _lastScale = 1;
              _lastRot = 0;
            },
            onScaleUpdate: (s) {
              final kind = _kind;
              if (kind != null && _isDrawKind(kind)) return;
              _userTransformed = true;
              vp.panBy(s.focalPointDelta.dx, s.focalPointDelta.dy);
              vp.zoomAt(
                  s.scale / _lastScale, s.localFocalPoint.dx, s.localFocalPoint.dy);
              vp.rotateAt(
                  s.rotation - _lastRot, s.localFocalPoint.dx, s.localFocalPoint.dy);
              _lastScale = s.scale;
              _lastRot = s.rotation;
            },
            child: LayoutBuilder(
              builder: (context, constraints) {
                final vw = constraints.maxWidth;
                final vh = constraints.maxHeight;
                if (vw > 120 && vh > 120) {
                  if (!_fitted ||
                      (!_userTransformed &&
                          (vw != _lastVw || vh != _lastVh))) {
                    vp.fit(pageW, pageH, vw, vh);
                    _fitted = true;
                  }
                  _lastVw = vw;
                  _lastVh = vh;
                }
                return RepaintBoundary(
                  child: RasterPane(
                    tiles: tiles,
                    tileSize: tileSize,
                    viewport: vp,
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}