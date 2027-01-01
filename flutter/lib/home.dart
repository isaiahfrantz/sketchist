import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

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
import 'balloons.dart';
import 'font_prewarm.dart';
import 'book_sync_ui.dart';
import 'cells.dart';
import 'bridge/lettering.dart';
import 'cell_editor.dart';
import 'lettering.dart';
import 'text_fields.dart';
import 'top_objects.dart';
import 'undo_journal.dart';
import 'editor_widgets.dart';
import 'library.dart';
import 'orientation.dart';
import 'providers.dart';
import 'export.dart';
import 'preview_layer.dart';
import 'raster.dart';
import 'raster_pane.dart';
import 'selection.dart';
import 'shortcuts.dart';
import 'double_press.dart';
import 'stamps.dart';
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
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() async {
    try {
      var v = await widget.library.configured();
      if (!v) {
        // UX-TOUCH-01: fresh installs provision the platform default silently;
        // the welcome editor stays as fallback when provisioning fails or the
        // user launched it deliberately (change location later).
        final root = await widget.library.defaultRoot();
        v = await widget.library.configureStorage(root);
      }
      if (mounted) {
        setState(() {
          _configured = v;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _retry() {
    setState(() {
      _configured = null;
      _error = null;
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    if (error != null) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Could not load Sketchist library',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 12),
                    SelectableText(
                      '$error',
                      key: const ValueKey<String>('home-gate-error'),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _retry,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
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
    }).catchError((Object e, StackTrace _) {
      if (mounted) {
        setState(() => _error = 'Could not determine default folder: $e');
      }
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
    bool ok;
    try {
      ok = await widget.library.configureStorage(_root.text);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Storage configuration failed: $e';
      });
      return;
    }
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
                  'Welcome to Sketchist',
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 12),
                const Text(
                  'Sketchist keeps your books on this device. Choose where the '
                  'library lives; this can be changed later in settings.',
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _root,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) {
                    if (!_busy) _configure();
                  },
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

class _BookShelfSummary {
  _BookShelfSummary({
    required this.pageCount,
    this.borders = const [],
    this.thumb,
  });

  final int pageCount;
  final List<List<Offset>> borders;
  final ui.Image? thumb;

  void dispose() => thumb?.dispose();
}

class _BookshelfScreenState extends State<BookshelfScreen> {
  List<BookMetaDto>? _books;
  final Map<String, _BookShelfSummary> _summaries = {};
  int _loadGen = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final s in _summaries.values) {
      s.dispose();
    }
    _summaries.clear();
    super.dispose();
  }

  Future<void> _load() async {
    final gen = ++_loadGen;
    final books = await widget.library.list();
    if (!mounted || gen != _loadGen) return;
    final ids = {for (final b in books) b.id};
    final staleIds = _summaries.keys.where((k) => !ids.contains(k)).toList();
    for (final k in staleIds) {
      _summaries.remove(k)?.dispose();
    }
    setState(() => _books = books);
    // Load each book's page count + first-page thumbnail (paper + raster + cells).
    for (final b in books) {
      if (!mounted || gen != _loadGen) return;
      final pages = await widget.library.pages(b.id);
      if (!mounted || gen != _loadGen) return;
      List<List<Offset>> borders = const [];
      ui.Image? thumb;
      if (pages.isNotEmpty) {
        final firstId = pages.first.id;
        final cellJson = await widget.library.cells(b.id, firstId);
        borders = cellOutlinesFromJson(cellJson);
        try {
          final surface = await widget.library.pageOpen(b.id, firstId);
          if (surface > 0) {
            try {
              final rawTiles = await widget.backend.surfaceTiles(surface);
              if (rawTiles.isNotEmpty) {
                final tileImages = FfiTileImages();
                try {
                  await tileImages.uploadDirty(rawTiles, 256);
                  thumb = await capturePageThumbnail(
                    tiles: tileImages,
                    pageW: 1600,
                    pageH: 2200,
                    tileSize: 256,
                    thumbW: 96,
                  );
                } finally {
                  tileImages.dispose();
                }
              }
            } finally {
              await widget.backend.closeSurface(surface);
            }
          }
        } catch (_) {
          // Native raster backend absent (widget tests): paper + borders suffice.
        }
      }
      if (!mounted || gen != _loadGen) {
        thumb?.dispose();
        return;
      }
      setState(() {
        _summaries[b.id]?.dispose();
        _summaries[b.id] = _BookShelfSummary(
          pageCount: pages.length,
          borders: borders,
          thumb: thumb,
        );
      });
    }
  }

  Future<void> _create() async {
    final result = await showDialog<(String, bool)>(
      context: context,
      builder: (context) {
        final controller = TextEditingController();
        var openAfter = true;
        void submit() {
          if (controller.text.trim().isEmpty) return;
          Navigator.of(context).pop((controller.text, openAfter));
        }

        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('New book'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => submit(),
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
                onPressed: submit,
                child: const Text('Create'),
              ),
            ],
          ),
        );
      },
    );
    if (result == null || result.$1.trim().isEmpty) return;
    final BookMetaDto? book;
    try {
      book = await widget.library.createBook(result.$1);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not create book: $e')),
        );
      }
      return;
    }
    if (book == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not create book — check that the storage folder is writable.',
            ),
          ),
        );
      }
      return;
    }
    final BookMetaDto created = book;
    if (result.$2) {
      // pre-selected "open after creation": give the book its first page
      final page = await widget.library.addPage(created.id);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => EditorShell(
            book: created,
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
          const ScreenRotateButton(),
          IconButton(
            key: const Key('shelf-sync-btn'),
            icon: const Icon(Icons.sync),
            tooltip: 'Sync books',
            onPressed: () async {
              await showDialog<void>(
                context: context,
                builder: (_) => BookSyncDialog(
                  providers: widget.providers,
                  onOpenStorageSettings: (ctx) => showDialog<void>(
                    context: ctx,
                    builder: (_) => StorageDialog(providers: widget.providers),
                  ),
                  onDeleteLocalBook: (id) async {
                    await widget.library.deleteBook(id);
                  },
                ),
              );
              if (mounted) _load();
            },
          ),
          IconButton(
            key: const Key('shelf-import-btn'),
            icon: const Icon(Icons.cloud_download_outlined),
            tooltip: 'Import from endpoint',
            onPressed: () async {
              await showDialog<void>(
                context: context,
                builder: (_) => _ImportDialog(providers: widget.providers),
              );
              if (mounted) _load();
            },
          ),
          IconButton(
            icon: const Icon(Icons.storage_outlined),
            tooltip: 'Storage providers',
            onPressed: () async {
              await showDialog<void>(
                context: context,
                builder: (_) => StorageDialog(providers: widget.providers),
              );
              if (mounted) _load();
            },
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
              final summary = _summaries[b.id];
              final pageCount = summary?.pageCount ?? 0;
              final subtitle = summary == null
                  ? formatUpdatedAt(b.updatedAt)
                  : '${formatPageCount(pageCount)} · '
                      '${formatUpdatedAt(b.updatedAt)}';
              return InkWell(
                onTap: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => EditorShell(
                        book: b,
                        library: widget.library,
                        backend: widget.backend,
                        providers: widget.providers,
                      ),
                    ),
                  );
                  if (mounted) _load();
                },
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Row(
                    children: [
                      BookCoverThumbnail(
                        key: ValueKey<String>('book-thumb-${b.id}'),
                        hasPages: pageCount > 0,
                        rasterThumb: summary?.thumb,
                        borders: summary?.borders ?? const [],
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AdaptiveBookTitle(
                              b.title,
                              baseStyle: Theme.of(context).textTheme.titleMedium,
                              maxFontSize: 17,
                              minFontSize: 12,
                              maxLines: 2,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              subtitle,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline),
                        tooltip: 'Delete ${b.title}',
                        // UX-R3-02: never delete a book (and all its pages) on a
                        // single unconfirmed tap.
                        onPressed: () async {
                          final choice = await showDialog<DeleteBookChoice>(
                            context: context,
                            builder: (_) => DeleteBookWithRemoteDialog(
                              bookId: b.id,
                              bookTitle: b.title,
                              localExists: true,
                              providers: widget.providers,
                            ),
                          );
                          if (choice == null) return;
                          if (choice.deleteLocal) {
                            await widget.library.deleteBook(b.id);
                          }
                          if (choice.remoteCopyIds.isNotEmpty) {
                            final del = await widget.providers
                                .deleteRemoteCopies(b.id, choice.remoteCopyIds);
                            if (context.mounted && !del.ok && del.errors.isNotEmpty) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Remote delete error: ${del.errors.join("; ")}',
                                  ),
                                ),
                              );
                            }
                          }
                          if (mounted) _load();
                        },
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// One book's working canvas: page list + toolbar + raster page, with an
/// editable book title in the AppBar and a guaranteed page save flush before
/// returning to the bookshelf so cover thumbnails always reflect edits.
class EditorShell extends StatefulWidget {
  const EditorShell({
    super.key,
    required this.book,
    this.initialPage,
    this.backend = const FfiRasterBackend(),
    this.library = const FfiLibraryBackend(),
    this.lettering = const FfiLetteringBackend(),
    this.exportBackend = const FfiExportBackend(),
    this.shareBackend = const PlatformShareBackend(),
    this.providers = const FfiProvidersBackend(),
    this.templateLoader = loadStockTemplates,
    this.cellShapeLoader = loadStockTemplateShapes,
    this.toolLoader = loadStockTools,
    this.selectionBackend = const FfiSelectionBackend(),
    this.stampBackend = const FfiStampBackend(),
    this.viewport,
  });

  final BookMetaDto book;
  /// Lettering/top-object backend (balloons); passed through to [PageEditor].
  final LetteringBackend lettering;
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
  /// Custom stamp library backend; injectable for widget tests.
  final StampBackend stampBackend;
  final LibraryBackend library;
  final ExportBackend exportBackend;
  final ShareBackend shareBackend;
  final ProvidersBackend providers;

  /// Injectable viewport (widget tests assert pan/zoom on it).
  final CanvasViewport? viewport;

  @override
  State<EditorShell> createState() => _EditorShellState();
}

class _EditorShellState extends State<EditorShell> {
  late String _title = widget.book.title;
  final GlobalKey<PageEditorState> _editorKey = GlobalKey<PageEditorState>();
  bool _exiting = false;

  Future<void> _renameBook() async {
    final controller = TextEditingController(text: _title)
      ..selection = TextSelection(baseOffset: 0, extentOffset: _title.length);
    final next = await showDialog<String>(
      context: context,
      builder: (context) {
        void submit() {
          final v = controller.text.trim();
          if (v.isEmpty) return;
          Navigator.of(context).pop(v);
        }

        return AlertDialog(
          title: const Text('Rename book'),
          content: TextField(
            key: const Key('rename-book-field'),
            controller: controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(labelText: 'Title'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: submit,
              child: const Text('Save'),
            ),
          ],
        );
      },
    );
    if (next == null || next.trim().isEmpty || next.trim() == _title) return;
    final updated = await widget.library.renameBook(widget.book.id, next.trim());
    if (!mounted) return;
    setState(() => _title = updated?.title ?? next.trim());
  }

  Future<void> _flushAndPop() async {
    if (_exiting) return;
    _exiting = true;
    await _editorKey.currentState?.flushForExit();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _flushAndPop();
      },
      child: Scaffold(
        body: SafeArea(
          child: PageEditor(
            key: _editorKey,
            book: widget.book,
            bookTitle: _title,
            onRenameBook: _renameBook,
            onGoHome: _flushAndPop,
            initialPage: widget.initialPage,
            backend: widget.backend,
            library: widget.library,
            lettering: widget.lettering,
            exportBackend: widget.exportBackend,
            shareBackend: widget.shareBackend,
            providers: widget.providers,
            templateLoader: widget.templateLoader,
            cellShapeLoader: widget.cellShapeLoader,
            toolLoader: widget.toolLoader,
            selectionBackend: widget.selectionBackend,
            stampBackend: widget.stampBackend,
            viewport: widget.viewport,
          ),
        ),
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
    this.bookTitle,
    this.onRenameBook,
    this.onGoHome,
    this.initialPage,
    this.backend = const FfiRasterBackend(),
    this.library = const FfiLibraryBackend(),
    this.lettering = const FfiLetteringBackend(),
    this.exportBackend = const FfiExportBackend(),
    this.shareBackend = const PlatformShareBackend(),
    this.providers = const FfiProvidersBackend(),
    this.templateLoader = loadStockTemplates,
    this.cellShapeLoader = loadStockTemplateShapes,
    this.toolLoader = loadStockTools,
    this.selectionBackend = const FfiSelectionBackend(),
    this.stampBackend = const FfiStampBackend(),
    this.viewport,
  });

  final BookMetaDto book;

  /// Lettering/top-object backend (balloons); injectable for widget tests.
  final LetteringBackend lettering;
  /// Live book title shown at the top of the left sidebar (falls back to `book.title`).
  final String? bookTitle;
  /// Rename-book callback invoked when tapping the sidebar book title.
  final VoidCallback? onRenameBook;
  /// Home-navigation callback (flushes open page before popping back to shelf).
  final VoidCallback? onGoHome;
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
  /// Custom stamp library backend; injectable for widget tests.
  final StampBackend stampBackend;
  final LibraryBackend library;
  final ExportBackend exportBackend;
  final ShareBackend shareBackend;
  final ProvidersBackend providers;

  /// Injectable viewport (widget tests assert pan/zoom on it).
  final CanvasViewport? viewport;

  @override
  State<PageEditor> createState() => PageEditorState();
}

class PageEditorState extends State<PageEditor>
    with WidgetsBindingObserver {
  late final CanvasViewport vp = widget.viewport ?? CanvasViewport();
  FfiTileImages tiles = FfiTileImages();
  StrokeController? _ctrl;
  // Tier B: GPU live-preview sink shared with the page's StrokeController.
  final DabPreview _livePreview = DabPreview();

  /// Tier B GPU-preview kill switch (2026-12-18 Linux/touchpad field report):
  /// active-stroke preview misbehaved on unvalidated hardware, so the proven
  /// CPU tile-streaming path is the default until the device-matrix pass
  /// (#3/#10) clears Tier B per DESIGN §11. The overlay + sink stay wired;
  /// flipping this to true re-arms them with no other code change.
  static const bool kTierBEnabled = false;
  int? _surface;
  String? _pageId;
  List<PageRefDto> _pages = const [];
  List<String> _cellJson = const [];
  List<ParsedCell> _parsedCells = const [];
  List<List<Offset>> _cellBorders = const [];
  List<_StyledCellBorder> _cellRenders = const [];

  // Sidebar thumbnails, per-page cell lists, and collapsible chrome state.
  bool _sidebarExpanded = true;
  bool _toolbarAutoHide = false;
  bool _toolbarOverlayOpen = false;
  bool _sidebarOverlayOpen = false;
  bool _swallowGestureAfterAutoHide = false;
  final Map<String, ui.Image> _pageThumbs = <String, ui.Image>{};
  final Map<String, List<String>> _cellsByPage = <String, List<String>>{};

  /// Per-page lettering objects (raw JSON), mirroring `_cellsByPage` so the
  /// sidebar thumbnails can draw balloons/text fields on NON-current pages
  /// too — not just ink + cell borders.
  final Map<String, List<String>> _topsByPage = <String, List<String>>{};

  /// Keeps the thumbnail cache for the current page in sync with what's
  /// actually placed/edited/deleted there (cheap: re-serializes the parsed
  /// specs already in memory).
  void _cacheCurrentTops() {
    final pid = _pageId;
    if (pid == null) return;
    _topsByPage[pid] = [
      for (final b in _balloons) b.toJson(),
      for (final t in _texts) t.toJson(),
    ];
  }
  final Map<String, List<List<Offset>>> _bordersByPage =
      <String, List<List<Offset>>>{};
  final Set<String> _expandedCellPages = <String>{};

  // Hover cursor + last cursor page location (drives tool cursor & paste).
  final ValueNotifier<Offset?> _hoverPos = ValueNotifier<Offset?>(null);
  Offset? _lastCursorPage;

  // Cell authoring state: sidebar/canvas selection, move/resize/rotate/vertex
  // drag-edit, custom polygon placement, and freehand closed-loop drawing.
  String? _selectedCellId;
  String? _hoveredCellId;

  // Balloons (M5 lettering top objects): rendered + edited in 'letter' mode.
  List<BalloonSpec> _balloons = const [];
  List<TextFieldSpec> _texts = const [];
  List<String> _topOrder = const [];
  List<LetterFontDto> _fonts = const [];

  /// Font dropdown paging (first-textbox freeze fix, 2026-12-18).
  /// Every item renders its name in its OWN face, so opening a fully
  /// populated list loaded every system font at once and stalled the UI.
  /// The DEFAULT page always contains every bundled face (ships with the
  /// app, zero load cost); [_kFontPageSize] counts how many SYSTEM fonts
  /// are additionally visible, growing via the "More fonts" item.
  static const int _kFontPageSize = 20;
  static const String _moreFontsValue = '__sketchist_more_fonts__';
  int _fontListLimit = _kFontPageSize;

  /// True for the first [_fontListLimit] system families (page state).
  bool _systemFontSeen(String family) {
    var seen = 0;
    for (final f in _fonts) {
      if (f.bundled) continue;
      if (f.family == family) return seen < _fontListLimit;
      seen++;
    }
    return false; // not a system entry (bundled or unknown) — caller adds bundled separately
  }
  String? _selectedTextId;
  String? _dragTextId;
  int? _dragTextCorner;
  Offset _textResizeFixed = Offset.zero;
  Offset _textDragGrab = Offset.zero;
  Offset _textDownLocal = Offset.zero;
  bool _textMovedFlag = false;

  /// Inline text editing: with the select or text tool active, tapping a text
  /// field edits its content directly on the canvas (no popup). Escape
  /// cancels; clicking anywhere else commits.
  String? _inlineEditTextId;
  String? _inlineEditOriginal;

  /// One-shot guard so the "text field is full" popup shows at most once per
  /// inline-edit session while live fit-to-content keeps shrinking.
  bool _inlineEditFullNotified = false;

  /// The live fit listener attaches once and stays for the State's lifetime
  /// (guarded by `_inlineEditTextId`), so this only prevents double-adding.
  bool _inlineEditTypeListenerOn = false;
  final TextEditingController _inlineEditController = TextEditingController();
  late final FocusNode _inlineEditFocus = FocusNode(
    debugLabel: 'inline-text-edit',
  )
    ..addListener(() {
      if (!_inlineEditFocus.hasFocus && _inlineEditTextId != null) {
        _endInlineTextEditing();
      }
    });
  double _textLastBorder = 2.0;
  String? _selectedBalloonId;
  BalloonType? _pendingBalloon;
  String? _dragBalloonId;
  bool _dragBalloonTail = false;
  int? _dragBalloonCorner;
  Offset _balloonResizeFixed = Offset.zero;
  Offset _balloonDragGrab = Offset.zero;
  String? _sidebarHoveredCellId;
  String? _hoveredTopId;

  /// Auto tool switching (hover over an object on the canvas switches to its
  /// tool; past its handles or off everything returns to select) is armed by
  /// selecting a cell, balloon or text field in the sidebar, and disarmed by
  /// selecting a drawing tool — a fresh drawing tool means "make marks",
  /// and the tool must not change while crossing other objects.
  bool _autoToolArmed = false;
  String? _sidebarHoveredTopId;
  bool _vertexEdit = false;
  int? _dragVertex;
  Offset? _dragPos;
  bool _polyMode = false;
  final List<Offset> _polyPts = [];
  bool _polyNearStart = false;
  bool _freehandMode = false;
  final List<Offset> _freehandPts = [];
  bool _freehandDrawing = false;
  bool _freehandNearStart = false;

  // Live cell manipulation state (cellEdit mode & vertex pulls).
  CellHandleHit? _activeCellHandle;
  ParsedCell? _dragStartCell;
  Rect? _dragStartBounds;
  Offset? _dragStartPage;
  double _dragStartAngle = 0;
  List<String>? _dragStartCellsJson;
  (String, List<double>)? _dragLatestShape;
  bool _previewInFlight = false;
  (String, List<double>)? _previewQueuedShape;
  double? _liveBorderWidth;
  double? _liveGutterWidth;

  bool _drawing = false;

  // UX-TOUCH-01 viewport ledger: finger/pen draw; the second simultaneous
  // pointer only ever drives the viewport (pivot-arc pan / pinch zoom).
  int? _strokePointer;
  final Map<int, Offset> _vpPtr = {};
  final Map<int, Offset> _vpDown = {};
  final Map<int, PointerDeviceKind> _vpKind = {};
  bool _arcPan = false;
  double? _pairDist;
  Offset? _pairMid;
  /// Pan tool exclusive (default): panning requires the pan tool; when off,
  /// the pivot-arc two-finger gesture pans as well. Persisted per device.
  bool _panExclusive = true;
  List<ToolDto> _tools = const [];
  String _toolId = 'core.pen';

  // Select is the initial tool (mouse pointer; never draws marks).
  String _mode = 'select'; // select | draw | fill | eyedropper | cellEdit | letter | text | rotate

  // §6.39: double-press object activation. Window is user-configurable via
  // the `doubleTapMs` app setting (accessibility); distance gate fixed at the
  // tracker default (40 px screen-constant). See DESIGN §6.39.
  final DoublePressTracker _dblPress =
      DoublePressTracker(window: const Duration(milliseconds: 300));

  /// §6.39 mark-attribution: stroke-history depth measured BEFORE the
  /// candidate first press may leave a dot/flood (draw/fill). Cleanup may
  /// undo exactly one entry only when the stack grew from this baseline by
  /// exactly that tap — proving it is ours, never an earlier drawing or
  /// stamp. Measuring before the press is essential: measuring after it
  /// races the stroke-close queue and silently skipped cleanup (live
  /// report). (Earlier field report: a blind undo ate strokes made between
  /// the taps.)
  int? _dblTapMarkBaseline;

  // -- Rotate tool (user request 2026-12-18) -------------------------------
  // Dragging with the Rotate tool turns the PAGE around its centre. With an
  // object selected the tool is deliberately inert for now: balloons, text
  // fields and cells have no rotation field in the object formats (the Rust
  // balloon-polygon engine takes none either) — see HANDOVER Remaining.
  // Rotations, vector snapshots, and raster strokes share one chronological
  // journal so Ctrl+Z always reverses the most recent operation.
  bool _rotToolDragging = false;
  double _rotToolStartAngle = 0;
  double _rotToolStartRot = 0;
  final List<JournalCommand> _undoJournal = [];
  final List<JournalCommand> _redoJournal = [];
  bool _undoRunning = false;

  /// §6.39 balloon two-stage: id of the balloon whose CHILD text was just
  /// activated by a double press; the next double press on THAT balloon
  /// promotes it (explicit staging survives zero-travel deselects between
  /// the pairs, which selection-equality alone did not).
  String? _dblBalloonStagedId;

  Future<void> _loadDoubleTap() async {
    try {
      final raw = await appSettingsRead(key: 'doubleTapMs');
      final ms = raw == null ? null : int.tryParse(raw);
      if (ms != null) {
        _dblPress.window =
            Duration(milliseconds: ms.clamp(150, 1200).toInt());
      }
    } catch (_) {
      // native lib absent (widget tests): keep the default window
    }
  }
  String _selShapeTool = 'rect'; // rect | square | ellipse | circle | magic
  SelMaskDto? _selMask;
  SelMaskDto? _antsEdgesMask;
  List<Offset> _antsEdges = const [];
  ClipDto? _clip;
  bool _hasNewSelSinceCopy = false;
  FloatingPaste? _floatingPaste;
  FloatingPasteHandle? _floatingHandle;
  Offset? _floatingDragStartPage;
  Rect? _floatingStartRect;
  double _floatingStartRot = 0;
  double _floatingStartAngle = 0;
  Offset? _selDragStart;
  Offset? _selDragNow;
  final ValueNotifier<int> _antsPhase = ValueNotifier(0);
  Timer? _antsTimer;
  final GlobalKey _selectKey = GlobalKey();
  final GlobalKey _stampBtnKey = GlobalKey();
  final GlobalKey _pageBtnKey = GlobalKey();
  final GlobalKey _cellsBtnKey = GlobalKey();
  final GlobalKey _balloonBtnKey = GlobalKey();
  final GlobalKey _zoomBtnKey = GlobalKey();

  // Custom stamp active selection + transform/tint state.
  StampItem? _activeStamp;
  double _stampSize = 96.0;
  bool _stampFlipH = false;
  bool _stampFlipV = false;
  int _stampRotateDeg = 0;
  Color? _stampTintColor;
  double _stampOpacity = 1.0;

  // Undo/redo stack depths (slice F).
  int _histUndo = 0;
  int _histRedo = 0;
  // Vector deletion snapshots use the same chronological journal as raster
  // strokes and view rotations. Raster pixels remain in Rust surface history.

  // Slice H: configurable keyboard shortcuts + the focus that receives keys.
  final FocusNode _keyFocus = FocusNode(debugLabel: 'editor');
  Map<String, ShortcutBinding> _shortcuts = defaultShortcuts();

  // Slice J: per-page layout setup (gutter + border thickness + border color).
  double _setupGutter = 20;
  double _borderWidth = 2;
  Color _borderColor = const Color(0xFF101014);
  Color _color = const Color(0xFF101014);
  double _size = 8;
  PointerDeviceKind? _kind;
  /// When true, finger touch only pans/zooms and never draws (strict palm
  /// rejection for Apple Pencil / stylus users). Default false: 1 finger or
  /// stylus draws/interacts, 2 fingers pan & pinch-zoom.
  bool _stylusOnly = false;
  /// Active pointers currently resting on the canvas, keyed by pointer id.
  final Map<int, PointerDeviceKind> _activePointers = <int, PointerDeviceKind>{};
  /// Pointer id and device kind of the currently open stroke (`_drawing`).
  int? _drawPointerId;
  /// True once 2+ touch pointers are down together; stays true until all
  /// pointers lift so releasing one finger slightly early never starts a mark.
  bool _multiTouchPanning = false;
  bool _userTransformed = false;
  bool _fitted = false;
  double _lastVw = -1;
  double _lastVh = -1;
  double _lastScale = 1;
  // Two-finger rotate gesture (user spec): rotation requires ONE stationary
  // finger as the pivot while a second finger/stylus travels up or down
  // relative to it — a plain pinch (both fingers travelling) must never
  // rotate the page. Per-pointer start/prev screen positions + local prevs
  // (for the pivot) of at most two tracked pointers.
  final Map<int, Offset> _rotAnchorStart = <int, Offset>{};
  final Map<int, Offset> _rotPrev = <int, Offset>{};
  final Map<int, Offset> _rotPrevLocal = <int, Offset>{};

  /// Anchor slop: a "stationary" finger may drift up to this many logical px
  /// from where it landed before the gesture counts as a plain pinch.
  // (2026-12-18: pinch-to-rotate removed — rotation is a dedicated tool now.)

  /// Radians of page rotation per logical px of free-finger travel.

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

  Future<void> _loadInputSettings() async {
    try {
      final raw = await appSettingsRead(key: 'stylusOnly');
      if (raw != null && mounted) {
        setState(() => _stylusOnly = raw == 'true');
      }
    } catch (_) {
      // native lib absent (widget tests): keep default (false)
    }
  }

  Future<void> _setStylusOnly(bool value) async {
    if (mounted) setState(() => _stylusOnly = value);
    try {
      await appSettingsWrite(
        key: 'stylusOnly',
        value: value ? 'true' : 'false',
      );
    } catch (_) {
      // native lib absent (widget tests): in-memory only
    }
  }

  @override
  void initState() {
    super.initState();
    _boot();
    _loadTools();
    _loadShortcuts();
    _loadDoubleTap();
    _loadInputSettings();
    _loadStamps();
    // UX-TOUCH-01: restore the pan-exclusivity selector.
    unawaited(() async {
      try {
        final v =
            await appSettingsRead(key: 'viewport.panExclusive');
        if (v != null && mounted) setState(() => _panExclusive = v != 'false');
      } catch (_) {/* default exclusive */}
    }());
    _prewarmTextEditingOnce();
  }

  /// True for a few frames after the editor boots, while a hidden
  /// [_TextEditingPrewarmField] absorbs the one-time JIT/IME/font cost of
  /// Material's text-input stack (see the freeze-hunt notes in HANDOVER).
  bool _prewarmTextEditing = false;

  /// Compile the text-editing cold path during editor boot so the FIRST real
  /// inline edit doesn't eat an ~8.5s debug-mode frame (repro: first bubble
  /// child field, 2026-12-16). Post-frame chained — deterministic under fake
  /// async, no timers for widget tests to trip over.
  void _prewarmTextEditingOnce() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _prewarmTextEditing = true);
      void retire(int remainingFrames) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (remainingFrames <= 0) {
            setState(() => _prewarmTextEditing = false);
          } else {
            retire(remainingFrames - 1);
          }
        });
      }
      retire(3);
    });
  }

  Future<void> _loadStamps() async {
    final list = await widget.stampBackend.list();
    if (!mounted) return;
    setState(() {
      if (_activeStamp != null) {
        _activeStamp =
            list.where((s) => s.id == _activeStamp!.id).firstOrNull ??
                (list.isNotEmpty ? list.first : null);
      } else if (list.isNotEmpty) {
        _activeStamp = list.first;
      }
    });
  }

  Future<void> _openStampManager({ClipDto? initialClip}) async {
    final res = await showDialog<StampManagerResult>(
      context: context,
      builder: (_) => StampManagerDialog(
        stampBackend: widget.stampBackend,
        rasterBackend: widget.backend,
        tools: _tools,
        initialColor: _color,
        initialSelectedId: initialClip == null ? _activeStamp?.id : null,
        initialClip: initialClip,
        pickColor: (ctx, cur) => showDialog<Color>(
          context: ctx,
          builder: (_) => _InkPaletteDialog(initial: cur),
        ),
      ),
    );
    if (!mounted) return;
    if (res != null) {
      setState(() {
        if (res.selectedStamp != null) {
          _activeStamp = res.selectedStamp;
          _toolId = 'core.stamp';
          _mode = 'draw';
          _selMask = null;
          _antsTimer?.cancel();
          _antsTimer = null;
        } else if (_activeStamp != null) {
          _activeStamp = res.stamps
              .where((s) => s.id == _activeStamp!.id)
              .firstOrNull;
        }
      });
    } else {
      await _loadStamps();
    }
  }

  Future<void> _showStampPickerMenu() async {
    final list = await widget.stampBackend.list();
    if (!mounted) return;
    final choice = await showMenu<String>(
      context: context,
      position: _menuBelow(_stampBtnKey, width: 240),
      items: [
        if (list.isEmpty)
          const PopupMenuItem<String>(
            enabled: false,
            value: '__empty__',
            child: Text('No custom stamps yet'),
          ),
        for (final s in list)
          PopupMenuItem<String>(
            key: Key('stamp-menu-item-${s.id}'),
            value: s.id,
            child: Row(
              children: [
                StampThumbnail(png: s.png, size: 28),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    s.name,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (_activeStamp?.id == s.id)
                  Icon(
                    Icons.check,
                    size: 16,
                    color: Theme.of(context).colorScheme.primary,
                  ),
              ],
            ),
          ),
        const PopupMenuDivider(),
        const PopupMenuItem<String>(
          key: Key('stamp-menu-manage'),
          value: '__manage__',
          child: Row(
            children: [
              Icon(Icons.edit_note, size: 18),
              SizedBox(width: 8),
              Flexible(
                child: Text(
                  'Create / edit stamps…',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    if (!mounted || choice == null) return;
    if (choice == '__manage__') {
      await _openStampManager();
      return;
    }
    final picked = list.where((s) => s.id == choice).firstOrNull;
    if (picked != null) {
      setState(() {
        _activeStamp = picked;
        _toolId = 'core.stamp';
        _mode = 'draw';
      });
    }
  }

  /// Selection context action: extract the current selection (or floating
  /// paste) and open the stamp create/edit/delete dialog pre-loaded with it.
  Future<void> _selectionToStamp() async {
    ClipDto? clip;
    if (_floatingPaste != null) {
      clip = await resampleFloatingPasteAsync(_floatingPaste!);
    } else if (_surface != null && _selMask != null) {
      clip = await widget.selectionBackend.extract(_surface!, _selMask!);
    }
    if (clip == null || !mounted) return;
    await _openStampManager(initialClip: clip);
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
    if (dirty.isNotEmpty) {
      await _applyInk(dirty, tileSize);
      _recordEdit(JournalCommand(JournalKind.raster, pageId: _pageId));
    }
    // Fills join the undo stack; refresh the toolbar Undo/Redo state.
    await _refreshHistory();
  }

  /// GIMP Color Picker (Eyedropper): sample pixel under pointer into ink color.
  Future<void> _pickColorAt(Offset page) async {
    final s = _surface;
    if (s == null) return;
    final px = await widget.selectionBackend
        .pixel(s, page.dx.round(), page.dy.round());
    if (!mounted) return;
    if (px != null && px.length >= 4 && px[3] > 0) {
      setState(() => _color = Color.fromARGB(255, px[0], px[1], px[2]));
    } else {
      setState(() => _color = const Color(0xFFF4F1EA));
    }
  }

  /// Magic select: selects the perimeter of the object under the tap; if the
  /// tap lands on empty paper near an object, snaps outward in expanding rings
  /// to the closest inked pixel and floods that object.
  Future<void> _magicSelect(Offset page) async {
    final s = _surface;
    if (s == null) return;
    final sx = page.dx.round();
    final sy = page.dy.round();
    var m = await widget.selectionBackend.flood(s, sx, sy, 48, 6);
    if (m == null) {
      // Snap to the closest inked object within 36 px when clicking near an edge.
      const radii = <int>[4, 8, 14, 24, 36];
      const dirs = 12;
      outer:
      for (final r in radii) {
        for (var i = 0; i < dirs; i++) {
          final ang = (2 * math.pi * i) / dirs;
          final px = sx + (math.cos(ang) * r).round();
          final py = sy + (math.sin(ang) * r).round();
          if (px < 0 || py < 0 || px >= pageW || py >= pageH) continue;
          final sample = await widget.selectionBackend.pixel(s, px, py);
          if (sample != null && sample.length >= 4 && sample[3] > 20) {
            m = await widget.selectionBackend.flood(s, px, py, 48, 6);
            if (m != null) break outer;
          }
        }
      }
    }
    if (!mounted) return;
    setState(() {
      _selMask = m;
      if (m != null && _clip != null) _hasNewSelSinceCopy = true;
    });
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
    // A zero-travel click in shape-select mode clears the current selection
    // instead of creating a degenerate 1x1 mask (standard GIMP convention).
    if ((a - b).distance < 3.0) {
      _selClear();
      // §6.39 companion: a zero-travel click in select mode also deactivates
      // any active object (active objects keep taking single-press drags,
      // so "click elsewhere" is the way back to boxing everything).
      if (_selectedCellId != null ||
          _selectedBalloonId != null ||
          _selectedTextId != null) {
        setState(() {
          _selectedCellId = null;
          _selectedBalloonId = null;
          _selectedTextId = null;
        });
      }
      return;
    }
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
    setState(() {
      _selMask = m;
      if (m != null && _clip != null) _hasNewSelSinceCopy = true;
    });
    if (m != null) _startAnts();
  }

  List<Offset> _selectionEdges() {
    if (!identical(_antsEdgesMask, _selMask)) {
      _antsEdgesMask = _selMask;
      _antsEdges = _selMask == null ? const [] : maskEdgeOffsets(_selMask!);
    }
    return _antsEdges;
  }

  void _startAnts() {
    _antsTimer ??= Timer.periodic(const Duration(milliseconds: 180), (t) {
      if (!mounted || _selMask == null) {
        t.cancel();
        _antsTimer = null;
        return;
      }
      _antsPhase.value = (_antsPhase.value + 1) % 4;
    });
  }

  Future<void> _applySelEdit(SelEditDto? r) async {
    if (r == null) return;
    if (r.mask != null) {
      if (!mounted) return;
      setState(() => _selMask = r.mask);
    }
    if (r.dirty.isNotEmpty) await _applyInk(r.dirty, tileSize);
  }

  Future<void> _selFlip(bool horizontal) async {
    final fp = _floatingPaste;
    if (fp != null) {
      setState(() {
        if (horizontal) {
          fp.flipH = !fp.flipH;
        } else {
          fp.flipV = !fp.flipV;
        }
      });
      return;
    }
    final s = _surface;
    final m = _selMask;
    if (s == null || m == null) return;
    _applySelEdit(await widget.selectionBackend.flip(s, m, horizontal));
  }

  Future<void> _selRotate() async {
    final fp = _floatingPaste;
    if (fp != null) {
      setState(() => fp.rotation += math.pi / 2);
      return;
    }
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
    if (_floatingPaste != null) {
      _discardFloatingPaste();
      return;
    }
    final s = _surface;
    final m = _selMask;
    if (s == null || m == null) return;
    final dirty = await widget.selectionBackend.erase(s, m);
    if (dirty.isNotEmpty) await _applyInk(dirty, tileSize);
  }

  Future<void> _selInvert() async {
    final s = _surface;
    final m = _selMask;
    if (s == null || m == null) return;
    final dirty = await widget.selectionBackend.invert(s, m);
    if (dirty.isNotEmpty) await _applyInk(dirty, tileSize);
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
    if (dirty.isNotEmpty) await _applyInk(dirty, tileSize);
  }

  Future<void> _selCopy() async {
    final fp = _floatingPaste;
    if (fp != null) {
      _clip = await resampleFloatingPasteAsync(fp);
      _hasNewSelSinceCopy = false;
      return;
    }
    final s = _surface;
    final m = _selMask;
    if (s == null || m == null) return;
    _clip = await widget.selectionBackend.extract(s, m);
    _hasNewSelSinceCopy = false;
  }

  /// Smart paste:
  /// - If the user drew a new selection area after copying, scales the copy to
  ///   fit that new selection's bounding box.
  /// - Otherwise pastes at the cursor location (centered on `_lastCursorPage`),
  ///   keeping the copied object's original size.
  /// Pasted artwork enters an interactive floating state with move / resize /
  /// rotate handles until committed (Enter, Apply, tap outside, or tool switch).
  Future<void> _selPaste() async {
    final s = _surface;
    final c = _clip;
    if (s == null || c == null) return;
    if (_floatingPaste != null) {
      await _commitFloatingPaste();
    }
    final Rect targetRect;
    final m = _selMask;
    if (_hasNewSelSinceCopy && m != null && m.w > 0 && m.h > 0) {
      targetRect = Rect.fromLTWH(
        m.ox.toDouble(),
        m.oy.toDouble(),
        m.w.toDouble(),
        m.h.toDouble(),
      );
    } else {
      final w = math.max(1.0, c.width.toDouble());
      final h = math.max(1.0, c.height.toDouble());
      final cursor = _lastCursorPage;
      if (cursor != null) {
        targetRect = Rect.fromCenter(center: cursor, width: w, height: h);
      } else {
        targetRect = Rect.fromLTWH(
          (c.ox + 12).toDouble(),
          (c.oy + 12).toDouble(),
          w,
          h,
        );
      }
    }
    final fp = FloatingPaste(
      clip: c,
      rect: targetRect,
    );
    setState(() {
      _mode = 'select';
      _selMask = null;
      _antsTimer?.cancel();
      _antsTimer = null;
      _hasNewSelSinceCopy = false;
      _floatingPaste?.dispose();
      _floatingPaste = fp;
    });
    // Decode preview image asynchronously so handles appear immediately.
    decodeClipImage(c).then((img) {
      if (img == null) return;
      if (!mounted || !identical(_floatingPaste, fp)) {
        img.dispose();
        return;
      }
      setState(() => fp.image = img);
    });
  }

  /// Bake the floating pasted object onto the raster surface at its current
  /// position, scale, rotation, and flip state.
  Future<void> _commitFloatingPaste() async {
    final fp = _floatingPaste;
    final s = _surface;
    if (fp == null) return;
    setState(() {
      _floatingPaste = null;
      _floatingHandle = null;
    });
    if (s != null) {
      final transformed = await resampleFloatingPasteAsync(fp);
      final dirty = await widget.selectionBackend.paste(s, transformed, 0, 0);
      if (dirty.isNotEmpty) await _applyInk(dirty, tileSize);
      await _refreshHistory();
      await _clipGutters();
    }
    fp.dispose();
  }

  void _discardFloatingPaste() {
    final fp = _floatingPaste;
    if (fp == null) return;
    setState(() {
      _floatingPaste = null;
      _floatingHandle = null;
    });
    fp.dispose();
  }

  void _updateFloatingDrag(Offset pagePt) {
    final fp = _floatingPaste;
    final handle = _floatingHandle;
    final startPt = _floatingDragStartPage;
    final startRect = _floatingStartRect;
    if (fp == null || handle == null || startPt == null || startRect == null) {
      return;
    }
    if (handle == FloatingPasteHandle.move) {
      final delta = pagePt - startPt;
      setState(() => fp.rect = startRect.shift(delta));
      return;
    }
    if (handle == FloatingPasteHandle.rotate) {
      final c = startRect.center;
      final angle = math.atan2(pagePt.dy - c.dy, pagePt.dx - c.dx);
      setState(() => fp.rotation = _floatingStartRot + (angle - _floatingStartAngle));
      return;
    }
    // Corner / edge resize in the start box's unrotated local frame so handles
    // feel natural even after rotation, keeping the opposite anchor pinned.
    final cos = math.cos(-_floatingStartRot);
    final sin = math.sin(-_floatingStartRot);
    final rel = pagePt - startRect.center;
    final lx = rel.dx * cos - rel.dy * sin;
    final ly = rel.dx * sin + rel.dy * cos;
    var left = -startRect.width / 2;
    var right = startRect.width / 2;
    var top = -startRect.height / 2;
    var bottom = startRect.height / 2;
    const minSide = 8.0;
    switch (handle) {
      case FloatingPasteHandle.topLeft:
        left = math.min(lx, right - minSide);
        top = math.min(ly, bottom - minSide);
      case FloatingPasteHandle.topRight:
        right = math.max(lx, left + minSide);
        top = math.min(ly, bottom - minSide);
      case FloatingPasteHandle.bottomLeft:
        left = math.min(lx, right - minSide);
        bottom = math.max(ly, top + minSide);
      case FloatingPasteHandle.bottomRight:
        right = math.max(lx, left + minSide);
        bottom = math.max(ly, top + minSide);
      case FloatingPasteHandle.top:
        top = math.min(ly, bottom - minSide);
      case FloatingPasteHandle.bottom:
        bottom = math.max(ly, top + minSide);
      case FloatingPasteHandle.left:
        left = math.min(lx, right - minSide);
      case FloatingPasteHandle.right:
        right = math.max(lx, left + minSide);
      case FloatingPasteHandle.move:
      case FloatingPasteHandle.rotate:
        break;
    }
    final localCenterShift = Offset((left + right) / 2, (top + bottom) / 2);
    final fcos = math.cos(_floatingStartRot);
    final fsin = math.sin(_floatingStartRot);
    final worldCenter = startRect.center +
        Offset(
          localCenterShift.dx * fcos - localCenterShift.dy * fsin,
          localCenterShift.dx * fsin + localCenterShift.dy * fcos,
        );
    setState(() {
      fp.rect = Rect.fromCenter(
        center: worldCenter,
        width: right - left,
        height: bottom - top,
      );
    });
  }

  void _selClear() {
    if (_floatingPaste != null) {
      _discardFloatingPaste();
      return;
    }
    setState(() {
      _selMask = null;
      _antsTimer?.cancel();
      _antsTimer = null;
    });
  }

  /// Long-press / right-click popup on the Select button: shape presets +
  /// magic select (closest object perimeter).
  Future<void> _showSelMenu() async {
    final box = _selectKey.currentContext?.findRenderObject() as RenderBox?;
    final origin = box?.localToGlobal(Offset.zero) ?? Offset.zero;
    final tool = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
          origin.dx, origin.dy + 48, origin.dx + 240, origin.dy),
      items: const [
        PopupMenuItem(
          value: 'rect',
          child: Row(children: [
            Icon(Icons.crop_square, size: 18),
            SizedBox(width: 8),
            Text('Rectangle'),
          ]),
        ),
        PopupMenuItem(
          value: 'square',
          child: Row(children: [
            Icon(Icons.check_box_outline_blank, size: 18),
            SizedBox(width: 8),
            Text('Square'),
          ]),
        ),
        PopupMenuItem(
          value: 'ellipse',
          child: Row(children: [
            Icon(Icons.panorama_fish_eye, size: 18),
            SizedBox(width: 8),
            Text('Oval'),
          ]),
        ),
        PopupMenuItem(
          value: 'circle',
          child: Row(children: [
            Icon(Icons.circle_outlined, size: 18),
            SizedBox(width: 8),
            Text('Circle'),
          ]),
        ),
        PopupMenuItem(
          value: 'magic',
          child: Row(children: [
            Icon(Icons.auto_fix_high, size: 18),
            SizedBox(width: 8),
            Text('Magic select'),
          ]),
        ),
      ],
    );
    if (tool != null && mounted) {
      setState(() {
        _mode = 'select';
        _selShapeTool = tool;
      });
    }
  }

  String get _activeCursorToolKey {
    if (_mode == 'cellEdit') return 'cellEdit';
    if (_mode == 'select') {
      return _selShapeTool == 'magic' ? 'magic' : 'select';
    }
    if (_mode == 'fill') return 'fill';
    if (_mode == 'eyedropper') return 'eyedropper';
    if (_mode == 'letter') {
      return _pendingBalloon == BalloonType.thought
          ? 'balloon.thought'
          : 'balloon.speech';
    }
    if (_mode == 'text') return 'text-ibar';
    if (_mode == 'pan') return 'hand';
    return _toolId;
  }

  Widget _selBtn(
    String label,
    IconData icon,
    VoidCallback onPressed, {
    int quarterTurns = 0,
  }) {
    final Widget glyph = quarterTurns == 0
        ? Icon(icon)
        : RotatedBox(quarterTurns: quarterTurns, child: Icon(icon));
    return IconButton(tooltip: label, icon: glyph, onPressed: onPressed);
  }

  // -- undo / redo for vector deletions ------------------------------------

  /// Snapshot of the page's vector layer (top objects + cells) as one JSON
  /// payload; null when the backends are unavailable.
  void _recordEdit(JournalCommand command) {
    _undoJournal.add(command);
    _redoJournal.clear();
  }

  Future<String?> _captureDeleteOp(String pageId) async {
    try {
      final objs = await widget.lettering.objects(widget.book.id, pageId);
      final cells = await widget.library.cells(widget.book.id, pageId);
      return jsonEncode({'objects': objs, 'cells': cells});
    } catch (_) {
      return null;
    }
  }

  Future<void> _pushDeleteUndo(String pageId) async {
    final payload = await _captureDeleteOp(pageId);
    if (payload != null) {
      _recordEdit(
        JournalCommand(
          JournalKind.vector,
          pageId: pageId,
          payload: payload,
        ),
      );
    }
  }

  /// Restores a captured vector-layer payload: objects diff-restore exactly
  /// (z-order included); cells missing from the page are re-created via
  /// addShape + setCellStyle (new id, appended on top).
  Future<void> _applyDeleteOp(String payload, {String? pageId}) async {
    final pid = pageId ?? _pageId;
    if (pid == null) return;
    List<dynamic> objs = const [];
    List<dynamic> cells = const [];
    try {
      final m = jsonDecode(payload) as Map<String, dynamic>;
      objs = (m['objects'] as List?) ?? const [];
      cells = (m['cells'] as List?) ?? const [];
    } catch (_) {
      return;
    }
    String idOf(Object? e) {
      try {
        return (jsonDecode(e as String) as Map)['id'] as String? ?? '';
      } catch (_) {
        return '';
      }
    }
    try {
      final current = await widget.lettering.objects(widget.book.id, pid);
      final targetIds = {for (final o in objs) idOf(o)};
      for (final c in current) {
        if (!targetIds.contains(idOf(c))) {
          await widget.lettering.deleteObject(widget.book.id, pid, idOf(c));
        }
      }
      final haveIds = {for (final c in current) idOf(c)};
      for (final o in objs) {
        if (!haveIds.contains(idOf(o))) {
          await widget.lettering.addObject(widget.book.id, pid, o as String);
        }
      }
      for (var i = 0; i < objs.length; i++) {
        await widget.lettering.moveObject(
            widget.book.id, pid, idOf(objs[i]), i);
      }
      final curCells = await widget.library.cells(widget.book.id, pid);
      final targetCellIds = {for (final c in cells) idOf(c)};
      for (final c in curCells) {
        final cellId = idOf(c);
        if (!targetCellIds.contains(cellId)) {
          await widget.library.deleteCell(widget.book.id, pid, cellId);
        }
      }
      final haveCellIds = {
        for (final c in await widget.library.cells(widget.book.id, pid)) idOf(c)
      };
      for (final c in cells) {
        final s = c as String;
        Map<String, dynamic> m;
        try {
          m = jsonDecode(s) as Map<String, dynamic>;
        } catch (_) {
          continue;
        }
        if (haveCellIds.contains(idOf(s))) continue;
        final shape = m['shape'] as Map<String, dynamic>? ?? const {};
        final kind = shape['kind'] as String? ?? 'rect';
        final pts = <double>[
          for (final p in (shape['points'] as List? ?? const []))
            (p as num).toDouble(),
        ];
        final cellId = idOf(s);
        final restored = await widget.library.restoreDeletedCell(
            widget.book.id, pid, cellId);
        if (!restored) {
          // Compatibility fallback for test doubles and sessions that predate
          // native cell snapshots. Native restores preserve ID and raster.
          final newId =
              await widget.library.addShape(widget.book.id, pid, kind, pts);
          if (newId == null) continue;
          await widget.library.setCellStyle(
            widget.book.id,
            pid,
            newId,
            borderWidth: (m['borderWidth'] as num?)?.toDouble(),
            borderColor: m['borderColor'] as String?,
            gutterEnabled: m['gutterEnabled'] as bool? ?? true,
            gutterWidth: (m['gutterWidth'] as num?)?.toDouble(),
            onTop: m['onTop'] as bool? ?? true,
            borderStyle: m['borderStyle'] as String?,
            borderNibAngle: (m['borderNibAngle'] as num?)?.toDouble(),
            borderTexture: m['borderTexture'] as bool?,
          );
        }
      }
    } catch (_) {}
    if (!mounted) return;
    await _refreshCells();
    await _refreshBalloons();
  }

  /// Ctrl+Delete: delete the selected object (cell > balloon > text); with
  /// nothing selected the object in scope is the page itself. In-book deletes
  /// never ask for confirmation — undo is the recovery path.
  Future<void> _deleteSelected() async {
    final cid = _selectedCellId;
    if (cid != null) {
      await _deleteCell(cid);
      return;
    }
    final bid = _selectedBalloonId;
    if (bid != null) {
      await _deleteTopObject('balloon', bid);
      return;
    }
    final tid = _selectedTextId;
    if (tid != null) {
      await _deleteTopObject('text', tid);
      return;
    }
    final pid = _pageId;
    if (pid == null) return;
    await _removePage(pid);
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
    if (_undoRunning) return;
    _undoRunning = true;
    try {
      await _feedQ;
      if (!mounted) return;
      await _undoJournalStep();
    } finally {
      _undoRunning = false;
    }
  }

  Future<void> _prepareJournalPage(JournalCommand command) async {
    final pid = command.pageId;
    if (pid != null && pid != _pageId) {
      await _openPage(pid);
    }
  }

  Future<void> _undoJournalStep() async {
    // Surfaces opened before the journal existed retain a legacy raster-only
    // fallback. New operations always use the chronological command list.
    if (_undoJournal.isEmpty) {
      final s = _surface;
      if (s == null) return;
      final dirty = await widget.backend.undo(s);
      if (dirty.isNotEmpty) await _applyInk(dirty, tileSize);
      _scheduleThumbRefresh();
      await _refreshHistory();
      return;
    }
    final command = _undoJournal.removeLast();
    if (command.kind == JournalKind.view) {
      _redoJournal.add(
        JournalCommand(JournalKind.view, rotation: vp.rotation),
      );
      setState(() => vp.rotation = command.rotation ?? vp.rotation);
      vp.notify();
      return;
    }
    await _prepareJournalPage(command);
    if (!mounted) return;
    final pid = _pageId;
    if (pid == null) return;
    if (command.kind == JournalKind.vector) {
      final payload = command.payload;
      if (payload == null) return;
      final current = await _captureDeleteOp(pid);
      if (!mounted) return;
      if (current != null) {
        _redoJournal.add(
          JournalCommand(
            JournalKind.vector,
            pageId: pid,
            payload: current,
          ),
        );
      }
      await _applyDeleteOp(payload, pageId: pid);
      if (mounted) setState(() {});
      return;
    }
    final s = _surface;
    if (s == null) return;
    _redoJournal.add(JournalCommand(JournalKind.raster, pageId: pid));
    final dirty = await widget.backend.undo(s);
    if (!mounted) return;
    if (dirty.isNotEmpty) await _applyInk(dirty, tileSize);
    if (!mounted) return;
    _scheduleThumbRefresh();
    await _refreshHistory();
  }

  /// Gutter clip (slice I): ink inside the content box but outside every
  /// cell is cleared in the surface; run after strokes and cell changes.
  Future<void> _clipGutters() async {
    _scheduleThumbRefresh();
    final s = _surface;
    final pid = _pageId;
    if (s == null || pid == null) return;
    try {
      final dirty =
          await cellsClipPage(bookId: widget.book.id, pageId: pid, surface: s);
      if (dirty.isNotEmpty) await _applyInk(dirty, tileSize);
    } catch (_) {
      // native lib absent (widget tests): clipping is a no-op there
    }
  }

  Timer? _thumbRefreshTimer;

  /// Sidebar thumbnails lagged behind the page whenever marks were made or
  /// removed between page switches (thumbs were only captured when LEAVING
  /// a page). Debounce-capture the current page shortly after edits settle
  /// (~0.6s) so the sidebar stays accurate at a reasonable rate without
  /// re-rasterizing per stroke event.
  void _scheduleThumbRefresh() {
    _thumbRefreshTimer?.cancel();
    _thumbRefreshTimer = Timer(const Duration(milliseconds: 600), () {
      _refreshCurrentThumb();
    });
  }

  Future<void> _refreshCurrentThumb() async {
    final pid = _pageId;
    if (pid == null || !mounted) return;
    final thumb = await capturePageThumbnail(
      tiles: tiles,
      pageW: pageW,
      pageH: pageH,
      tileSize: tileSize,
    );
    if (!mounted || _pageId != pid || thumb == null) return;
    setState(() {
      _pageThumbs[pid]?.dispose();
      _pageThumbs[pid] = thumb;
    });
  }

  Future<void> _redo() async {
    if (_undoRunning) return;
    _undoRunning = true;
    try {
      await _feedQ;
      if (!mounted) return;
      await _redoJournalStep();
    } finally {
      _undoRunning = false;
    }
  }

  Future<void> _redoJournalStep() async {
    if (_redoJournal.isEmpty) {
      final s = _surface;
      if (s == null) return;
      final dirty = await widget.backend.redo(s);
      if (dirty.isNotEmpty) await _applyInk(dirty, tileSize);
      _scheduleThumbRefresh();
      await _refreshHistory();
      return;
    }
    final command = _redoJournal.removeLast();
    if (command.kind == JournalKind.view) {
      _undoJournal.add(
        JournalCommand(JournalKind.view, rotation: vp.rotation),
      );
      setState(() => vp.rotation = command.rotation ?? vp.rotation);
      vp.notify();
      return;
    }
    await _prepareJournalPage(command);
    if (!mounted) return;
    final pid = _pageId;
    if (pid == null) return;
    if (command.kind == JournalKind.vector) {
      final payload = command.payload;
      if (payload == null) return;
      final current = await _captureDeleteOp(pid);
      if (!mounted) return;
      if (current != null) {
        _undoJournal.add(
          JournalCommand(
            JournalKind.vector,
            pageId: pid,
            payload: current,
          ),
        );
      }
      await _applyDeleteOp(payload, pageId: pid);
      if (mounted) setState(() {});
      return;
    }
    final s = _surface;
    if (s == null) return;
    _undoJournal.add(JournalCommand(JournalKind.raster, pageId: pid));
    final dirty = await widget.backend.redo(s);
    if (!mounted) return;
    if (dirty.isNotEmpty) await _applyInk(dirty, tileSize);
    _scheduleThumbRefresh();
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
    // While a text field is being edited inline, the keyboard belongs to the
    // field: only Escape (cancel the edit) is handled here, every app
    // shortcut stays muted so typing never triggers canvas actions.
    if (_inlineEditTextId != null) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        _cancelInlineTextEdit();
      }
      return;
    }
    final hw = HardwareKeyboard.instance;
    final ctrl = hw.isControlPressed || hw.isMetaPressed;
    final shift = hw.isShiftPressed;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter && _floatingPaste != null) {
      _commitFloatingPaste();
      return;
    }
    // Desktop: Ctrl+Delete removes the selected object (page asks first).
    if (ctrl && key == LogicalKeyboardKey.delete) {
      _deleteSelected();
      return;
    }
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

  void _fitHeight() {
    if (_lastVw > 0 && _lastVh > 0) {
      _userTransformed = true;
      vp.fitHeight(pageW, pageH, _lastVw, _lastVh);
    }
  }

  /// Connected popout positioned directly below [key].
  RelativeRect _menuBelow(GlobalKey key, {double width = 180}) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return const RelativeRect.fromLTRB(0, 48, 180, 0);
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    final origin = box.localToGlobal(Offset(0, box.size.height));
    final size = overlay?.size ?? const Size(1200, 800);
    return RelativeRect.fromLTRB(
      origin.dx,
      origin.dy,
      math.max(0, size.width - origin.dx - math.max(width, box.size.width)),
      math.max(0, size.height - origin.dy),
    );
  }

  Future<void> _showZoomMenu() async {
    final choice = await showMenu<String>(
      context: context,
      position: _menuBelow(_zoomBtnKey, width: 160),
      items: const [
        PopupMenuItem(
          value: 'fitWidth',
          child: Row(children: [
            Icon(Icons.fit_screen, size: 18),
            SizedBox(width: 8),
            Text('Fit width'),
          ]),
        ),
        PopupMenuItem(
          value: 'fitHeight',
          child: Row(children: [
            Icon(Icons.height, size: 18),
            SizedBox(width: 8),
            Text('Fit height'),
          ]),
        ),
      ],
    );
    if (!mounted) return;
    if (choice == 'fitWidth') {
      _fitPage();
    } else if (choice == 'fitHeight') {
      _fitHeight();
    }
  }

  Future<void> _clearPage({bool removeCells = false}) async {
    _discardFloatingPaste();
    _selClear();
    final s = _surface;
    final pid = _pageId;
    if (s != null) {
      final mask = await widget.selectionBackend
          .shape(s, 'rect', 0, 0, pageW.round() - 1, pageH.round() - 1);
      if (mask != null) {
        final dirty = await widget.selectionBackend.erase(s, mask);
        if (dirty.isNotEmpty) await _applyInk(dirty, tileSize);
      }
      await _refreshHistory();
    }
    if (removeCells && pid != null) {
      final ids = [for (final raw in _cellJson) _cellId(raw)];
      for (final cid in ids) {
        await widget.library.deleteCell(widget.book.id, pid, cid);
      }
      await _refreshCells();
    }
  }

  /// Clear-page confirmation dialog that also asks whether to remove all cells.
  Future<(bool, bool)> _confirmClearPage() async {
    var removeCells = false;
    final hasCells = _cellJson.isNotEmpty;
    final res = await showDialog<(bool, bool)>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Clear page?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Erase all drawn artwork on page $_pageId?'),
              if (hasCells) ...[
                const SizedBox(height: 8),
                CheckboxListTile(
                  key: const Key('clear-remove-cells-checkbox'),
                  contentPadding: EdgeInsets.zero,
                  value: removeCells,
                  title: const Text('Also remove cells'),
                  onChanged: (v) =>
                      setDialogState(() => removeCells = v ?? false),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop((false, false)),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop((true, removeCells)),
              child: const Text('Clear'),
            ),
          ],
        ),
      ),
    );
    return res ?? (false, false);
  }

  Future<void> _showPageMenu() async {
    final canDelete = _pageId != null;
    final hasPage = _pageId != null;
    final choice = await showMenu<String>(
      context: context,
      position: _menuBelow(_pageBtnKey, width: 160),
      items: [
        const PopupMenuItem(
          value: 'new',
          child: Row(children: [
            Icon(Icons.note_add, size: 18),
            SizedBox(width: 8),
            Text('New'),
          ]),
        ),
        PopupMenuItem(
          value: 'delete',
          enabled: canDelete,
          child: const Row(children: [
            Icon(Icons.delete_outline, size: 18),
            SizedBox(width: 8),
            Text('Delete'),
          ]),
        ),
        PopupMenuItem(
          value: 'clear',
          enabled: hasPage,
          child: const Row(children: [
            Icon(Icons.layers_clear, size: 18),
            SizedBox(width: 8),
            Text('Clear'),
          ]),
        ),
        PopupMenuItem(
          key: const Key('page-menu-copy'),
          value: 'copy',
          enabled: _pages.isNotEmpty,
          child: const Row(children: [
            Icon(Icons.content_copy_outlined, size: 18),
            SizedBox(width: 8),
            Text('Copy pages…'),
          ]),
        ),
      ],
    );
    if (!mounted || choice == null) return;
    if (choice == 'new') {
      await _newPage();
    } else if (choice == 'delete' && _pageId != null) {
      await _removePage(_pageId!);
    } else if (choice == 'clear' && _pageId != null) {
      final (ok, removeCells) = await _confirmClearPage();
      if (ok) {
        await _clearPage(removeCells: removeCells);
      }
    } else if (choice == 'copy') {
      await _copyPagesToBook();
    }
  }

  Future<void> _copyPagesToBook() async {
    if (_pages.isEmpty) return;
    await _commitFloatingPaste();
    await _feedQ;
    final s = _surface;
    final pid = _pageId;
    if (s != null && pid != null) {
      await widget.library.pageSave(s, widget.book.id, pid);
    }
    // Load ONLY local books (remote-only offloaded books never appear here).
    final allLocal = await widget.library.list();
    if (!mounted) return;
    final others = allLocal.where((b) => b.id != widget.book.id).toList();
    final sel = await showDialog<CopyPagesSelection>(
      context: context,
      builder: (_) => CopyPagesDialog(
        sourceBookTitle: widget.bookTitle ?? widget.book.title,
        pages: _pages,
        initialPageId: _pageId,
        otherLocalBooks: others,
      ),
    );
    if (sel == null || sel.pageIds.isEmpty || !mounted) return;
    try {
      final dst = await widget.library.copyPages(
        widget.book.id,
        sel.pageIds,
        targetBookId: sel.targetBookId,
        newBookTitle: sel.newBookTitle,
      );
      if (!mounted) return;
      final n = sel.pageIds.length;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Copied $n page${n == 1 ? '' : 's'} to "${dst.title}"',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Copy pages failed: $e')),
      );
    }
  }

  Future<void> _showCellsMenu() async {
    if (_pageId == null) return;
    final choice = await showMenu<String>(
      context: context,
      position: _menuBelow(_cellsBtnKey, width: 210),
      items: [
        const PopupMenuItem(
          value: 'add',
          child: Row(children: [
            Icon(Icons.add_box_outlined, size: 18),
            SizedBox(width: 8),
            Flexible(child: Text('Add cell', overflow: TextOverflow.ellipsis)),
          ]),
        ),
        PopupMenuItem(
          value: 'edit',
          child: Row(children: [
            const Icon(Icons.open_with, size: 18),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                _mode == 'cellEdit' ? 'Move / edit (active)' : 'Move / edit',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ]),
        ),
        const PopupMenuItem(
          value: 'layout',
          child: Row(children: [
            Icon(Icons.grid_view, size: 18),
            SizedBox(width: 8),
            Flexible(child: Text('Layout', overflow: TextOverflow.ellipsis)),
          ]),
        ),
        const PopupMenuItem(
          value: 'grid',
          child: Row(children: [
            Icon(Icons.grid_on, size: 18),
            SizedBox(width: 8),
            Flexible(child: Text('Grid', overflow: TextOverflow.ellipsis)),
          ]),
        ),
        PopupMenuItem(
          value: 'polygon',
          child: Row(children: [
            const Icon(Icons.polyline, size: 18),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                _polyMode ? 'Polygon (active)' : 'Polygon',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ]),
        ),
      ],
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'add':
        await _addCell();
      case 'edit':
        _commitFloatingPaste();
        setState(() {
          _mode = _mode == 'cellEdit' ? 'select' : 'cellEdit';
          _hoveredCellId = null;
        });
      case 'layout':
        await _pickLayout();
      case 'grid':
        await _pickGrid();
      case 'polygon':
        setState(() {
          _polyMode = !_polyMode;
          _polyPts.clear();
          _polyNearStart = false;
          _freehandMode = false;
          _freehandPts.clear();
          _freehandDrawing = false;
        });
    }
  }

  void _runAction(String action) {
    switch (action) {
      case 'undo':
        _undo();
      case 'redo':
        _redo();
      case 'pen':
        _commitFloatingPaste();
        setState(() {
          _mode = 'draw';
          _toolId = 'core.pen';
        });
      case 'eraser':
        _commitFloatingPaste();
        setState(() {
          _mode = 'draw';
          _toolId = 'core.eraser';
        });
      case 'fill':
        _commitFloatingPaste();
        setState(() => _mode = 'fill');
      case 'select':
        setState(() => _mode = 'select');
      case 'eyedropper':
        _commitFloatingPaste();
        setState(() => _mode = 'eyedropper');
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

  /// Slice J: per-page gutter + border thickness + border color dialog.
  Future<void> _openPageSetup() async {
    final pid = _pageId;
    if (pid == null) return;
    final res = await showDialog<(double, double, Color)>(
      context: context,
      builder: (context) => _PageSetupDialog(
        gutter: _setupGutter,
        border: _borderWidth,
        borderColor: _borderColor,
      ),
    );
    if (res == null) return;
    await widget.library.applyPageSetup(
      widget.book.id,
      pid,
      res.$1,
      res.$2,
      colorToHex(res.$3),
    );
    setState(() {
      _setupGutter = res.$1;
      _borderWidth = res.$2;
      _borderColor = res.$3;
    });
    await _refreshCells();
  }

  /// Per-cell styling dialog: border thickness & color overrides, gutter
  /// on/off (allow overlap), and on-top / on-bottom stacking when gutter is off.
  Future<void> _openCellStyle(String cellId) async {
    final pid = _pageId;
    if (pid == null) return;
    double? bw;
    Color? bc;
    var gutterEnabled = true;
    double? gw;
    var onTop = true;
    String? bStyle;
    double? bNib;
    var bTex = false;
    for (final raw in _cellJson) {
      if (_cellId(raw) != cellId) continue;
      try {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        if (map['borderWidth'] is num) {
          bw = (map['borderWidth'] as num).toDouble();
        }
        if (map['borderColor'] is String) {
          bc = parseHexColor(map['borderColor'] as String,
              fallback: _borderColor);
        }
        if (map['gutterEnabled'] is bool) {
          gutterEnabled = map['gutterEnabled'] as bool;
        }
        if (map['gutterWidth'] is num) {
          gw = (map['gutterWidth'] as num).toDouble();
        }
        if (map['onTop'] is bool) {
          onTop = map['onTop'] as bool;
        }
        if (map['borderStyle'] is String &&
            const ['solid', 'calligraphy', 'jagged', 'dashed', 'none']
                .contains(map['borderStyle'])) {
          bStyle = map['borderStyle'] as String;
        }
        if (map['borderNibAngle'] is num) {
          bNib = (map['borderNibAngle'] as num).toDouble();
        }
        if (map['borderTexture'] is bool) {
          bTex = map['borderTexture'] as bool;
        }
      } catch (_) {}
      break;
    }
    final res = await showDialog<_CellStyleResult>(
      context: context,
      builder: (context) => _CellStyleDialog(
        cellId: cellId,
        pageBorderWidth: _borderWidth,
        pageBorderColor: _borderColor,
        pageGutter: _setupGutter,
        borderWidth: bw,
        borderColor: bc,
        gutterEnabled: gutterEnabled,
        gutterWidth: gw,
        onTop: onTop,
        borderStyle: bStyle,
        borderNibAngle: bNib,
        borderTexture: bTex,
      ),
    );
    if (res == null) return;
    await widget.library.setCellStyle(
      widget.book.id,
      pid,
      cellId,
      borderWidth: res.borderWidth,
      borderColor: res.borderColor == null ? null : colorToHex(res.borderColor!),
      gutterEnabled: res.gutterEnabled,
      gutterWidth: res.gutterWidth,
      onTop: res.onTop,
      borderStyle: res.borderStyle,
      borderNibAngle: res.borderNibAngle,
      borderTexture: res.borderTexture,
    );
    await _refreshCells();
  }

  Future<void> _openHelp() async {
    await showDialog<void>(
      context: context,
      builder: (context) => _HelpDialog(
        shortcuts: _shortcuts,
        stylusOnly: _stylusOnly,
        onStylusOnlyChanged: _setStylusOnly,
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
    // Load cell metadata for any other pages so their thumbnails & collapsible
    // cell lists render immediately in the left bar.
    for (final p in pages) {
      if (p.id == first) continue;
      final cj = await widget.library.cells(widget.book.id, p.id);
      final borders = await _bordersFor(cj);
      List<String> tj = const [];
      try {
        tj = await widget.lettering.objects(widget.book.id, p.id);
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _cellsByPage[p.id] = cj;
        _bordersByPage[p.id] = borders;
        _topsByPage[p.id] = tj;
      });
    }
  }

  Future<void> _openPage(String id) async {
    await _commitFloatingPaste();
    await _saveAndCloseCurrent();
    final surface = await widget.library.pageOpen(widget.book.id, id);
    if (!mounted) return;
    tiles = FfiTileImages();
    // BUG-R3-01: upload the tiles restored from disk so a reopened page
    // renders before any new stroke.
    final initial = await widget.backend.surfaceTiles(surface);
    if (!mounted) return;
    if (initial.isNotEmpty) {
      await _applyInk(initial, tileSize);
    }
    _ctrl = StrokeController(
      backend: widget.backend,
      surface: surface,
      images: tiles,
      preview: _livePreview,
      onEnd: () => _recordEdit(
        JournalCommand(JournalKind.raster, pageId: id),
      ),
    );
    _surface = surface;
    _pageId = id;
    await _refreshBalloons();
    // slice J: page setup (gutter + border thickness + border color) precedes border render
    final st = await widget.library.fetchPageSetup(widget.book.id, id);
    if (st != null) {
      _setupGutter = st.gutter;
      _borderWidth = st.borderWidth;
      _borderColor = parseHexColor(st.borderColor);
    }
    final cellJson = await widget.library.cells(widget.book.id, id);
    final renders = await _styledBordersFor(cellJson);
    final borders = [for (final r in renders) ...r.polygons];
    if (!mounted) return;
    setState(() {
      _cellJson = cellJson;
      _parsedCells = _parseAllCells(cellJson);
      _cellRenders = renders;
      _cellBorders = borders;
      _cellsByPage[id] = cellJson;
      _bordersByPage[id] = borders;
      if (cellJson.isNotEmpty) _expandedCellPages.add(id);
      _selectedCellId = null;
      _hoveredCellId = null;
      _vertexEdit = false;
      _liveBorderWidth = null;
    });
    await _refreshHistory();
    await _clipGutters();
  }

  /// Cell JSON -> styled border records (width, color, gutter/overlap flags,
  /// and polylines). Uses Rust `cellBorderPolylines` when available and falls
  /// back to pure-Dart outlines when the native library is absent (e.g., tests).
  Future<List<_StyledCellBorder>> _styledBordersFor(
      List<String> cellJson) async {
    final out = <_StyledCellBorder>[];
    for (final raw in cellJson) {
      try {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        final id = map['id'] as String? ?? 'cell';
        final shape = map['shape'] as Map<String, dynamic>?;
        if (shape == null) continue;
        final effWidth = map['borderWidth'] is num
            ? (map['borderWidth'] as num).toDouble().clamp(0.0, 24.0)
            : _borderWidth;
        final effColor = map['borderColor'] is String
            ? parseHexColor(map['borderColor'] as String,
                fallback: _borderColor)
            : _borderColor;
        // Border line-style keys (cells_set_style writes them; absent =
        // solid). Style "none" yields no polylines from Rust, so the cell
        // drops out of the border records entirely (nothing to stroke and
        // nothing to clip borders behind — same as a zero-width border).
        final style = switch (map['borderStyle']) {
          'calligraphy' => BorderStyleDto.calligraphy,
          'jagged' => BorderStyleDto.jagged,
          'dashed' => BorderStyleDto.dashed,
          'none' => BorderStyleDto.none,
          _ => BorderStyleDto.solid,
        };
        final nib = map['borderNibAngle'] is num
            ? (map['borderNibAngle'] as num).toDouble()
            : null;
        final texture =
            map['borderTexture'] is bool ? map['borderTexture'] as bool : false;
        final gutterEnabled =
            map['gutterEnabled'] is bool ? map['gutterEnabled'] as bool : true;
        final onTop = map['onTop'] is bool ? map['onTop'] as bool : true;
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
        final polys = <List<Offset>>[];
        try {
          final lines = await cellBorderPolylines(
            shape: CellShapeDto(kind: kind, points: pts),
            border: CellBorderDto(
                style: style,
                width: effWidth,
                nibAngle: nib,
                texture: texture),
            seed: 7,
          );
          for (final flatLine in lines) {
            final poly = <Offset>[];
            for (var i = 0; i + 1 < flatLine.length; i += 2) {
              poly.add(Offset(flatLine[i], flatLine[i + 1]));
            }
            if (poly.length >= 2) polys.add(poly);
          }
        } catch (_) {
          polys.addAll(cellOutlinesFromJson([raw]));
        }
        if (polys.isNotEmpty) {
          out.add(_StyledCellBorder(
            id: id,
            polygons: polys,
            borderWidth: effWidth,
            borderColor: effColor,
            gutterEnabled: gutterEnabled,
            onTop: onTop,
            dashed: style == BorderStyleDto.dashed,
          ));
        }
      } catch (_) {
        // foreign cell json: skip rather than crash the editor
      }
    }
    return out;
  }

  Future<List<List<Offset>>> _bordersFor(List<String> cellJson) async {
    final renders = await _styledBordersFor(cellJson);
    return [for (final r in renders) ...r.polygons];
  }

  // --- Ink auto-save ------------------------------------------------------
  // Ink used to reach disk ONLY when leaving the editor (go Home, switch
  // page, widget dispose). Closing the app straight from a book killed the
  // unawaited dispose chain and lost every scribble (live report); the
  // strokes in an OLDER book survived only because navigating away flushed
  // them earlier. Debounce a page save behind the stroke feed, and flush
  // whenever the app is backgrounded or torn down.

  Timer? _autosaveTimer;
  Future<void> _saveChain = Future.value();
  bool _lifecycleHooked = false;

  /// Upload rendered ink and arm the auto-save debounce. Every paint-level
  /// change funnels through here (strokes, fills, undo/redo, paste).
  Future<void> _applyInk(List<DirtyTile> dirty, int tileSize) async {
    await tiles.uploadDirty(dirty, tileSize);
    if (_surface != null && _pageId != null) _markInkDirty();
  }

  void _markInkDirty() {
    if (!_lifecycleHooked && mounted) {
      _lifecycleHooked = true;
      WidgetsBinding.instance.addObserver(this);
    }
    _autosaveTimer?.cancel();
    _autosaveTimer = Timer(const Duration(seconds: 2), _autosaveNow);
  }

  Future<void> _autosaveNow() async {
    _autosaveTimer?.cancel();
    final s = _surface;
    final pid = _pageId;
    if (s == null || pid == null) return;
    _saveChain = _saveChain.then((_) async {
      // Wait for queued stroke samples, then re-check the page: switching
      // pages (or exiting) saves through its own path instead.
      await _feedQ;
      if (_surface != s || _pageId != pid) return;
      await widget.library.pageSave(s, widget.book.id, pid);
    }).catchError((Object e) {
      debugPrint('autosave failed: $e');
    });
    await _saveChain;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Backgrounded/torn down (mobile) or OS teardown signals: flush now.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.inactive) {
      unawaited(_autosaveNow());
    } else if (state == AppLifecycleState.resumed) {
      _markInkDirty(); // backstop: schedule anything still pending
    }
  }

  /// Flush any active paste, queued stroke samples, and raster page save
  /// BEFORE popping back to the bookshelf so the shelf's cover thumbnail
  /// always reads the latest first-page artwork from disk.
  Future<void> flushForExit() async {
    await _commitFloatingPaste();
    final c = _ctrl;
    if (c != null && _drawing) {
      _drawing = false;
      _drawPointerId = null;
      _feedQ = _feedQ.then((_) => c.end());
    }
    _activePointers.clear();
    _multiTouchPanning = false;
    await _feedQ;
    await _saveAndCloseCurrent();
  }

  Future<void> _saveAndCloseCurrent() async {
    await _saveChain;
    final s = _surface;
    final pid = _pageId;
    if (pid != null && tiles.loaded.isNotEmpty) {
      final thumb = await capturePageThumbnail(
        tiles: tiles,
        pageW: pageW,
        pageH: pageH,
        tileSize: tileSize,
      );
      if (thumb != null) {
        _pageThumbs[pid]?.dispose();
        _pageThumbs[pid] = thumb;
      }
    }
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
    _autosaveTimer?.cancel();
    _autosaveTimer = null;
    if (_lifecycleHooked) {
      _lifecycleHooked = false;
      WidgetsBinding.instance.removeObserver(this);
    }
    _thumbRefreshTimer?.cancel();
    _antsTimer?.cancel();
    _antsTimer = null;
    _antsPhase.dispose();
    _keyFocus.dispose();
    _hoverPos.dispose();
    _inlineEditController.dispose();
    _inlineEditFocus.dispose();
    vp.dispose();
    _floatingPaste?.dispose();
    _floatingPaste = null;
    for (final img in _pageThumbs.values) {
      img.dispose();
    }
    _pageThumbs.clear();
    final s = _surface;
    final pid = _pageId;
    final c = _ctrl;
    _surface = null;
    _pageId = null;
    if (c != null && _drawing) {
      _drawing = false;
      _drawPointerId = null;
      _feedQ = _feedQ.then((_) => c.end());
    }
    _activePointers.clear();
    _multiTouchPanning = false;
    if (s != null && pid != null) {
      // BUG-R3-04/BUG-16: flush behind the feed queue, then release the Rust
      // surface so a fast reopen cannot race an unawaited save.
      _feedQ = _feedQ.then((_) async {
        await widget.library.pageSave(s, widget.book.id, pid);
        await widget.backend.closeSurface(s);
      });
    }
    tiles.dispose();
    _livePreview.dispose();
    super.dispose();
  }

  Future<void> _newPage() async {
    final p = await widget.library.addPage(widget.book.id);
    if (p == null || !mounted) return;
    setState(() => _pages = <PageRefDto>[..._pages, p]);
    await _openPage(p.id);
  }

  /// Deletes any page — including the last one (the book is then empty until
  /// reopened; `_boot` auto-seeds a fresh first page). In-book deletes are
  /// confirmation-free by design (user's call: undo is the recovery path).
  /// When the CURRENT page goes away its live surface is flushed and released
  /// first, so a later reopen/exit can't race an unawaited save.
  Future<void> _removePage(String id) async {
    _undoJournal.removeWhere((command) => command.pageId == id);
    _redoJournal.removeWhere((command) => command.pageId == id);
    final wasCurrent = id == _pageId;
    if (wasCurrent) {
      await _feedQ;
      final c = _ctrl;
      if (c != null && _drawing) {
        _drawing = false;
        _drawPointerId = null;
        _feedQ = _feedQ.then((_) => c.end());
        await _feedQ;
      }
      _activePointers.clear();
      _multiTouchPanning = false;
      final s = _surface;
      _surface = null;
      _pageId = null;
      tiles.dispose();
      tiles = FfiTileImages();
      if (s != null) {
        try {
          await widget.backend.closeSurface(s);
        } catch (_) {}
      }
    }
    await widget.library.deletePage(widget.book.id, id);
    if (!mounted) return;
    _pageThumbs[id]?.dispose();
    _pageThumbs.remove(id);
    _topsByPage.remove(id);
    final pages = await widget.library.pages(widget.book.id);
    setState(() => _pages = pages);
    if (pages.isEmpty) {
      // Zero pages left: hand back to the bookshelf (the caller's onGoHome,
      // or a plain pop when the editor was launched standalone).
      widget.onGoHome?.call();
      return;
    }
    if (wasCurrent) {
      await _openPage(pages.first.id);
    }
  }

  Future<void> _refreshCells() async {
    final pid = _pageId;
    if (pid == null) return;
    final cellJson = await widget.library.cells(widget.book.id, pid);
    final renders = await _styledBordersFor(cellJson);
    final borders = [for (final r in renders) ...r.polygons];
    if (!mounted) return;
    final ids = {for (final raw in cellJson) _cellId(raw)};
    setState(() {
      _cellJson = cellJson;
      _parsedCells = _parseAllCells(cellJson);
      _cellRenders = renders;
      _cellBorders = borders;
      _cellsByPage[pid] = cellJson;
      _bordersByPage[pid] = borders;
      if (cellJson.isNotEmpty) _expandedCellPages.add(pid);
      if (_selectedCellId != null && !ids.contains(_selectedCellId)) {
        _selectedCellId = null;
        _vertexEdit = false;
        _liveBorderWidth = null;
      }
    });
    await _clipGutters();
  }

  /// Parses a cached per-page tops JSON list into (balloons, text fields);
  /// null when there is nothing cached for that page.
  (List<BalloonSpec>, List<TextFieldSpec>)? _parseTopsJson(List<String>? json) {
    if (json == null || json.isEmpty) return null;
    final balloons = <BalloonSpec>[];
    final texts = <TextFieldSpec>[];
    for (final raw in json) {
      final b = BalloonSpec.tryParse(raw);
      if (b != null) {
        balloons.add(b);
        continue;
      }
      final t = TextFieldSpec.tryParse(raw);
      if (t != null) texts.add(t);
    }
    return (balloons, texts);
  }

  /// Reloads the page's balloon top objects (M5 lettering).
  Future<void> _refreshBalloons() async {
    final pid = _pageId;
    if (pid == null) return;
    List<String> json = const [];
    try {
      json = await widget.lettering.objects(widget.book.id, pid);
    } catch (_) {
      // No native lib (widget tests) or a transient store error: degrade to
      // no balloons rather than failing the whole page open.
    }
    if (!mounted) return;
    _topsByPage[pid] = json;
    final balloons = <BalloonSpec>[];
    final texts = <TextFieldSpec>[];
    final order = <String>[];
    for (final raw in json) {
      final b = BalloonSpec.tryParse(raw);
      if (b != null) {
        balloons.add(b);
        order.add(b.id);
        continue;
      }
      final t = TextFieldSpec.tryParse(raw);
      if (t != null) {
        texts.add(t);
        order.add(t.id);
      }
    }
    List<LetterFontDto> fonts = const [];
    try {
      // The app-start prewarm already enumerated (and cached) the list —
      // reuse it; only fall back to the backend if that never ran.
      fonts = TextFontPrewarm.cached ?? await widget.lettering.fonts();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _balloons = balloons;
      _texts = texts;
      _topOrder = order;
      if (fonts.isNotEmpty) _fonts = fonts;
      if (_selectedBalloonId != null &&
          !_balloons.any((b) => b.id == _selectedBalloonId)) {
        _selectedBalloonId = null;
      }
      if (_selectedTextId != null &&
          !_texts.any((t) => t.id == _selectedTextId)) {
        _selectedTextId = null;
      }
    });
  }

  List<ParsedCell> _parseAllCells(List<String> rawList) => [
        for (final raw in rawList) ?parseCellJson(raw),
      ];

  ParsedCell? _parsedCellById(String? id) {
    if (id == null) return null;
    for (final c in _parsedCells) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// Open the Add Cell shape-chooser dialog: circle/oval, square/rect,
  /// triangle, trapezoid (configurable point count), custom polygon, or
  /// freehand closed-loop drawing.
  // -- Balloons (M5 lettering top objects) ---------------------------------
  /// Speech-bubble toolbar dropdown: balloon type. Creating one places it
  /// near the page center, persists it, and enters letter mode so the tail
  /// can be dragged to point at the speaker.
  Future<void> _showBalloonMenu() async {
    await _commitFloatingPaste();
    // Capture the menu position before any await so `context` is never read
    // across an async gap (use_build_context_synchronously).
    final position = _menuBelow(_balloonBtnKey, width: 210);
    if (!mounted) return;
    final type = await showMenu<BalloonType>(
      context: context,
      position: position,
      items: const [
        PopupMenuItem(
          value: BalloonType.speech,
          child: Row(children: [
            Icon(Icons.chat_bubble_outline, size: 18),
            SizedBox(width: 8),
            Text('Speech bubble'),
          ]),
        ),
        PopupMenuItem(
          value: BalloonType.thought,
          child: Row(children: [
            Icon(Icons.filter_vintage, size: 18),
            SizedBox(width: 8),
            Text('Thought bubble'),
          ]),
        ),
      ],
    );
    // Selecting a balloon type arms placement: the cursor becomes the
    // balloon glyph and a canvas click places it (stamp-style). Dismissing
    // the list without choosing still arms the normal (speech) balloon —
    // entering the balloon tool always leaves a type selected.
    setState(() {
      _pendingBalloon = type ?? BalloonType.speech;
      _mode = 'letter';
    });
  }

  /// Creates a balloon of [type] centered on page point [p] (tap-to-place).
  Future<void> _balloonAt(BalloonType type, Offset p) async {
    final pid = _pageId;
    if (pid == null) return;
    const w = 420.0;
    const h = 280.0;
    final b = BalloonSpec(
      id: 'balloon-${DateTime.now().microsecondsSinceEpoch}',
      type: type,
      x: p.dx - w / 2,
      y: p.dy - h / 2,
      w: w,
      h: h,
      tailX: p.dx - 40,
      tailY: p.dy + 220,
    );
    try {
      await widget.lettering.addObject(widget.book.id, pid, b.toJson());
    } catch (_) {}
    // A balloon never lives without its lettering: auto-add the child text
    // field — borderless by design, centred inside the balloon, attached via
    // `parent` so it rides along and stays contained.
    final childW = (w * 0.62).roundToDouble();
    final childH = (h * 0.5).roundToDouble();
    final child = TextFieldSpec(
      id: 'text-${DateTime.now().microsecondsSinceEpoch}',
      x: p.dx - childW / 2,
      y: p.dy - childH / 2,
      w: childW,
      h: childH,
      parent: b.id,
      borderWidth: 0,
    );
    try {
      await widget.lettering.addObject(widget.book.id, pid, child.toJson());
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _balloons = [..._balloons, b];
      _texts = [..._texts, child];
      _topOrder = [..._topOrder, b.id, child.id];
      _selectedBalloonId = b.id;
      _mode = 'letter';
    });
  }

  /// Persists a balloon move / tail drag (called on pointer release).
  Future<void> _persistBalloon(String id) async {
    _cacheCurrentTops();
    final pid = _pageId;
    if (pid == null) return;
    final b = _balloons.where((b) => b.id == id).toList();
    if (b.isEmpty) return;
    try {
      await widget.lettering.updateObject(
          widget.book.id, pid, b.first.toJson());
    } catch (_) {}
  }

  /// Keep every attached text field fully inside its balloon's ellipse
  /// (shrinking oversized fields and pulling them back toward the centre)
  /// — the "always fully contained" contract, enforced at gesture end.
  void _containChildText(String balloonId) {
    final b = _balloons.where((b) => b.id == balloonId).firstOrNull;
    if (b == null) return;
    var changed = false;
    var anyFull = false;
    final next = [..._texts];
    for (var j = 0; j < next.length; j++) {
      final t = next[j];
      if (t.parent != balloonId) continue;
      final contained = containTextFieldInEllipse(
          t, b.center, math.max(b.w / 2 - 4, 0), math.max(b.h / 2 - 4, 0));
      if (contained.x != t.x ||
          contained.y != t.y ||
          contained.w != t.w ||
          contained.h != t.h) {
        changed = true;
        // A smaller embedded box shrinks its lettering's font to fit
        // (shrink-only — resizing back up never grows the font).
        final fit = fitTextFieldToContent(contained);
        next[j] = fit.field;
        anyFull |= fit.full;
      }
    }
    if (changed) setState(() => _texts = next);
    if (anyFull) _showTextFieldFullPopup();
  }

  /// Canvas hover for top objects: the blue border highlight follows the
  /// mouse in the lettering/text/select modes. A borderless child text field
  /// still highlights — the hover ring is independent of its own border.
  void _updateTopHover(Offset pagePt) {
    String? hit;
    if (_mode == 'letter' || _mode == 'text' || _mode == 'select') {
      for (final id in _topOrder.reversed) {
        final b = _balloons.where((x) => x.id == id).firstOrNull;
        if (b != null && balloonBodyHit(pagePt, b)) {
          hit = id;
          break;
        }
        final t = _texts.where((x) => x.id == id).firstOrNull;
        if (t != null && textFieldBodyHit(pagePt, t)) {
          hit = id;
          break;
        }
      }
    }
    if (hit != _hoveredTopId) setState(() => _hoveredTopId = hit);

    // Auto tool switching, armed from the sidebar: hovering an object (its
    // hover region extends across its handles — "still on the object" until
    // you pass them) switches to that object's tool; moving past everything
    // returns to select. Transient tools the user is mid-action with
    // (draw/fill/eyedropper/cellEdit) never auto-switch.
    if (!_autoToolArmed || _dragTextId != null) return;
    if (_mode == 'draw' ||
        _mode == 'fill' ||
        _mode == 'eyedropper' ||
        _mode == 'cellEdit') {
      return;
    }
    final pad = 16 / (vp.scale <= 0 ? 1 : vp.scale);
    String? target;
    for (final id in _topOrder.reversed) {
      final b = _balloons.where((x) => x.id == id).firstOrNull;
      if (b != null && balloonHoverHit(pagePt, b, pad)) {
        target = 'letter';
        break;
      }
      final t = _texts.where((x) => x.id == id).firstOrNull;
      if (t != null && t.rect.inflate(pad).contains(pagePt)) {
        target = 'text';
        break;
      }
    }
    if (target == null && hitTestCells(pagePt, _parsedCells) != null) {
      target = 'select';
    }
    final String targetMode = target ?? 'select';
    if (_mode != targetMode) setState(() => _mode = targetMode);
  }

  /// Topmost balloon under [pagePt] (tail handle first, then body). Returns
  /// null when the pointer misses every balloon.
  ({BalloonSpec balloon, bool tail})? _hitBalloon(Offset pagePt) {
    for (final b in _balloons.reversed) {
      if (balloonHandleHit(pagePt, b, 22 / vp.scale)) {
        return (balloon: b, tail: true);
      }
    }
    // The tapered tail / thought trail selects the balloon too (dragging it
    // then moves the whole balloon; the anchor dot still re-aims the tail).
    for (final b in _balloons.reversed) {
      if (balloonTailHit(pagePt, b)) return (balloon: b, tail: false);
    }
    for (final b in _balloons.reversed) {
      if (balloonBodyHit(pagePt, b)) return (balloon: b, tail: false);
    }
    return null;
  }

  /// Live balloon drag: moves the tail anchor or the whole balloon body to
  /// follow [pagePt] (offset by the initial grab point). Mutates [_balloons];
  /// the caller setState's and [_persistBalloon] saves on release.
  void _moveBalloonDrag(Offset pagePt) {
    final id = _dragBalloonId;
    if (id == null) return;
    final i = _balloons.indexWhere((b) => b.id == id);
    if (i < 0) return;
    final b = _balloons[i];
    if (_dragBalloonTail) {
      _balloons[i] = b.copyWith(tailX: pagePt.dx - _balloonDragGrab.dx,
          tailY: pagePt.dy - _balloonDragGrab.dy);
    } else {
      final center = pagePt - _balloonDragGrab;
      final nx = center.dx - b.w / 2;
      final ny = center.dy - b.h / 2;
      final dx = nx - b.x;
      final dy = ny - b.y;
      if (dx == 0 && dy == 0) return;
      // Moving the balloon carries its tail along unchanged — the pointer
      // keeps pointing at the speaker. Elongating/aiming the tail is the
      // TAIL handle's job (_dragBalloonTail below), not body drags.
      _balloons[i] = b.copyWith(
          x: nx, y: ny, tailX: b.tailX + dx, tailY: b.tailY + dy);
      // Attached text fields ride along with their balloon.
      for (var j = 0; j < _texts.length; j++) {
        if (_texts[j].parent == b.id) {
          _texts[j] = _texts[j].copyWith(
              x: _texts[j].x + dx, y: _texts[j].y + dy);
        }
      }
    }
  }

  /// Brings a balloon to the front of the top-object z-order (last clicked =
  /// on top) and persists the reorder through the lettering backend.
  Future<void> _bringBalloonToFront(String id) async {
    final i = _balloons.indexWhere((b) => b.id == id);
    if (i < 0 || i == _balloons.length - 1) return;
    final b = _balloons[i];
    setState(() {
      final next = [..._balloons]..removeAt(i);
      _balloons = [...next, b];
      final order = [..._topOrder]..remove(id);
      order.add(id);
      _topOrder = order;
    });
    final pid = _pageId;
    if (pid == null) return;
    try {
      await widget.lettering.moveObject(
          widget.book.id, pid, id, _balloons.length - 1);
    } catch (_) {}
  }

  /// Sets the selected balloon's tail base width (clamped) and persists it.
  Future<void> _setBalloonTailWidth(double v) async {
    final id = _selectedBalloonId;
    if (id == null) return;
    final i = _balloons.indexWhere((b) => b.id == id);
    if (i < 0) return;
    final next = v.clamp(8.0, 240.0);
    setState(() => _balloons[i] = _balloons[i].copyWith(tailWidth: next));
    final pid = _pageId;
    if (pid == null) return;
    try {
      await widget.lettering.updateObject(
          widget.book.id, pid, _balloons[i].toJson());
    } catch (_) {}
  }

  /// Sets the selected balloon's trail-circle count (thought bubbles) and
  /// persists it.
  Future<void> _setBalloonTrail(int delta) async {
    final id = _selectedBalloonId;
    if (id == null) return;
    final i = _balloons.indexWhere((b) => b.id == id);
    if (i < 0) return;
    final next = (_balloons[i].trailCount + delta).clamp(1, 8);
    setState(() => _balloons[i] = _balloons[i].copyWith(trailCount: next));
    final pid = _pageId;
    if (pid == null) return;
    try {
      await widget.lettering.updateObject(
          widget.book.id, pid, _balloons[i].toJson());
    } catch (_) {}
  }

  /// Floating bottom bar for the selected balloon: tunable tail base width.
  Widget _balloonBar(BuildContext context) {
    final sel =
        _balloons.where((b) => b.id == _selectedBalloonId).toList();
    if (sel.isEmpty) return const SizedBox.shrink();
    final b = sel.first;
    final cs = Theme.of(context).colorScheme;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 8,
      child: Center(
        child: Material(
          key: const Key('balloon-bar'),
          elevation: 4,
          borderRadius: BorderRadius.circular(10),
          color: cs.surfaceContainer,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Tooltip(
                    message: 'Tail base width',
                    child: _CompactStepper(
                      leadingIcon: Icons.timeline,
                      valueText: '${b.tailWidth.round()}px',
                      decKey: const Key('balloon-tailwidth-dec'),
                      incKey: const Key('balloon-tailwidth-inc'),
                      decTooltip: 'Narrow the tail base (-2 px)',
                      incTooltip: 'Widen the tail base (+2 px)',
                      onDec: () => _setBalloonTailWidth(b.tailWidth - 2),
                      onInc: () => _setBalloonTailWidth(b.tailWidth + 2),
                    ),
                  ),
                  if (b.type == BalloonType.thought) ...[
                    const SizedBox(width: 8),
                    Tooltip(
                      message: 'Trail circles',
                      child: _CompactStepper(
                        leadingIcon: Icons.bubble_chart,
                        valueText: '${b.trailCount}',
                        decKey: const Key('balloon-trail-dec'),
                        incKey: const Key('balloon-trail-inc'),
                        decTooltip: 'Fewer trail circles (-1)',
                        incTooltip: 'More trail circles (+1)',
                        onDec: b.trailCount > 1
                            ? () => _setBalloonTrail(-1)
                            : null,
                        onInc: b.trailCount < 8
                            ? () => _setBalloonTrail(1)
                            : null,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // -- Text fields (M5 lettering top objects) ------------------------------
  /// Places a text field centered on [p]; when [p] is inside a balloon the
  /// field is attached to it (parent) and rides along when the balloon moves.
  Future<void> _addTextAt(Offset p) async {
    final pid = _pageId;
    if (pid == null) return;
    String? parent;
    for (final b in _balloons.reversed) {
      if (balloonBodyHit(p, b)) {
        parent = b.id;
        break;
      }
    }
    const w = 260.0;
    const h = 90.0;
    final t = TextFieldSpec(
      id: 'text-${DateTime.now().microsecondsSinceEpoch}',
      x: p.dx - w / 2,
      y: p.dy - h / 2,
      w: w,
      h: h,
      parent: parent,
    );
    try {
      await widget.lettering.addObject(widget.book.id, pid, t.toJson());
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _texts = [..._texts, t];
      _topOrder = [..._topOrder, t.id];
      _selectedTextId = t.id;
    });
  }

  /// Brings a text field to the front of the top-object z-order and persists.
  Future<void> _bringTextToFront(String id) async {
    final i = _texts.indexWhere((t) => t.id == id);
    if (i < 0) return;
    final t = _texts[i];
    setState(() {
      final next = [..._texts]..removeAt(i);
      _texts = [...next, t];
      final order = [..._topOrder]..remove(id);
      order.add(id);
      _topOrder = order;
    });
    final pid = _pageId;
    if (pid == null) return;
    try {
      await widget.lettering.moveObject(
          widget.book.id, pid, id, _topOrder.length - 1);
    } catch (_) {}
  }

  Future<void> _persistText(String id) async {
    _cacheCurrentTops();
    final pid = _pageId;
    if (pid == null) return;
    final t = _texts.where((t) => t.id == id).toList();
    if (t.isEmpty) return;
    try {
      await widget.lettering.updateObject(
          widget.book.id, pid, t.first.toJson());
    } catch (_) {}
  }

  /// Live text-field drag: moves the box to follow [pagePt].
  void _moveTextDrag(Offset pagePt) {
    final id = _dragTextId;
    if (id == null) return;
    final i = _texts.indexWhere((t) => t.id == id);
    if (i < 0) return;
    final t = _texts[i];
    final center = pagePt - _textDragGrab;
    _texts[i] =
        t.copyWith(x: center.dx - t.w / 2, y: center.dy - t.h / 2);
  }

  /// Inline content editor for a text field: the field is edited directly on
  /// the canvas (no popup) — a live text field overlays its rect, transformed
  /// through the viewport. Escape cancels, clicking elsewhere commits.
  Future<void> _editTextContent(String id) async {
    final i = _texts.indexWhere((t) => t.id == id);
    if (i < 0) return;
    _inlineEditOriginal = _texts[i].content;
    _inlineEditController.text = _texts[i].content;
    if (!_inlineEditTypeListenerOn) {
      _inlineEditController.addListener(_onInlineTypeChanged);
      _inlineEditTypeListenerOn = true;
    }
    _inlineEditFullNotified = false;
    setState(() => _inlineEditTextId = id);
  }

  /// Live fit-to-content while inline editing: overflowing text shrinks the
  /// field's font on the spot (shrink-only, down to [kTextFieldMinFontSize]);
  /// once even the minimum size overflows, a one-shot popup asks the user to
  /// remove text or enlarge the box.
  void _onInlineTypeChanged() {
    final id = _inlineEditTextId;
    if (id == null) return;
    final i = _texts.indexWhere((t) => t.id == id);
    if (i < 0) return;
    final res = fitTextFieldToContent(
        _texts[i].copyWith(content: _inlineEditController.text));
    if (res.field.fontSize != _texts[i].fontSize) {
      setState(() => _texts[i] = res.field);
    }
    if (res.full && !_inlineEditFullNotified) {
      _inlineEditFullNotified = true;
      _showTextFieldFullPopup();
    }
  }

  /// The "field is full" prompt shown when live fit-to-content bottoms out
  /// at the minimum font size and the content still overflows.
  void _showTextFieldFullPopup() {
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('text-field-full-dialog'),
        title: const Text('Text field full'),
        content: const Text(
            'The text field is full, remove some text or resize the field to be larger'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  /// Commits the inline edit and closes the overlay.
  void _endInlineTextEditing() {
    final id = _inlineEditTextId;
    if (id == null) return;
    _inlineEditTextId = null;
    final i = _texts.indexWhere((t) => t.id == id);
    if (i < 0) return;
    final content = _inlineEditController.text;
    if (_texts[i].content != content) {
      setState(() => _texts[i] = _texts[i].copyWith(content: content));
    }
    _persistText(id);
  }

  /// Escape while inline-editing: revert to the pre-edit content silently.
  void _cancelInlineTextEdit() {
    final id = _inlineEditTextId;
    if (id == null) return;
    _inlineEditTextId = null;
    final original = _inlineEditOriginal;
    final i = _texts.indexWhere((t) => t.id == id);
    if (i >= 0 && original != null && _texts[i].content != original) {
      setState(() => _texts[i] = _texts[i].copyWith(content: original));
    }
  }

  /// The live inline-edit overlay (null when no field is being edited): a
  /// real text field pinned over the editing field's screen rect, styled
  /// like the painted content. Page rotation is not mirrored onto the
  /// overlay (rotation stays 0 in normal editing); zoom/pan are.
  Widget? _inlineEditOverlay() {
    final id = _inlineEditTextId;
    if (id == null) return null;
    final i = _texts.indexWhere((t) => t.id == id);
    if (i < 0) return null;
    final t = _texts[i];
    final tl = vp.pageToScreen(Offset(t.x, t.y));
    final br = vp.pageToScreen(Offset(t.x + t.w, t.y + t.h));
    final s = vp.scale <= 0 ? 1.0 : vp.scale;
    return Positioned(
      left: tl.dx,
      top: tl.dy,
      width: (br.dx - tl.dx).abs(),
      height: (br.dy - tl.dy).abs(),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(
            color: Theme.of(context).colorScheme.primary,
            width: 1.5,
          ),
        ),
        child: TextField(
          key: const Key('inline-text-editor'),
          controller: _inlineEditController,
          focusNode: _inlineEditFocus,
          autofocus: true,
          expands: true,
          minLines: null,
          maxLines: null,
          textAlign: t.flutterAlign,
          textAlignVertical: TextAlignVertical.center,
          style: TextStyle(
            fontFamily: t.fontFamily,
            fontSize: t.fontSize * s,
            color: balloonHexColor(t.colorHex, const Color(0xFF101014)),
            fontWeight: t.bold ? FontWeight.bold : FontWeight.normal,
            height: 1.15,
          ),
          decoration: const InputDecoration(
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            contentPadding: EdgeInsets.zero,
            isDense: true,
          ),
          onSubmitted: (_) => _endInlineTextEditing(),
        ),
      ),
    );
  }

  Future<void> _setTextAlign(TextFieldSpec t, TextFieldAlign a) async {
    final i = _texts.indexWhere((x) => x.id == t.id);
    if (i < 0) return;
    setState(() => _texts[i] = _texts[i].copyWith(align: a));
    await _persistText(t.id);
  }

  Future<void> _setTextSizeStep(TextFieldSpec t, double d) async {
    final i = _texts.indexWhere((x) => x.id == t.id);
    if (i < 0) return;
    final next = (t.fontSize + d).clamp(8.0, 200.0);
    setState(() => _texts[i] = _texts[i].copyWith(fontSize: next));
    await _persistText(t.id);
  }

  Future<void> _setTextFont(TextFieldSpec t, String f) async {
    final i = _texts.indexWhere((x) => x.id == t.id);
    if (i < 0) return;
    setState(() => _texts[i] = _texts[i].copyWith(fontFamily: f));
    await _persistText(t.id);
  }

  Future<void> _setTextColor(TextFieldSpec t) async {
    final c = await showDialog<Color>(
      context: context,
      builder: (context) => _InkPaletteDialog(
          initial: balloonHexColor(t.colorHex, Colors.black)),
    );
    if (c == null || !mounted) return;
    final i = _texts.indexWhere((x) => x.id == t.id);
    if (i < 0) return;
    setState(() => _texts[i] = _texts[i].copyWith(colorHex: colorToHex(c)));
    await _persistText(t.id);
  }

  Future<void> _setTextBorderStep(TextFieldSpec t, double d) async {
    final i = _texts.indexWhere((x) => x.id == t.id);
    if (i < 0) return;
    final next = (t.borderWidth + d).clamp(0.0, 24.0);
    setState(() => _texts[i] = _texts[i].copyWith(borderWidth: next));
    if (next > 0) _textLastBorder = next;
    await _persistText(t.id);
  }

  Future<void> _setTextBorderColor(TextFieldSpec t) async {
    final c = await showDialog<Color>(
      context: context,
      builder: (context) => _InkPaletteDialog(
          initial: balloonHexColor(t.borderHex, Colors.black)),
    );
    if (c == null || !mounted) return;
    final i = _texts.indexWhere((x) => x.id == t.id);
    if (i < 0) return;
    setState(() => _texts[i] = _texts[i].copyWith(borderHex: colorToHex(c)));
    await _persistText(t.id);
  }

  /// Toggles the border off (0) and back to the last visible thickness.
  Future<void> _setTextBorderToggle(TextFieldSpec t) async {
    final i = _texts.indexWhere((x) => x.id == t.id);
    if (i < 0) return;
    final next = t.borderWidth > 0 ? 0.0 : _textLastBorder;
    setState(() => _texts[i] = _texts[i].copyWith(borderWidth: next));
    await _persistText(t.id);
  }

  /// Human-readable font label: some fontconfig entries carry file paths;
  /// collapse those to a basename without extension.
  String _displayFontName(String family) {
    var name = family;
    if (name.contains('/')) name = name.split('/').last;
    final dot = name.lastIndexOf('.');
    if (dot > 0) name = name.substring(0, dot);
    final trimmed = name.trim();
    return trimmed.isEmpty ? family : trimmed;
  }

  /// Floating bottom bar for the selected text field: justification, font
  /// size, font family, color, border, and content editing — the same
  /// horizontal-bar pattern as the cell/stamp/tool bars.
  Widget _textBar(BuildContext context) {
    final sel = _texts.where((t) => t.id == _selectedTextId).toList();
    if (sel.isEmpty) return const SizedBox.shrink();
    final t = sel.first;
    final cs = Theme.of(context).colorScheme;
    Widget iconBtn(IconData icon, String tooltip, Key key,
        VoidCallback? onTap, Color? color) =>
        Tooltip(
          message: tooltip,
          child: InkWell(
            key: key,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(icon, size: 20, color: color),
            ),
          ),
        );
    // Paged font list — see _kFontPageSize doc for why loading them all at
    // once froze the first text box. Bundled faces are ALWAYS on the first
    // page; system fonts page in through "More fonts…". The CURRENT value
    // is always included (DropdownButton asserts otherwise), so a deep
    // selection survives paging and re-opening.
    final families = <String>{
      for (final f in _fonts)
        if (f.bundled) f.family,
      for (final f in _fonts)
        if (!f.bundled && _systemFontSeen(f.family)) f.family,
      t.fontFamily,
    }.toList();
    final systemTotal = _fonts.where((f) => !f.bundled).length;
    final moreCount = (systemTotal - _fontListLimit).clamp(0, 1 << 60);
    return Positioned(
      left: 0,
      right: 0,
      bottom: 8,
      child: Center(
        child: Material(
          key: const Key('text-bar'),
          elevation: 4,
          borderRadius: BorderRadius.circular(10),
          color: cs.surfaceContainer,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  iconBtn(Icons.format_align_left, 'Align left',
                      const Key('text-align-left'),
                      () => _setTextAlign(t, TextFieldAlign.left),
                      t.align == TextFieldAlign.left ? cs.primary : null),
                  iconBtn(Icons.format_align_center, 'Align center',
                      const Key('text-align-center'),
                      () => _setTextAlign(t, TextFieldAlign.center),
                      t.align == TextFieldAlign.center ? cs.primary : null),
                  iconBtn(Icons.format_align_right, 'Align right',
                      const Key('text-align-right'),
                      () => _setTextAlign(t, TextFieldAlign.right),
                      t.align == TextFieldAlign.right ? cs.primary : null),
                  const SizedBox(width: 6),
                  _CompactStepper(
                    leadingIcon: Icons.format_size,
                    valueText: '${t.fontSize.round()}px',
                    decKey: const Key('text-size-dec'),
                    incKey: const Key('text-size-inc'),
                    decTooltip: 'Decrease font size (-2 px)',
                    incTooltip: 'Increase font size (+2 px)',
                    onDec: () => _setTextSizeStep(t, -2),
                    onInc: () => _setTextSizeStep(t, 2),
                  ),
                  const SizedBox(width: 6),
                  _CompactStepper(
                    leadingIcon: Icons.border_style,
                    valueText: t.borderWidth.toStringAsFixed(1),
                    decKey: const Key('text-border-dec'),
                    incKey: const Key('text-border-inc'),
                    decTooltip: 'Decrease border (-0.5 px, 0 = no border)',
                    incTooltip: 'Increase border (+0.5 px)',
                    onDec: () => _setTextBorderStep(t, -0.5),
                    onInc: () => _setTextBorderStep(t, 0.5),
                  ),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: 'Border color',
                    child: InkWell(
                      key: const Key('text-border-color'),
                      onTap: () => _setTextBorderColor(t),
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(
                            color: t.borderWidth > 0
                                ? balloonHexColor(t.borderHex, Colors.black)
                                : Colors.transparent,
                            shape: BoxShape.circle,
                            border: Border.all(color: cs.outline),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Tooltip(
                    message:
                        t.borderWidth > 0 ? 'Hide border' : 'Show border',
                    child: InkWell(
                      key: const Key('text-border-toggle'),
                      onTap: () => _setTextBorderToggle(t),
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Icon(
                          t.borderWidth > 0
                              ? Icons.border_color
                              : Icons.border_clear,
                          size: 20,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: 'Font',
                    child: SizedBox(
                      width: 180,
                      child: DropdownButton<String>(
                        key: const Key('text-font-dropdown'),
                        isDense: true,
                        isExpanded: true,
                        value: families.contains(t.fontFamily)
                            ? t.fontFamily
                            : families.first,
                        items: [
                          for (final f in families)
                            DropdownMenuItem(
                              value: f,
                              // Render each name in its own face so the list
                              // is a visual sample; path-like fontconfig
                              // entries collapse to a readable basename.
                              child: Text(
                                _displayFontName(f),
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontFamily: f),
                              ),
                            ),
                          if (moreCount > 0)
                            DropdownMenuItem(
                              value: _moreFontsValue,
                              // System-face text on purpose: rendering this
                              // in a new family would load one too.
                              child: Text('More fonts (+$moreCount)…'),
                            ),
                        ],
                        onChanged: (v) {
                          if (v == null) return;
                          if (v == _moreFontsValue) {
                            // Reveal the next page of system fonts; the
                            // dropdown closes and reopens longer on demand.
                            setState(() => _fontListLimit += _kFontPageSize);
                            return;
                          }
                          _setTextFont(t, v);
                        },
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: 'Text color',
                    child: InkWell(
                      key: const Key('text-color'),
                      onTap: () => _setTextColor(t),
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(
                            color:
                                balloonHexColor(t.colorHex, Colors.black),
                            shape: BoxShape.circle,
                            border: Border.all(color: cs.outline),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  iconBtn(Icons.edit_note, 'Edit text',
                      const Key('text-edit'), () => _editTextContent(t.id),
                      null),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Style dialog for a top object (balloon / text field): border thickness &
  /// color, on-top and gutter toggles — persisted into the object JSON.
  Future<void> _openTopStyle(String kind, String id) async {
    final bl = _balloons.where((b) => b.id == id).toList();
    final tl = _texts.where((t) => t.id == id).toList();
    final bw = kind == 'balloon'
        ? (bl.isEmpty ? 4.0 : bl.first.borderWidth)
        : (tl.isEmpty ? 2.0 : tl.first.borderWidth);
    final bcHex = kind == 'balloon'
        ? (bl.isEmpty ? '#101014' : bl.first.borderHex)
        : (tl.isEmpty ? '#101014' : tl.first.borderHex);
    final bc = balloonHexColor(bcHex, _borderColor);
    final onTop = kind == 'balloon'
        ? (bl.isEmpty ? true : bl.first.onTop)
        : (tl.isEmpty ? true : tl.first.onTop);
    final gut = kind == 'text' && tl.isNotEmpty && tl.first.gutterEnabled;
    final gw = kind == 'text' && tl.isNotEmpty ? tl.first.gutterWidth : 0.0;
    final res = await showDialog<_TopStyleResult>(
      context: context,
      builder: (context) => _TopStyleDialog(
        title: kind == 'balloon' ? 'Balloon style' : 'Text style',
        showGutter: kind == 'text',
        borderWidth: bw,
        borderColor: bc,
        onTop: onTop,
        gutterEnabled: gut,
        gutterWidth: gw,
      ),
    );
    if (res == null || !mounted) return;
    final pid = _pageId;
    if (kind == 'balloon') {
      final i = _balloons.indexWhere((b) => b.id == id);
      if (i < 0) return;
      setState(() => _balloons[i] = _balloons[i].copyWith(
          borderWidth: res.borderWidth,
          borderHex: colorToHex(res.borderColor),
          onTop: res.onTop));
      if (pid != null) {
        try {
          await widget.lettering.updateObject(
              widget.book.id, pid, _balloons[i].toJson());
        } catch (_) {}
      }
    } else {
      final i = _texts.indexWhere((t) => t.id == id);
      if (i < 0) return;
      setState(() => _texts[i] = _texts[i].copyWith(
          borderWidth: res.borderWidth,
          borderHex: colorToHex(res.borderColor),
          onTop: res.onTop,
          gutterEnabled: res.gutterEnabled,
          gutterWidth: res.gutterWidth));
      if (pid != null) {
        try {
          await widget.lettering.updateObject(
              widget.book.id, pid, _texts[i].toJson());
        } catch (_) {}
      }
    }
  }

  /// Deletes a balloon / text field top object and drops it from z-order.
  Future<void> _deleteTopObject(String kind, String id) async {
    final pid = _pageId;
    if (pid == null) return;
    // Deleting a balloon deletes its child lettering too (one undo step
    // restores both — the delete-op snapshot covers every object).
    final childIds = kind == 'balloon'
        ? _texts.where((t) => t.parent == id).map((t) => t.id).toList()
        : <String>[];
    await _pushDeleteUndo(pid);
    try {
      await widget.lettering.deleteObject(widget.book.id, pid, id);
      for (final cid in childIds) {
        try {
          await widget.lettering.deleteObject(widget.book.id, pid, cid);
        } catch (_) {}
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      if (kind == 'balloon') {
        _balloons = _balloons.where((b) => b.id != id).toList();
        if (_selectedBalloonId == id) _selectedBalloonId = null;
        _texts = _texts.where((t) => t.parent != id).toList();
      } else {
        _texts = _texts.where((t) => t.id != id).toList();
        if (_selectedTextId == id) _selectedTextId = null;
      }
      _topOrder =
          _topOrder.where((i) => i != id && !childIds.contains(i)).toList();
    });
    _cacheCurrentTops();
  }

  /// Select tool as general object interactor: grab a cell gizmo handle, a
  /// balloon (tail/body), a text field (corner/body), or click-select a cell
  /// and start the matching drag. Returns true when an object took the
  /// gesture (so select mode must not draw a selection box).
  /// §6.39 lightweight "is there an object here" probe for the double-tap
  /// empty-space rule; ignores selection state.
  Duration? _promoTs;
  Offset? _promoPos;

  /// True when this press COMPLETED a staged-balloon promotion (consume it).
  /// Records candidate presses on a staged balloon even while its child text
  /// field is being edited, so the second double press promotes the balloon
  /// instead of dying in the inline-edit guard (§6.39 two-stage contract).
  bool _handleStagedPromotionPress(PointerDownEvent e) {
    final stagedId = _dblBalloonStagedId;
    if (stagedId == null || !_isDrawKind(e.kind)) return false;
    final p = vp.screenToPage(e.localPosition);
    final hit = _hitBalloon(p);
    if (hit == null || hit.balloon.id != stagedId) {
      _promoTs = null;
      _promoPos = null;
      return false;
    }
    final last = _promoTs;
    final pos = _promoPos;
    if (last != null &&
        pos != null &&
        e.timeStamp - last <= _dblPress.window &&
        (e.localPosition - pos).distance <= 40) {
      _promoTs = null;
      _promoPos = null;
      _dblPress.consume();
      if (_inlineEditTextId != null) _endInlineTextEditing();
      final i = _balloons.indexWhere((b) => b.id == stagedId);
      if (i < 0) {
        _dblBalloonStagedId = null;
        return false;
      }
      _bringBalloonToFront(stagedId);
      setState(() {
        _autoToolArmed = true;
        _selectedBalloonId = stagedId;
        _selectedTextId = null;
        _selectedCellId = null;
        _mode = 'letter';
      });
      _dblBalloonStagedId = null;
      return true;
    }
    _promoTs = e.timeStamp;
    _promoPos = e.localPosition;
    return false;
  }

  bool _objectUnderPointer(Offset p) {
    if (_hitBalloon(p) != null) return true;
    for (final t in _texts.reversed) {
      if (textFieldBodyHit(p, t)) return true;
    }
    return hitTestCells(p, _parsedCells) != null;
  }

  /// §6.39 req 2–3: double-press activation mirrors the sidebar row's
  /// "go edit this" end state (active row + floating bar + object tool).
  /// Balloons activate in two stages: first their child text field, then the
  /// balloon itself on the next double press. Returns false when nothing is
  /// under [p], or that exact object is already active — so the press falls
  /// through to normal direct manipulation (drag/resize/open editor).
  bool _activateObjectAt(Offset p) {
    final bh = _hitBalloon(p);
    if (bh != null) {
      final b = bh.balloon;
      // "Active" means the balloon's OWN tool mode. A residual selection
      // (fresh placement leaves the new balloon selected, and other modes
      // show stale ids) must NOT block double-press staging — live report:
      // D2 on such a balloon did nothing.
      // Only the balloon's OWN tool mode counts as active. The old
      // `select`-mode early-return contradicted the comment above and ate
      // the FIRST double press of the live-report flow (place → Select →
      // D2 ×2); every path below still consumes the press, so no stray
      // selection box can leak.
      if (_selectedBalloonId == b.id && _mode == 'letter') return false;
      TextFieldSpec? child;
      for (final t in _texts.reversed) {
        if (t.parent == b.id) {
          child = t;
          break;
        }
      }
      if (child != null &&
          _selectedTextId != child.id &&
          _dblBalloonStagedId != b.id) {
        _bringTextToFront(child.id);
        setState(() {
          _autoToolArmed = true;
          _selectedTextId = child!.id;
          _selectedBalloonId = null;
          _selectedCellId = null;
          _mode = 'text';
        });
        _dblBalloonStagedId = b.id;
        return true;
      }
      _bringBalloonToFront(b.id);
      setState(() {
        _autoToolArmed = true;
        _selectedBalloonId = b.id;
        _selectedTextId = null;
        _selectedCellId = null;
        _mode = 'letter';
      });
      _dblBalloonStagedId = null;
      return true;
    }
    for (final t in _texts.reversed) {
      if (!textFieldBodyHit(p, t)) continue;
      if (t.id == _selectedTextId) {
        if (_mode == 'text') return false; // truly active
        if (_mode == 'select') return true;
      }
      _bringTextToFront(t.id);
      setState(() {
        _autoToolArmed = true;
        _selectedTextId = t.id;
        _selectedBalloonId = null;
        _selectedCellId = null;
        _mode = 'text';
      });
      _dblBalloonStagedId = null;
      return true;
    }
    final hitCell = hitTestCells(p, _parsedCells);
    if (hitCell != null) {
      if (hitCell.id == _selectedCellId && _mode == 'cellEdit') {
        return false;
      }
      // Re-double-pressing the active cell under the Select tool consumes
      // the press (stays active) instead of drawing a stray box.
      if (hitCell.id == _selectedCellId && _mode == 'select') return true;
      setState(() {
        _autoToolArmed = true;
        _selectedCellId = hitCell.id;
        _hoveredCellId = hitCell.id;
        _selectedBalloonId = null;
        _selectedTextId = null;
        _mode = 'cellEdit';
        _vertexEdit = false;
        _liveBorderWidth = null;
      });
      _dblBalloonStagedId = null;
      return true;
    }
    return false;
  }

  /// The first tap of a double press may have committed a dot or flood
  /// (draw/fill modes). Remove it ONLY when the stroke history proves the
  /// top entry is ours — depth unchanged since the tap was recorded — so an
  /// older stroke is never popped (and never the object-undo stack).
  Future<void> _clearAttributedTapMark() async {
    final s = _surface;
    final base = _dblTapMarkBaseline;
    _dblTapMarkBaseline = null;
    if (s == null || base == null) return;
    try {
      // The tap's entry lands when the stroke CLOSES, which is queued —
      // give it a few short beats, but never touch the stack if anything
      // else touched it (depth other than base or base+1).
      for (var i = 0; i < 6; i++) {
        final h = await widget.backend.history(s);
        final journalAllows =
            _undoJournal.isEmpty ||
            (_undoJournal.last.kind == JournalKind.raster &&
                _undoJournal.last.pageId == _pageId);
        if (h.undo == base + 1 && journalAllows) {
          if (_undoJournal.isNotEmpty) _undoJournal.removeLast();
          final dirty = await widget.backend.undo(s);
          if (dirty.isNotEmpty) await _applyInk(dirty, tileSize);
          _scheduleThumbRefresh();
          break;
        }
        if (h.undo != base) break;
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      await _refreshHistory();
    } catch (_) {
      // Fake backends may not implement undo.
    }
  }

  /// §6.39 req 4: double tap on drawable empty space returns to the Select
  /// tool without leaving a mark (attributed first-tap cleanup above).
  Future<void> _returnToSelectAfterDoubleTap() async {
    if (_mode == 'draw' || _mode == 'fill') {
      await _clearAttributedTapMark();
    } else {
      _dblTapMarkBaseline = null;
    }
    if (!mounted) return;
    setState(() {
      _dblBalloonStagedId = null;
      _mode = 'select';
    });
  }

  bool _grabSelectObject(PointerDownEvent e, Offset p) {
    final selCell = _parsedCellById(_selectedCellId);
    if (selCell != null) {
      final gh = hitTestCellGizmo(
        selCell,
        vp,
        e.localPosition,
        allowTransformBox: true,
      );
      // §6.39: the gizmo's interior MOVE handle must NOT swallow a drag
      // while the Select tool is active — inside the selection box always
      // boxes; only corner/rotate handles take the press.
      if (gh != null && gh.kind != CellHandleKind.move) {
        final bounds = selCell.bounds();
        setState(() {
          _activeCellHandle = gh;
          _dragStartCell = selCell;
          _dragStartBounds = bounds;
          _dragStartPage = p;
          _dragStartAngle = math.atan2(
            p.dy - bounds.center.dy,
            p.dx - bounds.center.dx,
          );
          _dragStartCellsJson = List<String>.of(_cellJson);
          _dragLatestShape = null;
        });
        return true;
      }
    }
    // The selected balloon's corner resize handles take precedence over its
    // body (same contract as text fields): without this, a click on a handle
    // falls through to whatever cell is underneath.
    final selBalloons =
        _balloons.where((b) => b.id == _selectedBalloonId).toList();
    if (selBalloons.isNotEmpty) {
      final corner = balloonCornerHit(p, selBalloons.first, 14 / vp.scale);
      if (corner != null) {
        setState(() {
          _dragBalloonId = selBalloons.first.id;
          _dragBalloonCorner = corner;
          _balloonResizeFixed =
              balloonCornerHandles(selBalloons.first)[(corner + 2) % 4];
        });
        return true;
      }
    }
    // §6.39: object BODIES are never grabbed while the Select tool is
    // active — a body drag always draws a selection box, even over a
    // previously-selected cell/balloon/text. Moving an object happens in its
    // own tool mode (double-press activation or the sidebar row switch to
    // it); only the corner handles above work here.
    final tsel = _texts.where((t) => t.id == _selectedTextId).toList();
    if (tsel.isNotEmpty) {
      final corner = textFieldCornerHit(p, tsel.first, 14 / vp.scale);
      if (corner != null) {
        setState(() {
          _dragTextId = tsel.first.id;
          _dragTextCorner = corner;
          _textResizeFixed =
              textFieldCornerHandles(tsel.first)[(corner + 2) % 4];
        });
        return true;
      }
    }
    // (§6.39: text-body and cell-body grab blocks removed — see note above.)
    return false;
  }

  Future<void> _addCell() async {
    final pid = _pageId;
    if (pid == null) return;
    final choice = await showDialog<AddCellChoice>(
      context: context,
      builder: (_) => const AddCellDialog(),
    );
    if (choice == null || !mounted) return;
    if (choice.kind == AddCellShapeKind.custom) {
      setState(() {
        _polyMode = true;
        _polyPts.clear();
        _polyNearStart = false;
        _freehandMode = false;
        _freehandPts.clear();
        _freehandDrawing = false;
        _freehandNearStart = false;
      });
      return;
    }
    if (choice.kind == AddCellShapeKind.freehand) {
      setState(() {
        _freehandMode = true;
        _freehandPts.clear();
        _freehandDrawing = false;
        _freehandNearStart = false;
        _polyMode = false;
        _polyPts.clear();
        _polyNearStart = false;
      });
      return;
    }
    final (kind, pts) = buildPresetCellShape(
      choice,
      pageW: pageW,
      pageH: pageH,
      existingCount: _cellJson.length,
    );
    final created = await widget.library.addShape(
      widget.book.id,
      pid,
      kind,
      pts,
    );
    await _refreshCells();
    if (!mounted) return;
    if (created != null) {
      setState(() {
        _selectedCellId = created;
        _mode = 'cellEdit';
        _vertexEdit = false;
        _liveBorderWidth = null;
      });
    }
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
        _polyNearStart = false;
      });

  Future<void> _finishPolygon() async {
    final pid = _pageId;
    if (pid == null || _polyPts.length < 3) return;
    final pts = <double>[
      for (final p in _polyPts) ...[p.dx, p.dy],
    ];
    final created =
        await widget.library.addShape(widget.book.id, pid, 'polygon', pts);
    setState(() {
      _polyMode = false;
      _polyPts.clear();
      _polyNearStart = false;
    });
    await _refreshCells();
    if (!mounted || created == null) return;
    setState(() {
      _selectedCellId = created;
      _mode = 'cellEdit';
      _vertexEdit = false;
      _liveBorderWidth = null;
    });
  }

  void _cancelFreehand() => setState(() {
        _freehandMode = false;
        _freehandPts.clear();
        _freehandDrawing = false;
        _freehandNearStart = false;
      });

  Future<void> _finishFreehand() async {
    final pid = _pageId;
    if (pid == null || _freehandPts.length < 3) return;
    final simplified = simplifyFreehandPath(_freehandPts);
    if (simplified.length < 3) return;
    final pts = <double>[
      for (final p in simplified) ...[p.dx, p.dy],
    ];
    final created =
        await widget.library.addShape(widget.book.id, pid, 'freehand', pts);
    setState(() {
      _freehandMode = false;
      _freehandPts.clear();
      _freehandDrawing = false;
      _freehandNearStart = false;
    });
    await _refreshCells();
    if (!mounted || created == null) return;
    setState(() {
      _selectedCellId = created;
      _mode = 'cellEdit';
      _vertexEdit = false;
      _liveBorderWidth = null;
    });
  }

  Future<void> _flipSelectedCell({required bool horizontal}) async {
    final pid = _pageId;
    final sel = _parsedCellById(_selectedCellId);
    if (pid == null || sel == null) return;
    final (kind, pts) = flipCellShape(sel, horizontal: horizontal);
    await widget.library.updateShape(widget.book.id, pid, sel.id, kind, pts);
    await _refreshCells();
  }

  Future<void> _applyInlineCellStyle(
    ParsedCell cell, {
    double? borderWidth,
    bool keepBorderWidth = true,
    String? borderColorHex,
    bool keepBorderColor = true,
    bool? gutterEnabled,
    double? gutterWidth,
    bool keepGutterWidth = true,
    bool? onTop,
  }) async {
    final pid = _pageId;
    if (pid == null) return;
    await widget.library.setCellStyle(
      widget.book.id,
      pid,
      cell.id,
      borderWidth: keepBorderWidth ? cell.borderWidth : borderWidth,
      borderColor: keepBorderColor ? cell.borderColorHex : borderColorHex,
      gutterEnabled: gutterEnabled ?? cell.gutterEnabled,
      gutterWidth: keepGutterWidth ? cell.gutterWidth : gutterWidth,
      onTop: onTop ?? cell.onTop,
    );
    await _refreshCells();
  }

  Future<void> _pickInlineCellBorderColor(ParsedCell cell) async {
    final current = cell.borderColorHex != null
        ? parseHexColor(cell.borderColorHex, fallback: _borderColor)
        : _borderColor;
    final picked = await showDialog<Color>(
      context: context,
      builder: (_) => _InkPaletteDialog(initial: current),
    );
    if (picked == null || !mounted) return;
    await _applyInlineCellStyle(
      cell,
      keepBorderColor: false,
      borderColorHex: colorToHex(picked),
    );
  }

  /// Apply a live preview list of cell JSON strings directly to the canvas
  /// overlay (without disk I/O) so neighbor cells dynamically reform as the
  /// user drags a cell or its handles.
  Future<void> _applyLivePreviewJson(List<String> previewJson) async {
    final renders = await _styledBordersFor(previewJson);
    if (!mounted || _activeCellHandle == null) return;
    final borders = [for (final r in renders) ...r.polygons];
    setState(() {
      _cellJson = previewJson;
      _parsedCells = _parseAllCells(previewJson);
      _cellRenders = renders;
      _cellBorders = borders;
    });
  }

  /// Local fallback updater when native Rust preview is absent (e.g., tests).
  List<String> _replaceCellShapeInJson(
    List<String> snapshot,
    String id,
    String kind,
    List<double> points,
  ) {
    return [
      for (final raw in snapshot)
        if (_cellId(raw) == id)
          (() {
            try {
              final map = jsonDecode(raw) as Map<String, dynamic>;
              map['shape'] = {'kind': kind, 'points': points};
              return jsonEncode(map);
            } catch (_) {
              return raw;
            }
          })()
        else
          raw,
    ];
  }

  void _scheduleLiveReformPreview(
    String cellId,
    String kind,
    List<double> points,
  ) {
    _dragLatestShape = (kind, points);
    if (_previewInFlight) {
      _previewQueuedShape = (kind, points);
      return;
    }
    _runLiveReformPreview(cellId, kind, points);
  }

  Future<void> _runLiveReformPreview(
    String cellId,
    String kind,
    List<double> points,
  ) async {
    final snapshot = _dragStartCellsJson;
    if (snapshot == null) return;
    _previewInFlight = true;
    try {
      List<String> nextJson;
      try {
        nextJson = await widget.library.previewReform(
          snapshot,
          cellId,
          kind,
          points,
          _setupGutter,
        );
      } catch (_) {
        nextJson = _replaceCellShapeInJson(snapshot, cellId, kind, points);
      }
      if (nextJson.isEmpty) {
        nextJson = _replaceCellShapeInJson(snapshot, cellId, kind, points);
      }
      await _applyLivePreviewJson(nextJson);
    } finally {
      _previewInFlight = false;
      final queued = _previewQueuedShape;
      _previewQueuedShape = null;
      if (queued != null && _activeCellHandle != null) {
        _runLiveReformPreview(cellId, queued.$1, queued.$2);
      }
    }
  }

  void _updateCellTransformDrag(Offset pagePt) {
    final hit = _activeCellHandle;
    final start = _dragStartCell;
    final startBounds = _dragStartBounds;
    final startPage = _dragStartPage;
    if (hit == null || start == null || startBounds == null || startPage == null) {
      return;
    }
    final (String kind, List<double> pts) = switch (hit.kind) {
      CellHandleKind.move => translateCellShape(start, pagePt - startPage),
      CellHandleKind.vertex =>
        moveCellVertex(start, hit.vertexIndex ?? 0, pagePt),
      CellHandleKind.rotate => rotateCellShape(
          start,
          startBounds.center,
          math.atan2(
                pagePt.dy - startBounds.center.dy,
                pagePt.dx - startBounds.center.dx,
              ) -
              _dragStartAngle,
        ),
      _ => resizeCellShape(start, startBounds, hit.kind, pagePt),
    };
    _scheduleLiveReformPreview(start.id, kind, pts);
  }

  Future<void> _commitCellTransformDrag() async {
    final pid = _pageId;
    final hit = _activeCellHandle;
    final start = _dragStartCell;
    final startPage = _dragStartPage;
    final latest = _dragLatestShape;
    final lastPt = _lastCursorPage;
    setState(() {
      _activeCellHandle = null;
      _dragStartCell = null;
      _dragStartBounds = null;
      _dragStartPage = null;
      _dragStartCellsJson = null;
      _dragLatestShape = null;
      _previewQueuedShape = null;
    });
    if (pid == null || hit == null || start == null || latest == null) return;
    // A zero-travel click to select a cell must not rewrite its baseShape.
    if (hit.kind == CellHandleKind.move &&
        startPage != null &&
        lastPt != null &&
        (lastPt - startPage).distance < 2.0) {
      return;
    }
    if (hit.kind == CellHandleKind.vertex &&
        hit.vertexIndex != null &&
        lastPt != null &&
        start.allowsVertexEdit) {
      await widget.library.moveVertex(
        widget.book.id,
        pid,
        start.id,
        hit.vertexIndex!,
        lastPt.dx,
        lastPt.dy,
      );
    } else {
      await widget.library.updateShape(
        widget.book.id,
        pid,
        start.id,
        latest.$1,
        latest.$2,
      );
    }
    await _refreshCells();
  }

  Future<void> _cancelCellTransformDrag() async {
    final snapshot = _dragStartCellsJson;
    setState(() {
      _activeCellHandle = null;
      _dragStartCell = null;
      _dragStartBounds = null;
      _dragStartPage = null;
      _dragStartCellsJson = null;
      _dragLatestShape = null;
      _previewQueuedShape = null;
    });
    if (snapshot != null) {
      final renders = await _styledBordersFor(snapshot);
      if (!mounted) return;
      final borders = [for (final r in renders) ...r.polygons];
      setState(() {
        _cellJson = snapshot;
        _parsedCells = _parseAllCells(snapshot);
        _cellRenders = renders;
        _cellBorders = borders;
      });
    }
  }

  /// Page-space vertices of the selected cell (for the drag-edit overlay).
  /// Rect cells expand to all 4 corners `[TL, TR, BR, BL]`. Freehand and
  /// ellipse cells do not expose individual vertex handles.
  List<Offset>? get _selectedVertices {
    final cell = _parsedCellById(_selectedCellId);
    if (cell == null) return null;
    return cell.editableVertices();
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

  /// Nearest vertex handle to a screen point, within 18px, or null.
  int? _nearestVertex(Offset local) {
    final pts = _selectedVertices;
    if (!_vertexEdit || pts == null) return null;
    int best = -1;
    var bestD = 18.0;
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
    await _pushDeleteUndo(pid);
    await widget.library.deleteCell(widget.book.id, pid, id);
    await _refreshCells();
  }

  void _feedSample(PointerEvent e) {
    final c = _ctrl;
    if (c == null) return;
    final now = _clock.elapsedMicroseconds / 1000.0;
    final page = vp.screenToPage(e.localPosition);
    // BUG-R3-04: real platform samples (pressure/tilt/kind/buttons) with the
    // 0.5 sentinel for mouse/finger / pressure-less devices, mirroring
    // StylusLabPage.
    final mouseLike = e.kind == PointerDeviceKind.mouse ||
        e.kind == PointerDeviceKind.touch ||
        e.pressure == 0.0;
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
    _feedQ = _feedQ
        .then((_) => c.feed([sample]))
        .catchError((Object e) => debugPrint('stroke feed failed: $e'));
  }

  /// Records pointer-downs for the two-finger rotate gesture (at most two
  /// anchors are tracked; extra fingers join the pinch only).
  void _rotatePointerDown(PointerDownEvent e) {
    if (_rotAnchorStart.length >= 2) return;
    _rotAnchorStart[e.pointer] = e.position;
    _rotPrev[e.pointer] = e.position;
    _rotPrevLocal[e.pointer] = e.localPosition;
  }

  /// RETIRED (user request 2026-12-18): two-finger pinch gestures no longer
  /// rotate the page — rotation moved to the dedicated Rotate tool (drag),
  /// zoom stays purely zoom. Per-pointer bookkeeping is kept so the
  /// pointer-up cleanup stays consistent.
  void _rotatePointerMove(PointerMoveEvent e) {
    final id = e.pointer;
    if (!_rotAnchorStart.containsKey(id)) return;
    _rotPrev[id] = e.position;
    _rotPrevLocal[id] = e.localPosition;
  }

  // UX-TOUCH-01: pen AND finger draw (tablet parity). Navigation moved to
  // explicit techniques: pan tool, pivot-arc two-finger pan (secondary
  // finger/stylus while the pivot finger holds still — unless the pan tool
  // is set exclusive), pinch zoom (always on, rotation deliberately removed),
  // middle-mouse drag and wheel. See DESIGN §6.44.
  bool _isDrawKind(PointerDeviceKind k) =>
      k == PointerDeviceKind.stylus ||
      k == PointerDeviceKind.mouse ||
      k == PointerDeviceKind.invertedStylus ||
      k == PointerDeviceKind.touch;

  bool _isStylusKind(PointerDeviceKind k) =>
      k == PointerDeviceKind.stylus || k == PointerDeviceKind.invertedStylus;

  // Palm rejection (merged from PR#10 lineage): while a stylus is in contact,
  // touch pointers never ink or interfere with the active stroke.
  bool get _hasActiveStylus => _activePointers.values.any(_isStylusKind);

  ToolConfigDto _config({String? toolId}) => ToolConfigDto(
        colorR: (_color.r * 255).round(),
        colorG: (_color.g * 255).round(),
        colorB: (_color.b * 255).round(),
        size: (toolId ?? _toolId) == 'core.stamp' ? _stampSize : _size,
      );

  StampStrokeOptions? _activeStampOptions(String tool) {
    if (tool != 'core.stamp') return null;
    final st = _activeStamp;
    if (st == null || st.png.isEmpty) return null;
    final tint = _stampTintColor;
    final int? tintRgb = tint == null
        ? null
        : (((tint.r * 255).round() & 0xFF) << 16) |
            (((tint.g * 255).round() & 0xFF) << 8) |
            ((tint.b * 255).round() & 0xFF);
    return StampStrokeOptions(
      png: st.png,
      flipH: _stampFlipH,
      flipV: _stampFlipV,
      rotateDeg: _stampRotateDeg,
      tintRgb: tintRgb,
      opacity: _stampOpacity,
    );
  }

  Widget _workspaceRow(BuildContext context) {
    return Row(
      children: [
        if (_sidebarExpanded && !_toolbarAutoHide) _pageList(),
        SidebarCollapseRail(
          expanded: _sidebarExpanded,
          onToggle: () => setState(() => _sidebarExpanded = !_sidebarExpanded),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final vw = constraints.maxWidth;
              final vh = constraints.maxHeight;
              // Pan clamp bounds: the page can never be panned out of
              // this pane.
              vp.setBounds(vw, vh, pageW, pageH);
              if (vw > 120 && vh > 120) {
                if (!_fitted ||
                    (!_userTransformed && (vw != _lastVw || vh != _lastVh))) {
                  vp.fit(pageW, pageH, vw, vh, notify: false);
                  _fitted = true;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) vp.notify();
                  });
                }
                _lastVw = vw;
                _lastVh = vh;
              }
              return Listener(
                onPointerDown: _handleStagedPromotionPress,
                child: ClipRect(
                child: MouseRegion(
                  cursor: SystemMouseCursors.none,
                  onHover: (e) {
                    _hoverPos.value = e.localPosition;
                    final pagePt = vp.screenToPage(e.localPosition);
                    _lastCursorPage = pagePt;
                    if (_polyMode && _polyPts.length >= 3) {
                      final near = (vp.pageToScreen(_polyPts.first) -
                                  e.localPosition)
                              .distance <=
                          18.0;
                      if (near != _polyNearStart) {
                        setState(() => _polyNearStart = near);
                      }
                    } else if (_freehandMode && _freehandPts.length >= 4) {
                      final near = (vp.pageToScreen(_freehandPts.first) -
                                  e.localPosition)
                              .distance <=
                          20.0;
                      if (near != _freehandNearStart) {
                        setState(() => _freehandNearStart = near);
                      }
                    } else if (_mode == 'cellEdit' &&
                        _activeCellHandle == null) {
                      final hit = hitTestCells(pagePt, _parsedCells);
                      if (hit?.id != _hoveredCellId) {
                        setState(() => _hoveredCellId = hit?.id);
                      }
                    }
                  },
                  onExit: (_) {
                    _hoverPos.value = null;
                    if (_hoveredCellId != null ||
                        _polyNearStart ||
                        _freehandNearStart) {
                      setState(() {
                        _hoveredCellId = null;
                        _polyNearStart = false;
                        _freehandNearStart = false;
                      });
                    }
                  },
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
                          _activePointers[e.pointer] = e.kind;
                          _rotatePointerDown(e);
                          // UX-TOUCH-01 viewport bookkeeping (see fields).
                          _vpPtr[e.pointer] = e.localPosition;
                          _vpDown[e.pointer] = e.localPosition;
                          _vpKind[e.pointer] = e.kind;
                          if (_vpPtr.length == 2 &&
                              !_trackpadPanZoom &&
                              _mode != 'cellEdit' &&
                              _mode != 'rotate') {
                            final both = _vpPtr.values.toList();
                            _arcPan = true;
                            _pairDist = (both[0] - both[1]).distance;
                            _pairMid = (both[0] + both[1]) / 2;
                          }
                          if (_arcPan) return;
                          if (_mode == 'pan') {
                            // Pan tool: one drag moves the page, never strokes.
                            _userTransformed = true;
                            _panDrag = true;
                            _panLast = e.position;
                            return;
                          }
                          // The first click while inline-editing only commits
                          // the edit; it does not also act on the canvas.
                          if (_inlineEditTextId != null) {
                            final pp = vp.screenToPage(e.localPosition);
                            final ed = _texts
                                .where((t) => t.id == _inlineEditTextId)
                                .firstOrNull;
                            // Clicks inside the editing field keep the edit
                            // open (caret placement); anywhere else commits.
                            if (ed == null || !ed.rect.contains(pp)) {
                              _endInlineTextEditing();
                              return;
                            }
                          }
                          _kind = e.kind;
                          _lastCursorPage = vp.screenToPage(e.localPosition);
                          // §6.39 tap bookkeeping: arm on down, resolve on
                          // up; a second simultaneous pointer invalidates.
                          _dblPress.noteDown(e.pointer, e.localPosition,
                              e.timeStamp,
                              drawable: _isDrawKind(e.kind));
                          // §6.39 mark-attribution baseline BEFORE this press
                          // may leave a dot/flood. Only for the FIRST press
                          // of a candidate (a live double's armedTap proves
                          // this is press #2 — capturing here would clobber
                          // the baseline the cleanup still needs).
                          if (!_dblPress.armedTap &&
                              _isDrawKind(e.kind) &&
                              (_mode == 'draw' || _mode == 'fill')) {
                            final s = _surface;
                            _dblTapMarkBaseline = null;
                            if (s != null) {
                              unawaited(() async {
                                try {
                                  final h = await widget.backend.history(s);
                                  if (_surface == s) {
                                    _dblTapMarkBaseline = h.undo;
                                  }
                                } catch (_) {}
                              }());
                            }
                          }
                          // Autohide toolbar dismissal: initial touch on the
                          // drawing area hides the overlay without marking.
                          if (_toolbarAutoHide &&
                              (_toolbarOverlayOpen || _sidebarOverlayOpen)) {
                            setState(() {
                              _toolbarOverlayOpen = false;
                              _sidebarOverlayOpen = false;
                            });
                            _swallowGestureAfterAutoHide = true;
                            return;
                          }
                          // §6.39 object activation runs BEFORE every mode
                          // branch (a live report: the cellEdit designer and
                          // text branches used to swallow doubles first).
                          // A DOUBLE press activates cell/balloon/text
                          // (balloons two-stage via explicit staging);
                          // single presses below only ever box-select. With
                          // any other tool, a double tap on empty canvas
                          // leaves no mark and returns to Select — and when
                          // the double lands ON an object, a dot/stamp left
                          // by the first tap is removed attribution-gated.
                          if (_isDrawKind(e.kind) &&
                              _dblPress.isDoublePress(
                                  e.timeStamp, e.localPosition)) {
                            final dp = vp.screenToPage(e.localPosition);
                            // Read the tool mode BEFORE activation:
                            // _activateObjectAt setState-rewrites it
                            // (draw → cellEdit/letter/text), so testing it
                            // afterwards made every object-activating double
                            // press take the else-branch and DROP the mark
                            // baseline — the first tap's dot stayed on the
                            // page (live report: pen/stamp double-click
                            // leaves a mark, esp. over cells).
                            final wasDrawMode =
                                _mode == 'draw' || _mode == 'fill';
                            final activated = _activateObjectAt(dp);
                            _dblPress.consume();
                            if (activated) {
                              if (wasDrawMode) {
                                unawaited(_clearAttributedTapMark());
                              } else {
                                _dblTapMarkBaseline = null;
                              }
                              return;
                            }
                            if (_mode != 'select' &&
                                !_objectUnderPointer(dp)) {
                              unawaited(_returnToSelectAfterDoubleTap());
                              return;
                            }
                          }
                          if (_mode == 'rotate') {
                            if (_selectedBalloonId != null ||
                                _selectedTextId != null ||
                                _selectedCellId != null) {
                              // Object rotation pending format support —
                              // deliberately inert, see fields above.
                              return;
                            }
                            final c = vp.pageToScreen(
                                Offset(pageW / 2, pageH / 2));
                            final st = e.localPosition - c;
                            if (st.distance < 12) return;
                            _rotToolDragging = true;
                            _rotToolStartAngle = math.atan2(st.dy, st.dx);
                            _rotToolStartRot = vp.rotation;
                            return;
                          }
                          if (e.buttons == kMiddleMouseButton) {
                            // Desktop parity: middle-drag pans in any mode,
                            // never strokes.
                            _userTransformed = true;
                            _panDrag = true;
                            _panLast = e.position;
                            return;
                          }
                          if (_polyMode) {
                            // Clicking the starting free-end handle closes and
                            // finishes the custom polygon cell.
                            if (_polyPts.length >= 3 &&
                                (vp.pageToScreen(_polyPts.first) -
                                            e.localPosition)
                                        .distance <=
                                    18.0) {
                              _finishPolygon();
                              return;
                            }
                            if (_polyPts.isNotEmpty &&
                                (vp.pageToScreen(_polyPts.last) -
                                            e.localPosition)
                                        .distance <
                                    8.0) {
                              return;
                            }
                            _polyPts.add(vp.screenToPage(e.localPosition));
                            setState(() {});
                            return;
                          }
                          if (_freehandMode) {
                            if (!_isDrawKind(e.kind)) return;
                            final p = vp.screenToPage(e.localPosition);
                            if (_freehandPts.isEmpty) {
                              setState(() {
                                _freehandPts.add(p);
                                _freehandDrawing = true;
                                _freehandNearStart = false;
                              });
                            } else if (_freehandPts.length >= 4 &&
                                (vp.pageToScreen(_freehandPts.first) -
                                            e.localPosition)
                                        .distance <=
                                    20.0) {
                              _finishFreehand();
                            } else {
                              setState(() {
                                _freehandDrawing = true;
                                _freehandPts.add(p);
                              });
                            }
                            return;
                          }
                          // Cell Move / Edit mode: direct handle manipulation
                          // (vertex pull, rotate, enlarge/shrink, move) plus
                          // click-to-select any cell on the page.
                          if (_mode == 'cellEdit' && _isDrawKind(e.kind)) {
                            final sel = _parsedCellById(_selectedCellId);
                            if (sel != null) {
                              final hit = hitTestCellGizmo(
                                sel,
                                vp,
                                e.localPosition,
                                allowTransformBox: true,
                              );
                              if (hit != null) {
                                final p = vp.screenToPage(e.localPosition);
                                final bounds = sel.bounds();
                                setState(() {
                                  _activeCellHandle = hit;
                                  _dragStartCell = sel;
                                  _dragStartBounds = bounds;
                                  _dragStartPage = p;
                                  _dragStartAngle = math.atan2(
                                    p.dy - bounds.center.dy,
                                    p.dx - bounds.center.dx,
                                  );
                                  _dragStartCellsJson =
                                      List<String>.of(_cellJson);
                                  _dragLatestShape = null;
                                });
                                return;
                              }
                            }
                            final p = vp.screenToPage(e.localPosition);
                            final hitCell = hitTestCells(p, _parsedCells);
                            if (hitCell != null) {
                              final bounds = hitCell.bounds();
                              setState(() {
                                _selectedCellId = hitCell.id;
                                _hoveredCellId = hitCell.id;
                                _vertexEdit = false;
                                _liveBorderWidth = null;
                                _activeCellHandle =
                                    const CellHandleHit(CellHandleKind.move);
                                _dragStartCell = hitCell;
                                _dragStartBounds = bounds;
                                _dragStartPage = p;
                                _dragStartAngle = 0;
                                _dragStartCellsJson =
                                    List<String>.of(_cellJson);
                                _dragLatestShape = null;
                              });
                            } else {
                              setState(() {
                                _selectedCellId = null;
                                _hoveredCellId = null;
                                _vertexEdit = false;
                                _liveBorderWidth = null;
                              });
                            }
                            return;
                          }
                          // Vertex handle editing takes precedence over
                          // select/fill/eyedropper/draw so handles are always
                          // clickable even when the Select tool is active.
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
                          if (_mode == 'eyedropper') {
                            _pickColorAt(vp.screenToPage(e.localPosition));
                            return;
                          }
                          if (_mode == 'fill') {
                            _floodAt(vp.screenToPage(e.localPosition));
                            return;
                          }
                          if (_mode == 'select') {
                            final fp = _floatingPaste;
                            if (fp != null) {
                              final hit = hitTestFloatingPaste(
                                  fp, vp, e.localPosition);
                              if (hit != null) {
                                final p = vp.screenToPage(e.localPosition);
                                _floatingHandle = hit;
                                _floatingDragStartPage = p;
                                _floatingStartRect = fp.rect;
                                _floatingStartRot = fp.rotation;
                                _floatingStartAngle = math.atan2(
                                  p.dy - fp.rect.center.dy,
                                  p.dx - fp.rect.center.dx,
                                );
                                return;
                              }
                              // Clicking outside the pasted object commits it
                              // to the canvas without drawing marks.
                              _commitFloatingPaste();
                              return;
                            }
                            final p = vp.screenToPage(e.localPosition);
                            // Select is the general object interactor: grabbing
                            // a handle or object body pulls/drags it instead of
                            // drawing a selection box (only empty space boxes).
                            if (_isDrawKind(e.kind) &&
                                _grabSelectObject(e, p)) {
                              return;
                            }
                            if (_selShapeTool == 'magic') {
                              _magicSelect(p);
                            } else if (_isDrawKind(e.kind)) {
                              setState(() {
                                _selDragStart = p;
                                _selDragNow = p;
                              });
                            }
                            return;
                          }
                          if (_mode == 'text') {
                            final p = vp.screenToPage(e.localPosition);
                            final sel = _texts
                                .where((t) => t.id == _selectedTextId)
                                .toList();
                            if (sel.isNotEmpty) {
                              final corner = textFieldCornerHit(
                                  p, sel.first, 14 / vp.scale);
                              if (corner != null) {
                                setState(() {
                                  _dragTextId = sel.first.id;
                                  _dragTextCorner = corner;
                                  _textResizeFixed =
                                      textFieldCornerHandles(sel.first)[
                                          (corner + 2) % 4];
                                });
                                return;
                              }
                            }
                            TextFieldSpec? hitT;
                            for (final t in _texts.reversed) {
                              if (textFieldBodyHit(p, t)) {
                                hitT = t;
                                break;
                              }
                            }
                            final TextFieldSpec? found = hitT;
                            if (found != null) {
                              _bringTextToFront(found.id);
                              setState(() {
                                _selectedTextId = found.id;
                                _dragTextId = found.id;
                                _dragTextCorner = null;
                                _textDragGrab = p - found.center;
                                _textDownLocal = e.localPosition;
                                _textMovedFlag = false;
                              });
                              return;
                            }
                            // §6.39: a text-tool press over a BALLOON body
                            // no longer drops a stray field (the balloon is
                            // reached by double-press activation); empty
                            // canvas still places normally.
                            if (_isDrawKind(e.kind) &&
                                _hitBalloon(p) == null) {
                              setState(() => _selectedTextId = null);
                              _addTextAt(p);
                            }
                            return;
                          }
                          if (_mode == 'letter') {
                            final p = vp.screenToPage(e.localPosition);
                            final sel = _balloons
                                .where((b) => b.id == _selectedBalloonId)
                                .toList();
                            if (sel.isNotEmpty) {
                              final corner =
                                  balloonCornerHit(p, sel.first, 14 / vp.scale);
                              if (corner != null) {
                                setState(() {
                                  _dragBalloonId = sel.first.id;
                                  _dragBalloonCorner = corner;
                                  _balloonResizeFixed =
                                      balloonCornerHandles(sel.first)[
                                          (corner + 2) % 4];
                                });
                                return;
                              }
                            }
                            final hit = _hitBalloon(p);
                            if (hit != null) {
                              _bringBalloonToFront(hit.balloon.id);
                              setState(() {
                                _selectedBalloonId = hit.balloon.id;
                                _dragBalloonId = hit.balloon.id;
                                _dragBalloonTail = hit.tail;
                                _balloonDragGrab = p -
                                    (hit.tail
                                        ? hit.balloon.tailAnchor
                                        : hit.balloon.center);
                              });
                            } else if (_isDrawKind(e.kind)) {
                              setState(() => _selectedBalloonId = null);
                              // Tap on empty space places the armed balloon
                              // type at the pointer (stamp-style placement).
                              _balloonAt(
                                  _pendingBalloon ?? BalloonType.speech, p);
                            }
                            return;
                          }
                          if (_isDrawKind(e.kind)) {
                            _drawing = true;
                            _strokePointer = e.pointer;
                            _markInkDirty(); // arm the safety save even if tiles report no dirty rects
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
                              final stampOpts = _activeStampOptions(tool);
                              final cfg = _config(toolId: tool);
                              // Tier B: plain soft tools preview on the GPU
                              // (buffered, CPU finalizes at pen-up). Eraser,
                              // stamps and textured tools keep CPU streaming.
                              _livePreview.beginStroke(
                                enabled: kTierBEnabled &&
                                    e.kind !=
                                        PointerDeviceKind.invertedStylus &&
                                    stampOpts == null &&
                                    (cfg.jitter ?? 0.0) <= 0.0,
                                baseSize: cfg.size ?? 8.0,
                              );
                              _feedQ = _feedQ.then(
                                (_) => c.begin(
                                  tool,
                                  config: cfg,
                                  stamp: stampOpts,
                                ),
                              );
                              _feedSample(e);
                            }
                          }
                        },
                        onPointerMove: (e) {
                          _rotatePointerMove(e);
                          // UX-TOUCH-01 two-pointer viewport control.
                          if (_arcPan && _vpPtr.containsKey(e.pointer)) {
                            final prevLocal = _vpPtr[e.pointer]!;
                            final moved = e.localPosition - prevLocal;
                            _vpPtr[e.pointer] = e.localPosition;
                            if (_vpPtr.length >= 2) {
                              final both = _vpPtr.entries.take(2).toList();
                              final p0 = both[0].value, p1 = both[1].value;
                              final mid = (p0 + p1) / 2;
                              final dist = (p0 - p1).distance;
                              // Pinch zoom is always on and never rotates.
                              final pd = _pairDist;
                              if (pd != null &&
                                  dist > 10 &&
                                  both.every((en) =>
                                      _vpKind[en.key] ==
                                      PointerDeviceKind.touch)) {
                                vp.zoomAt(dist / pd, mid.dx, mid.dy);
                              }
                              if (!_panExclusive) {
                                // Pivot-arc: a still finger plus a moving
                                // finger/stylus drags the page 1:1 with the
                                // mover; two wandering fingers pan by midpoint.
                                const slop = 12.0;
                                final d0 = (p0 -
                                            (_vpDown[both[0].key] ?? p0))
                                        .distance <=
                                    slop;
                                final d1 = (p1 -
                                            (_vpDown[both[1].key] ?? p1))
                                        .distance <=
                                    slop;
                                if (d0 || d1) {
                                  vp.panBy(moved.dx, moved.dy);
                                } else {
                                  final m = _pairMid;
                                  if (m != null) {
                                    vp.panBy(mid.dx - m.dx, mid.dy - m.dy);
                                  }
                                }
                              }
                              _pairDist = dist;
                              _pairMid = mid;
                            }
                            return;
                          }
                          if (_rotToolDragging) {
                            final c = vp.pageToScreen(
                                Offset(pageW / 2, pageH / 2));
                            final st = e.localPosition - c;
                            if (st.distance > 12) {
                              final ang = math.atan2(st.dy, st.dx);
                              setState(() => vp.rotation = _rotToolStartRot +
                                  (ang - _rotToolStartAngle));
                              vp.notify();
                            }
                            return;
                          }
                          _lastCursorPage = vp.screenToPage(e.localPosition);
                          if (e.kind == PointerDeviceKind.mouse) {
                            _hoverPos.value = e.localPosition;
                            if (_dragBalloonId == null &&
                                _dragBalloonCorner == null &&
                                !_panDrag) {
                              _updateTopHover(
                                  vp.screenToPage(e.localPosition));
                            }
                          }
                          if (_swallowGestureAfterAutoHide) return;
                          if (_panDrag) {
                            final last = _panLast;
                            if (last != null) {
                              vp.panBy(e.position.dx - last.dx,
                                  e.position.dy - last.dy);
                            }
                            _panLast = e.position;
                            return;
                          }
                          if (_freehandMode && _freehandDrawing) {
                            final p = vp.screenToPage(e.localPosition);
                            final startScreen =
                                vp.pageToScreen(_freehandPts.first);
                            final distToStart =
                                (startScreen - e.localPosition).distance;
                            if (_freehandPts.isEmpty ||
                                (p - _freehandPts.last).distance >= 3.0) {
                              _freehandPts.add(p);
                            }
                            if (_freehandPts.length >= 8 &&
                                distToStart <= 18.0) {
                              _freehandDrawing = false;
                              _finishFreehand();
                              return;
                            }
                            setState(() {
                              _freehandNearStart =
                                  _freehandPts.length >= 6 &&
                                      distToStart <= 22.0;
                            });
                            return;
                          }
                          if (_activeCellHandle != null) {
                            _updateCellTransformDrag(
                                vp.screenToPage(e.localPosition));
                            return;
                          }
                          if (_floatingHandle != null) {
                            _updateFloatingDrag(
                                vp.screenToPage(e.localPosition));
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
                          if (_dragTextId != null &&
                              _dragTextCorner != null) {
                            final i =
                                _texts.indexWhere((t) => t.id == _dragTextId);
                            if (i >= 0) {
                              setState(() {
                                _texts[i] = textFieldResize(
                                  _texts[i],
                                  _dragTextCorner!,
                                  _textResizeFixed,
                                  vp.screenToPage(e.localPosition),
                                );
                              });
                            }
                            return;
                          }
                          if (_dragTextId != null) {
                            if ((e.localPosition - _textDownLocal).distance >
                                4) {
                              _textMovedFlag = true;
                            }
                            setState(() {
                              _moveTextDrag(vp.screenToPage(e.localPosition));
                              // A child field stays fully embedded in its
                              // balloon while dragging, not just on release.
                              final tid = _dragTextId;
                              if (tid != null) {
                                final ti =
                                    _texts.indexWhere((x) => x.id == tid);
                                if (ti >= 0) {
                                  final t = _texts[ti];
                                  final pid = t.parent;
                                  if (pid != null) {
                                    final b = _balloons
                                        .where((x) => x.id == pid)
                                        .firstOrNull;
                                    if (b != null) {
                                      _texts[ti] = containTextFieldInEllipse(
                                          t,
                                          b.center,
                                          math.max(b.w / 2 - 4, 0),
                                          math.max(b.h / 2 - 4, 0));
                                    }
                                  }
                                }
                              }
                            });
                            return;
                          }
                          if (_dragBalloonId != null &&
                              _dragBalloonCorner != null) {
                            final i = _balloons
                                .indexWhere((b) => b.id == _dragBalloonId);
                            if (i >= 0) {
                              setState(() {
                                _balloons[i] = balloonResize(
                                  _balloons[i],
                                  _dragBalloonCorner!,
                                  _balloonResizeFixed,
                                  vp.screenToPage(e.localPosition),
                                );
                              });
                            }
                            return;
                          }
                          if (_dragBalloonId != null) {
                            setState(() => _moveBalloonDrag(
                                vp.screenToPage(e.localPosition)));
                            return;
                          }
                          if (_drawing &&
                              (_drawPointerId == null ||
                                  e.pointer == _drawPointerId)) {
                            _feedSample(e);
                          }
                        },
                        onPointerUp: (e) {
                          _vpPtr.remove(e.pointer);
                          _vpDown.remove(e.pointer);
                          _vpKind.remove(e.pointer);
                          if (_vpPtr.length < 2) {
                            _arcPan = false;
                            _pairDist = null;
                            _pairMid = null;
                          }
                          _rotAnchorStart.remove(e.pointer);
                          _rotPrev.remove(e.pointer);
                          _rotPrevLocal.remove(e.pointer);
                          if (e.kind == PointerDeviceKind.touch &&
                              (_hasActiveStylus ||
                                  (_drawing &&
                                      _drawPointerId != null &&
                                      e.pointer != _drawPointerId))) {
                            return;
                          }
                          if (_rotToolDragging) {
                            _rotToolDragging = false;
                            if ((vp.rotation - _rotToolStartRot).abs() >
                                0.002) {
                              // Rotations show up in the undo/redo list.
                              _recordEdit(
                                JournalCommand(
                                  JournalKind.view,
                                  rotation: _rotToolStartRot,
                                ),
                              );
                            }
                            return;
                          }
                          if (_swallowGestureAfterAutoHide) {
                            _swallowGestureAfterAutoHide = false;
                            return;
                          }
                          // §6.39 tap bookkeeping (no control flow). Mark
                          // attribution baselines are taken on DOWN (an
                          // after-the-tap capture raced the stroke-close
                          // queue — see _dblTapMarkBaseline).
                          _dblPress.noteUp(
                              e.pointer, e.localPosition, e.timeStamp);
                          if (_panDrag) {
                            _panDrag = false;
                            _panLast = null;
                            return;
                          }
                          if (_freehandMode && _freehandDrawing) {
                            _freehandDrawing = false;
                            if (_freehandPts.length >= 6 &&
                                _lastCursorPage != null &&
                                (vp.pageToScreen(_freehandPts.first) -
                                            vp.pageToScreen(_lastCursorPage!))
                                        .distance <=
                                    24.0) {
                              _finishFreehand();
                            } else {
                              setState(() {});
                            }
                            return;
                          }
                          if (_activeCellHandle != null) {
                            _commitCellTransformDrag();
                            return;
                          }
                          if (_floatingHandle != null) {
                            _floatingHandle = null;
                            _floatingDragStartPage = null;
                            _floatingStartRect = null;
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
                          if (_dragTextId != null) {
                            final id = _dragTextId!;
                            _dragTextId = null;
                            _dragTextCorner = null;
                            final tappedToEdit =
                                !_textMovedFlag && _inlineEditTextId != id;
                            if (tappedToEdit) {
                              // Tap (no drag) on the field edits its content
                              // in place — with the select or text tool
                              // active, whether or not it was already
                              // selected (the tap selects as usual first).
                              // Taps inside the field already being edited
                              // must not restart it (that would drop typed
                              // text back to the persisted content).
                              _editTextContent(id);
                            } else {
                              // Geometry changed under fixed content: refit
                              // shrink-only (resizing a field never grows
                              // its font back — the user raises it via the
                              // size stepper); a field still overflowing at
                              // the minimum size asks for less text / a
                              // bigger box.
                              final ti =
                                  _texts.indexWhere((t) => t.id == id);
                              if (ti >= 0) {
                                final res =
                                    fitTextFieldToContent(_texts[ti]);
                                if (res.field.fontSize !=
                                    _texts[ti].fontSize) {
                                  setState(() => _texts[ti] = res.field);
                                }
                                if (res.full) _showTextFieldFullPopup();
                              }
                            }
                            _persistText(id);
                            return;
                          }
                          if (_dragBalloonId != null) {
                            final id = _dragBalloonId!;
                            _dragBalloonId = null;
                            _dragBalloonTail = false;
                            _dragBalloonCorner = null;
                            _containChildText(id);
                            _persistBalloon(id);
                            for (final t in _texts
                                .where((t) => t.parent == id)) {
                              _persistText(t.id);
                            }
                            return;
                          }
                          if (_drawing && e.pointer == _strokePointer) {
                            _drawing = false;
                            _strokePointer = null;
                            final c = _ctrl;
                            if (c != null) {
                              // undo depth refreshes once the stroke closed,
                              // then the gutter clip trims stray ink
                              // Ordering fix (Linux/touchpad field report):
                              // end() MUST run after the last queued sample.
                              // Calling it directly raced the _feedQ chain —
                              // feed jobs still in flight saw a closed
                              // session and silently dropped the stroke tail
                              // ("most of it disappeared on lift").
                              _feedQ = _feedQ.then((_) => c.end()).then((_) async {
                                await _refreshHistory();
                                await _clipGutters();
                              });
                            }
                          }
                        },
                        onPointerCancel: (e) {
                          _activePointers.remove(e.pointer);
                          if (_activePointers.isEmpty) {
                            _multiTouchPanning = false;
                          }
                          _rotAnchorStart.remove(e.pointer);
                          _rotPrev.remove(e.pointer);
                          _rotPrevLocal.remove(e.pointer);
                          if (e.kind == PointerDeviceKind.touch &&
                              (_hasActiveStylus ||
                                  (_drawing &&
                                      _drawPointerId != null &&
                                      e.pointer != _drawPointerId))) {
                            return;
                          }
                          _swallowGestureAfterAutoHide = false;
                          _freehandDrawing = false;
                          if (_activeCellHandle != null) {
                            _cancelCellTransformDrag();
                          }
                          _floatingHandle = null;
                          _floatingDragStartPage = null;
                          _floatingStartRect = null;
                          _dragVertex = null;
                          _dragPos = null;
                          // BUG-R3-04: palm rejection / system takeover must
                          // not leave the stroke session open.
                          _panDrag = false;
                          _panLast = null;
                          if (_drawing && e.pointer == _strokePointer) {
                            _drawing = false;
                            _drawPointerId = null;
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
                          },
                          onScaleUpdate: (s) {
                            if (_swallowGestureAfterAutoHide) return;
                            if (_trackpadPanZoom ||
                                _kind == PointerDeviceKind.trackpad) {
                              return;
                            }
                            if (_drawing || _hasActiveStylus) return;
                            if (_polyMode ||
                                _freehandMode ||
                                _activeCellHandle != null ||
                                _selDragStart != null ||
                                _floatingHandle != null ||
                                _mode == 'eyedropper') {
                              return;
                            }
                            final kind = _kind;
                            if (!_stylusOnly) {
                              // 1-finger touch draws/interacts; require 2+
                              // fingers to pan & pinch-zoom the page.
                              if (s.pointerCount < 2 && !_multiTouchPanning) {
                                return;
                              }
                            } else if (kind != null && _isDrawKind(kind)) {
                              return;
                            }
                            _userTransformed = true;
                            vp.panBy(
                                s.focalPointDelta.dx, s.focalPointDelta.dy);
                            if (_lastScale > 0 && s.scale != _lastScale) {
                              vp.zoomAt(s.scale / _lastScale,
                                  s.localFocalPoint.dx, s.localFocalPoint.dy);
                            }
                            // No rotation here anymore: pinch is pinch only —
                            // rotating needs the anchor+free-finger gesture
                            // (_rotatePointerMove).
                            _lastScale = s.scale > 0 ? s.scale : 1;
                          },
                          child: RepaintBoundary(
                            child: Stack(
                              fit: StackFit.passthrough,
                              children: [
                                RasterPane(
                                  tiles: tiles,
                                  tileSize: tileSize,
                                  viewport: vp,
                                ),
                                LivePreviewOverlay(
                                  preview: _livePreview,
                                  viewport: vp,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (_balloons.isNotEmpty || _texts.isNotEmpty)
                        IgnorePointer(
                          child: CustomPaint(
                            painter: TopObjectsPainter(
                              balloons: _balloons,
                              texts: _texts,
                              topOrder: _topOrder,
                              vp: vp,
                              onTopFilter: false,
                              editingTextId: _inlineEditTextId,
                            ),
                          ),
                        ),
                      IgnorePointer(
                        child: CustomPaint(
                          key: const Key('cell-overlay-paint'),
                          painter: _CellOverlayPainter(
                            _cellRenders,
                            vp,
                            selectedCellId: _selectedCellId,
                            hoveredCellId:
                                _mode == 'cellEdit' ? _hoveredCellId : null,
                            sidebarHoveredCellId: _sidebarHoveredCellId,
                            gizmo: _mode == 'cellEdit' &&
                                    _selectedCellId != null &&
                                    _parsedCellById(_selectedCellId) != null
                                ? CellTransformGizmo.forCell(
                                    _parsedCellById(_selectedCellId)!,
                                    vp.scale,
                                  )
                                : null,
                            draggingVertex: _dragVertex != null,
                            polyPts: _polyPts,
                            polyNearStart: _polyNearStart,
                            freehandPts: _freehandPts,
                            freehandNearStart: _freehandNearStart,
                            hoverPagePt: _lastCursorPage,
                            handles: _vertexHandles(),
                            selRect: _selDragStart != null &&
                                    _selDragNow != null
                                ? Rect.fromPoints(
                                    _selDragStart!, _selDragNow!)
                                : null,
                          ),
                        ),
                      ),
                      if (_balloons.isNotEmpty || _texts.isNotEmpty)
                        IgnorePointer(
                          child: CustomPaint(
                            key: const Key('balloons-paint'),
                            painter: TopObjectsPainter(
                              balloons: _balloons,
                              texts: _texts,
                              topOrder: _topOrder,
                              vp: vp,
                              selectedId:
                                  _selectedBalloonId ?? _selectedTextId,
                              showHandles:
                                  _mode == 'letter' || _mode == 'text',
                              onTopFilter: true,
                              hoveredId: _sidebarHoveredTopId ?? _hoveredTopId,
                              editingTextId: _inlineEditTextId,
                            ),
                          ),
                        ),
                      // Inline text editing overlay (above every painter).
                      if (_inlineEditOverlay() case final Widget overlay)
                        overlay,
                      if (_floatingPaste != null)
                        IgnorePointer(
                          child: CustomPaint(
                            key: const Key('floating-paste-overlay'),
                            painter: FloatingPastePainter(vp, _floatingPaste!),
                          ),
                        ),
                      if (_polyMode)
                        Positioned(
                          top: 8,
                          left: 0,
                          right: 0,
                          child: Center(
                            child: Material(
                              key: const Key('custom-cell-banner'),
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
                                      _polyPts.length < 3
                                          ? 'Custom cell: click to place corners '
                                              '(${_polyPts.length})'
                                          : 'Custom cell: click green start handle '
                                              'to finish (${_polyPts.length})',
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
                      if (_freehandMode)
                        Positioned(
                          top: 8,
                          left: 0,
                          right: 0,
                          child: Center(
                            child: Material(
                              key: const Key('freehand-cell-banner'),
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
                                      _freehandPts.isEmpty
                                          ? 'Freehand cell: draw from start handle '
                                              'and return to it to complete'
                                          : 'Freehand cell: return to green start '
                                              'handle to complete',
                                      style: TextStyle(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onInverseSurface,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    if (_freehandPts.length >= 4)
                                      TextButton(
                                        onPressed: _finishFreehand,
                                        child: const Text('Finish'),
                                      ),
                                    TextButton(
                                      onPressed: _cancelFreehand,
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
                                edges: _selectionEdges(),
                                phase: _antsPhase.value,
                                phaseNotifier: _antsPhase,
                                scale: vp.scale,
                              ),
                            ),
                          ),
                        ),
                      if (_floatingPaste != null)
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
                                    _selBtn('Apply paste', Icons.check,
                                        _commitFloatingPaste),
                                    _selBtn('Copy selection', Icons.copy,
                                        _selCopy),
                                    _selBtn('Flip horizontal', Icons.flip,
                                        () => _selFlip(true)),
                                    _selBtn(
                                      'Flip vertical',
                                      Icons.flip,
                                      () => _selFlip(false),
                                      quarterTurns: 1,
                                    ),
                                    _selBtn('Rotate 90',
                                        Icons.rotate_90_degrees_cw, _selRotate),
                                    _selBtn('Turn into stamp', Icons.approval,
                                        _selectionToStamp),
                                    _selBtn('Discard paste', Icons.close,
                                        _discardFloatingPaste),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        )
                      else if (_selMask != null)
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
                                    _selBtn('Paste selection',
                                        Icons.content_paste, _selPaste),
                                    _selBtn('Flip horizontal', Icons.flip,
                                        () => _selFlip(true)),
                                    _selBtn(
                                      'Flip vertical',
                                      Icons.flip,
                                      () => _selFlip(false),
                                      quarterTurns: 1,
                                    ),
                                    _selBtn('Rotate 90',
                                        Icons.rotate_90_degrees_cw, _selRotate),
                                    _selBtn('Grow', Icons.add_circle_outline,
                                        _selGrow),
                                    _selBtn('Shrink',
                                        Icons.remove_circle_outline, _selShrink),
                                    _selBtn('Erase', Icons.delete_outline,
                                        _selErase),
                                    _selBtn('Invert', Icons.invert_colors,
                                        _selInvert),
                                    _selBtn('Recolor with ink', Icons.colorize,
                                        _selRecolor),
                                    _selBtn('Turn into stamp', Icons.approval,
                                        _selectionToStamp),
                                    _selBtn(
                                        'Deselect', Icons.close, _selClear),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        )
                      else if (_selectedCellId != null &&
                          _parsedCellById(_selectedCellId) != null)
                        _selectedCellBar(
                            context, _parsedCellById(_selectedCellId)!)
                      else if (_mode == 'draw' && _toolId == 'core.stamp')
                        _stampContextBar(context)
                      else if ((_mode == 'draw' && _toolId != 'core.stamp') ||
                              _mode == 'fill')
                        _toolSettingsBar(context)
                      else if (_mode == 'letter' &&
                          _selectedBalloonId != null)
                        _balloonBar(context)
                      else if (_mode == 'text' && _selectedTextId != null)
                        _textBar(context),
                      // Tool hover cursor: active tool icon with its top point
                      // aligned directly to the hovered pointer position.
                      ValueListenableBuilder<Offset?>(
                        valueListenable: _hoverPos,
                        builder: (context, pos, _) {
                          if (pos == null) return const SizedBox.shrink();
                          return ToolHoverCursor(
                            key: const Key('tool-hover-cursor'),
                            toolKey: _activeCursorToolKey,
                            position: pos,
                            // Tiny active-point dot in the current tool's
                            // colour: ink for paint/fill, accent otherwise.
                            dotColor: (_mode == 'draw' || _mode == 'fill')
                                ? _color
                                : Theme.of(context).colorScheme.primary,
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
              );
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // Slice H: the editor owns keyboard focus so shortcuts dispatch here.
    return KeyboardListener(
      focusNode: _keyFocus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_prewarmTextEditing)
            const Positioned.fill(
              child: IgnorePointer(
                child: Opacity(
                  opacity: 0.0,
                  child: _TextEditingPrewarmField(),
                ),
              ),
            ),
          _toolbarAutoHide
          ? Stack(
              fit: StackFit.expand,
              children: [
                _workspaceRow(context),
                if (_toolbarOverlayOpen)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: Material(
                      elevation: 6,
                      child: _toolbar(context),
                    ),
                  )
                else
                  AutoHideCornerHandle(
                    onTap: () => setState(() => _toolbarOverlayOpen = true),
                  ),
                if (_sidebarOverlayOpen)
                  Positioned(
                    top: 0,
                    bottom: 0,
                    left: 0,
                    child: Material(
                      elevation: 6,
                      color: Theme.of(context).colorScheme.surface,
                      child: _pageList(),
                    ),
                  )
                else if (_sidebarExpanded)
                  AutoHideEdgeHandle(
                    onTap: () => setState(() => _sidebarOverlayOpen = true),
                  ),
              ],
            )
          : Column(
              children: [
                _toolbar(context),
                Expanded(child: _workspaceRow(context)),
              ],
            ),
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
              key: const Key('editor-home-btn'),
              tooltip: 'Home',
              onPressed: widget.onGoHome ?? () => Navigator.of(context).maybePop(),
              icon: const Icon(Icons.home_outlined),
            ),
            // UX-TOUCH-01 screen tools: pan tool (+ exclusivity selector),
            // zoom steps, and device orientation live together here.
            PopupMenuButton<String>(
              key: const Key('screen-tools-btn'),
              tooltip: 'Screen tools (pan, zoom, orientation)',
              icon: Icon(
                _mode == 'pan'
                    ? Icons.open_with
                    : Icons.screenshot_monitor_outlined,
                color: _mode == 'pan'
                    ? Theme.of(context).colorScheme.primary
                    : null,
              ),
              itemBuilder: (context) => [
                PopupMenuItem<String>(
                  key: const Key('screen-pan-item'),
                  value: 'pan',
                  child: Row(
                    children: [
                      const Icon(Icons.open_with, size: 20),
                      const SizedBox(width: 10),
                      Text(_mode == 'pan' ? 'Pan tool — on' : 'Pan tool'),
                      const Spacer(),
                      if (_mode == 'pan')
                        Icon(
                          Icons.check,
                          size: 18,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                    ],
                  ),
                ),
                CheckedPopupMenuItem<String>(
                  key: const Key('pan-exclusive-item'),
                  value: 'exclusive',
                  checked: _panExclusive,
                  child: const Text('Require pan tool (no arc pan)'),
                ),
                const PopupMenuDivider(),
                const PopupMenuItem<String>(
                  key: Key('screen-zoom-in-item'),
                  value: 'zoom_in',
                  child: Row(
                    children: [
                      Icon(Icons.zoom_in, size: 20),
                      SizedBox(width: 10),
                      Text('Zoom in'),
                    ],
                  ),
                ),
                const PopupMenuItem<String>(
                  key: Key('screen-zoom-out-item'),
                  value: 'zoom_out',
                  child: Row(
                    children: [
                      Icon(Icons.zoom_out, size: 20),
                      SizedBox(width: 10),
                      Text('Zoom out'),
                    ],
                  ),
                ),
                const PopupMenuDivider(),
                const PopupMenuItem<String>(
                  child: ScreenRotateButton(),
                ),
              ],
              onSelected: (v) {
                switch (v) {
                  case 'pan':
                    setState(() => _mode = _mode == 'pan' ? 'select' : 'pan');
                  case 'zoom_in':
                    _zoomStep(1.25);
                  case 'zoom_out':
                    _zoomStep(1 / 1.25);
                  case 'exclusive':
                    setState(() => _panExclusive = !_panExclusive);
                    unawaited(() async {
                      try {
                        await appSettingsWrite(
                            key: 'viewport.panExclusive',
                            value: _panExclusive ? 'true' : 'false');
                      } catch (_) {/* session-only */}
                    }());
                }
              },
            ),
            IconButton(
              key: const Key('rotate-tool-btn'),
              tooltip: 'Rotate — drag the page around its centre',
              onPressed: () => setState(() => _mode =
                  _mode == 'rotate' ? 'select' : 'rotate'),
              icon: Icon(
                Icons.rotate_right,
                color: _mode == 'rotate'
                    ? Theme.of(context).colorScheme.primary
                    : null,
              ),
            ),
            IconButton(
              tooltip: 'Undo',
              onPressed: (_histUndo > 0 || _undoJournal.isNotEmpty)
                  ? _undo
                  : null,
              icon: const Icon(Icons.undo),
            ),
            IconButton(
              tooltip: 'Redo',
              onPressed: (_histRedo > 0 || _redoJournal.isNotEmpty)
                  ? _redo
                  : null,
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
            ListenableBuilder(
              listenable: vp,
              builder: (context, _) => Tooltip(
                message: 'Zoom fit options (Ctrl+0)',
                child: InkWell(
                  key: _zoomBtnKey,
                  borderRadius: BorderRadius.circular(20),
                  onTap: _showZoomMenu,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 52,
                      minHeight: 44,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Center(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${(vp.scale * 100).round()}%',
                              style: Theme.of(context)
                                  .textTheme
                                  .labelLarge
                                  ?.copyWith(
                                    color:
                                        Theme.of(context).colorScheme.primary,
                                  ),
                            ),
                            Icon(
                              Icons.arrow_drop_down,
                              size: 16,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Zoom in (Ctrl+=)',
              onPressed: () => _zoomStep(1.25),
              icon: const Icon(Icons.zoom_in),
            ),
            IconButton(
              key: const Key('toolbar-autohide-toggle'),
              tooltip: _toolbarAutoHide
                  ? 'Keep toolbar visible'
                  : 'Auto-hide toolbar',
              isSelected: _toolbarAutoHide,
              icon: Icon(
                _toolbarAutoHide ? Icons.push_pin_outlined : Icons.push_pin,
                color: _toolbarAutoHide
                    ? Theme.of(context).colorScheme.primary
                    : null,
              ),
              onPressed: () => setState(() {
                if (_toolbarAutoHide) {
                  // Deselecting autohide while visible keeps toolbar visible
                  // and shrinks the drawing area back into the docked Column.
                  _toolbarAutoHide = false;
                  _toolbarOverlayOpen = false;
                  _sidebarOverlayOpen = false;
                } else {
                  _toolbarAutoHide = true;
                  _toolbarOverlayOpen = false;
                  _sidebarOverlayOpen = false;
                }
              }),
            ),
            // Select tool is first & initial: mouse-pointer icon; long-press
            // or right-click opens shape presets + magic select.
            Semantics(
              button: true,
              selected: _mode == 'select',
              label: 'Tool: select (long-press for shapes)',
              child: Tooltip(
                message: 'Select — long-press for shapes',
                child: InkWell(
                  key: _selectKey,
                  onTap: () => setState(() => _mode = 'select'),
                  onLongPress: _showSelMenu,
                  onSecondaryTap: _showSelMenu,
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: ToolGlyph(
                        _selShapeTool == 'magic' && _mode == 'select'
                            ? 'magic'
                            : 'select',
                        color: _mode == 'select'
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // Speech-bubble tool (M5 lettering): click opens a dropdown of
            // balloon types; picking one adds it and enters letter mode.
            Semantics(
              key: _balloonBtnKey,
              button: true,
              selected: _mode == 'letter',
              label: 'Tool: speech bubble',
              child: Tooltip(
                message: 'Speech bubble — choose a type',
                child: InkWell(
                  key: const ValueKey('balloon-button'),
                  onTap: _showBalloonMenu,
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: ToolGlyph(
                        _pendingBalloon == BalloonType.thought &&
                                _mode == 'letter'
                            ? 'balloon.thought'
                            : 'balloon.speech',
                        color: _mode == 'letter'
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // Text tool: tap the canvas to place a text field (attached to a
            // balloon when the tap lands inside one); the selected field's
            // controls live in the floating bottom text bar.
            Semantics(
              button: true,
              selected: _mode == 'text',
              label: 'Tool: text',
              child: Tooltip(
                message: 'Text — tap canvas to add a text field',
                child: InkWell(
                  key: const ValueKey('text-button'),
                  onTap: () => setState(() => _mode = 'text'),
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: ToolGlyph(
                        'text-ibar',
                        color: _mode == 'text'
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // Tool palette (GIMP-aligned icons): paintable CORE_PACK tools;
            // selecting one commits any floating paste and enters draw mode.
            // Stamp tool: single click opens connected dropdown of saved
            // stamps with thumbnails; long-press/right-click opens manager.
            for (final t in _tools)
              Semantics(
                button: true,
                selected: _mode == 'draw' && _toolId == t.id,
                label: 'Tool: ${t.name}',
                child: Tooltip(
                  message: t.id == 'core.stamp'
                      ? 'Stamp — click to pick, long-press to create/edit'
                      : t.name,
                  // UX-R3-02: >= 44dp hit box per DESIGN §6.26
                  child: InkWell(
                    key: t.id == 'core.stamp' ? _stampBtnKey : null,
                    onTap: () {
                      _dblPress.invalidate();
                      _commitFloatingPaste();
                      setState(() {
                        // A drawing tool disarms auto tool switching: the
                        // user wants to make marks and the tool must not
                        // change when crossing other objects.
                        _autoToolArmed = false;
                        _toolId = t.id;
                        if (t.id != 'core.stamp') {
                          _size = t.baseSize;
                        }
                        _mode = 'draw';
                      });
                      if (t.id == 'core.stamp') {
                        _showStampPickerMenu();
                      }
                    },
                    onLongPress:
                        t.id == 'core.stamp' ? _openStampManager : null,
                    onSecondaryTap:
                        t.id == 'core.stamp' ? _openStampManager : null,
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: ToolGlyph(
                          t.id,
                          color: _mode == 'draw' && _toolId == t.id
                              ? Theme.of(context).colorScheme.primary
                              : null,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            // Bucket Fill & Color Picker (GIMP toolbox parity).
            Semantics(
              button: true,
              selected: _mode == 'fill',
              label: 'Tool: fill',
              child: Tooltip(
                message: 'Fill',
                child: InkWell(
                  onTap: () {
                    _commitFloatingPaste();
                    setState(() => _mode = 'fill');
                  },
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: ToolGlyph(
                        'fill',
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
              selected: _mode == 'eyedropper',
              label: 'Tool: color picker',
              child: Tooltip(
                message: 'Color picker (I)',
                child: InkWell(
                  onTap: () {
                    _commitFloatingPaste();
                    setState(() => _mode = 'eyedropper');
                  },
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: ToolGlyph(
                        'eyedropper',
                        color: _mode == 'eyedropper'
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // Color + size left the toolbar: per-tool settings (ink, size,
            // stamp options) live in a context menu — right-click /
            // long-press a tool button, or right-click the canvas.
            FilledButton.tonalIcon(
              key: _pageBtnKey,
              icon: const Icon(Icons.description_outlined),
              label: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Page'),
                  Icon(Icons.arrow_drop_down, size: 18),
                ],
              ),
              onPressed: _showPageMenu,
            ),
            FilledButton.tonalIcon(
              key: _cellsBtnKey,
              icon: const Icon(Icons.grid_view),
              label: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Cells'),
                  Icon(Icons.arrow_drop_down, size: 18),
                ],
              ),
              onPressed: _pageId == null ? null : _showCellsMenu,
            ),
            Semantics(
              button: true,
              selected: _mode == 'cellEdit',
              label: 'Move / edit cells',
              child: Tooltip(
                message: 'Move / edit cells',
                child: IconButton(
                  key: const Key('tool-cell-edit'),
                  icon: Icon(
                    Icons.open_with,
                    color: _mode == 'cellEdit'
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                  style: _mode == 'cellEdit'
                      ? IconButton.styleFrom(
                          backgroundColor:
                              Theme.of(context).colorScheme.primaryContainer,
                        )
                      : null,
                  onPressed: _pageId == null
                      ? null
                      : () {
                          _commitFloatingPaste();
                          setState(() {
                            _mode = _mode == 'cellEdit' ? 'select' : 'cellEdit';
                            _hoveredCellId = null;
                          });
                        },
                ),
              ),
            ),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.file_download_outlined),
              label: const Text('Export'),
              onPressed: _pageId == null
                  ? null
                  : () async {
                      await _commitFloatingPaste();
                      await _feedQ;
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
                          library: widget.library,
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
    final title = widget.bookTitle ?? widget.book.title;
    return SizedBox(
      key: const Key('page-thumbnail-sidebar'),
      width: 148,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Tooltip(
            message: '$title — click to rename',
            child: InkWell(
              key: const Key('editor-book-title'),
              onTap: widget.onRenameBook,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: AdaptiveBookTitle(
                        title,
                        baseStyle: Theme.of(context)
                            .textTheme
                            .titleSmall
                            ?.copyWith(fontWeight: FontWeight.w600),
                        maxFontSize: 15,
                        minFontSize: 10,
                        maxLines: 2,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      Icons.edit,
                      size: 13,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              itemCount: _pages.length,
              itemBuilder: (context, i) {
                final p = _pages[i];
                final isCurrent = p.id == _pageId;
                final rawCells = isCurrent
                    ? _cellJson
                    : (_cellsByPage[p.id] ?? const <String>[]);
                final cellIds = [for (final raw in rawCells) _cellId(raw)];
                final borders = isCurrent
                    ? _cellBorders
                    : (_bordersByPage[p.id] ?? const <List<Offset>>[]);
                return PageThumbnailCard(
                  pageId: p.id,
                  selected: isCurrent,
                  canDelete: true,
                  pageW: pageW,
                  pageH: pageH,
                  tileSize: tileSize,
                  borders: borders,
                  cellIds: cellIds,
                  cellsExpanded: _expandedCellPages.contains(p.id),
                  selectedCellId: _selectedCellId,
                  vertexEdit: _vertexEdit,
                  liveTiles: isCurrent ? tiles : null,
                  cachedThumb: isCurrent ? null : _pageThumbs[p.id],
                  topBalloons: isCurrent
                      ? _balloons
                      : _parseTopsJson(_topsByPage[p.id])?.$1 ?? const [],
                  topTexts: isCurrent
                      ? _texts
                      : _parseTopsJson(_topsByPage[p.id])?.$2 ?? const [],
                  onSelectPage: () => _openPage(p.id),
                  onDeletePage: () => _removePage(p.id),
                  onToggleCells: () => setState(() {
                    if (_expandedCellPages.contains(p.id)) {
                      _expandedCellPages.remove(p.id);
                    } else {
                      _expandedCellPages.add(p.id);
                    }
                  }),
                  onSelectCell: (cid) async {
                    _autoToolArmed = true;
                    if (!isCurrent) {
                      await _openPage(p.id);
                      if (!mounted) return;
                    }
                    setState(() {
                      if (_selectedCellId == cid && _mode == 'cellEdit') {
                        _selectedCellId = null;
                        _vertexEdit = false;
                        _liveBorderWidth = null;
                        _liveGutterWidth = null;
                      } else {
                        _selectedCellId = cid;
                        _mode = 'cellEdit';
                        _selectedBalloonId = null;
                        _selectedTextId = null;
                        _vertexEdit = false;
                        _liveBorderWidth = null;
                        _liveGutterWidth = null;
                      }
                    });
                  },
                  onHoverCell: isCurrent
                      ? (cid) {
                          if (cid != _sidebarHoveredCellId) {
                            setState(() => _sidebarHoveredCellId = cid);
                          }
                        }
                      : null,
                  onToggleVertexEdit: () =>
                      setState(() => _vertexEdit = !_vertexEdit),
                  onStyleCell: (cid) async {
                    if (!isCurrent) {
                      await _openPage(p.id);
                      if (!mounted) return;
                    }
                    await _openCellStyle(cid);
                  },
                  onDeleteCell: (cid) async {
                    if (!isCurrent) {
                      await _openPage(p.id);
                      if (!mounted) return;
                    }
                    await _deleteCell(cid);
                  },
                  balloonIds: isCurrent
                      ? [for (final b in _balloons) b.id]
                      : const [],
                  textIds: isCurrent
                      ? [for (final t in _texts) t.id]
                      : const [],
                  childTextIds: {
                    for (final t in _texts)
                      if (t.parent != null) t.id
                  },
                  textParentOf: {
                    for (final t in _texts)
                      if (t.parent != null) t.id: t.parent!
                  },
                  selectedTopId: _selectedBalloonId ?? _selectedTextId,
                  onSelectTop: (kind, id) async {
                    if (!isCurrent) {
                      await _openPage(p.id);
                      if (!mounted) return;
                    }
                    // Sidebar click = "go edit this": switch to the tool
                    // for that object type (lettering mode for balloons, the
                    // text tool for text fields) so its handles + bottom bar
                    // are immediately available, and hand the selection over
                    // (clearing the other kinds).
                    if (kind == 'balloon') {
                      _bringBalloonToFront(id);
                      setState(() {
                        _autoToolArmed = true;
                        _selectedBalloonId = id;
                        _selectedTextId = null;
                        _selectedCellId = null;
                        _mode = 'letter';
                      });
                    } else {
                      _bringTextToFront(id);
                      setState(() {
                        _autoToolArmed = true;
                        _selectedTextId = id;
                        _selectedBalloonId = null;
                        _selectedCellId = null;
                        _mode = 'text';
                      });
                    }
                  },
                  onHoverTop: isCurrent
                      ? (id) {
                          if (id != _sidebarHoveredTopId) {
                            setState(() => _sidebarHoveredTopId = id);
                          }
                        }
                      : null,
                  onStyleTop: (kind, id) async {
                    if (!isCurrent) {
                      await _openPage(p.id);
                      if (!mounted) return;
                    }
                    await _openTopStyle(kind, id);
                  },
                  onDeleteTop: (kind, id) async {
                    if (!isCurrent) {
                      await _openPage(p.id);
                      if (!mounted) return;
                    }
                    await _deleteTopObject(kind, id);
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _stepInlineBorderWidth(ParsedCell cell, double delta) async {
    final cur = _liveBorderWidth ?? cell.borderWidth ?? _borderWidth;
    final next = (((cur + delta).clamp(0.0, 24.0)) * 2).round() / 2.0;
    setState(() {
      _liveBorderWidth = next;
      _cellRenders = [
        for (final r in _cellRenders)
          r.id == cell.id
              ? _StyledCellBorder(
                  id: r.id,
                  polygons: r.polygons,
                  borderWidth: next,
                  borderColor: r.borderColor,
                  gutterEnabled: r.gutterEnabled,
                  onTop: r.onTop,
                  dashed: r.dashed,
                )
              : r,
      ];
    });
    await _applyInlineCellStyle(
      cell,
      keepBorderWidth: false,
      borderWidth: next,
    );
    if (mounted && _liveBorderWidth == next) {
      setState(() => _liveBorderWidth = null);
    }
  }

  Future<void> _stepInlineGutterWidth(ParsedCell cell, double delta) async {
    final cur = _liveGutterWidth ?? cell.gutterWidth ?? _setupGutter;
    final next = (cur + delta).clamp(0.0, 200.0).roundToDouble();
    setState(() => _liveGutterWidth = next);
    await _applyInlineCellStyle(
      cell,
      keepGutterWidth: false,
      gutterWidth: next,
    );
    if (mounted && _liveGutterWidth == next) {
      setState(() => _liveGutterWidth = null);
    }
  }

  /// Floating bottom context bar for the active paint/fill tool — the same
  /// horizontal-bar pattern as the selected-cell bar: ink color + stroke size
  /// for paint tools, ink color only for fill (no size).
  Widget _toolSettingsBar(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isFill = _mode == 'fill';
    return Positioned(
      left: 0,
      right: 0,
      bottom: 8,
      child: Center(
        child: Material(
          key: const Key('tool-settings-bar'),
          elevation: 4,
          borderRadius: BorderRadius.circular(10),
          color: cs.surfaceContainer,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Tooltip(
                    message: 'Ink: ${colorName(_color)}',
                    child: InkWell(
                      key: const Key('tool-bar-ink'),
                      borderRadius: BorderRadius.circular(14),
                      onTap: _openInkPalette,
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            color: _color,
                            shape: BoxShape.circle,
                            border: Border.all(color: cs.outline, width: 1.5),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (!isFill) ...[
                    const SizedBox(width: 8),
                    _CompactStepper(
                      leadingIcon: Icons.line_weight,
                      valueText: '${_size.round()}px',
                      decKey: const Key('tool-size-dec'),
                      incKey: const Key('tool-size-inc'),
                      decTooltip: 'Decrease size (-1 px)',
                      incTooltip: 'Increase size (+1 px)',
                      onDec: _size > 2
                          ? () => setState(
                              () => _size = (_size - 1).clamp(2, 32).toDouble())
                          : null,
                      onInc: _size < 32
                          ? () => setState(
                              () => _size = (_size + 1).clamp(2, 32).toDouble())
                          : null,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _selectedCellBar(BuildContext context, ParsedCell cell) {
    final cs = Theme.of(context).colorScheme;
    final effWidth =
        (_liveBorderWidth ?? cell.borderWidth ?? _borderWidth).clamp(0.0, 24.0);
    final effGutter =
        (_liveGutterWidth ?? cell.gutterWidth ?? _setupGutter).clamp(0.0, 200.0);
    final effColor = cell.borderColorHex != null
        ? parseHexColor(cell.borderColorHex, fallback: _borderColor)
        : _borderColor;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 8,
      child: Center(
        child: Material(
          key: const Key('selected-cell-bar'),
          elevation: 4,
          borderRadius: BorderRadius.circular(10),
          color: cs.surfaceContainer,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    cell.id,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  const SizedBox(width: 8),
                  _CompactStepper(
                    leadingIcon: Icons.line_weight,
                    valueText: effWidth.toStringAsFixed(1),
                    decKey: const Key('inline-cell-border-dec'),
                    incKey: const Key('inline-cell-border-inc'),
                    decTooltip: 'Decrease border thickness (-0.5 px)',
                    incTooltip: 'Increase border thickness (+0.5 px)',
                    onDec: effWidth > 0
                        ? () => _stepInlineBorderWidth(cell, -0.5)
                        : null,
                    onInc: effWidth < 24
                        ? () => _stepInlineBorderWidth(cell, 0.5)
                        : null,
                  ),
                  const SizedBox(width: 4),
                  Tooltip(
                    message: 'Cell border color: ${colorName(effColor)}',
                    child: InkWell(
                      key: const Key('inline-cell-border-color'),
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => _pickInlineCellBorderColor(cell),
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            color: effColor,
                            shape: BoxShape.circle,
                            border: Border.all(color: cs.outline, width: 1.5),
                          ),
                        ),
                      ),
                    ),
                  ),
                  _selBtn(
                    'Flip cell horizontal',
                    Icons.flip,
                    () => _flipSelectedCell(horizontal: true),
                  ),
                  _selBtn(
                    'Flip cell vertical',
                    Icons.flip,
                    () => _flipSelectedCell(horizontal: false),
                    quarterTurns: 1,
                  ),
                  Tooltip(
                    message: cell.onTop
                        ? 'In front (click to send behind)'
                        : 'Behind (click to bring in front)',
                    child: TextButton.icon(
                      key: const Key('inline-cell-stacking-btn'),
                      icon: Icon(
                        cell.onTop ? Icons.flip_to_front : Icons.flip_to_back,
                        size: 16,
                      ),
                      label: Text(cell.onTop ? 'In front' : 'Behind'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () => _applyInlineCellStyle(
                        cell,
                        onTop: !cell.onTop,
                      ),
                    ),
                  ),
                  Tooltip(
                    message: cell.gutterEnabled
                        ? 'Gutter on (other cells reform around this cell)'
                        : 'Gutter off (allows overlap)',
                    child: TextButton.icon(
                      key: const Key('inline-cell-gutter-btn'),
                      icon: Icon(
                        cell.gutterEnabled ? Icons.grid_4x4 : Icons.layers,
                        size: 16,
                      ),
                      label: Text(cell.gutterEnabled ? 'Gutter' : 'Overlap'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () => _applyInlineCellStyle(
                        cell,
                        gutterEnabled: !cell.gutterEnabled,
                      ),
                    ),
                  ),
                  if (cell.gutterEnabled)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: _CompactStepper(
                        valueText: '${effGutter.round()}px',
                        decKey: const Key('inline-cell-gutter-dec'),
                        incKey: const Key('inline-cell-gutter-inc'),
                        decTooltip: 'Decrease gutter (-1 px)',
                        incTooltip: 'Increase gutter (+1 px)',
                        onDec: effGutter > 0
                            ? () => _stepInlineGutterWidth(cell, -1.0)
                            : null,
                        onInc: effGutter < 200
                            ? () => _stepInlineGutterWidth(cell, 1.0)
                            : null,
                      ),
                    ),
                  if (cell.allowsVertexEdit)
                    _selBtn(
                      _vertexEdit ? 'Done editing vertices' : 'Edit vertices',
                      _vertexEdit ? Icons.check : Icons.edit_attributes,
                      () => setState(() => _vertexEdit = !_vertexEdit),
                    ),
                  _selBtn(
                    'Cell style',
                    Icons.tune,
                    () => _openCellStyle(cell.id),
                  ),
                  _selBtn(
                    'Delete cell',
                    Icons.delete_outline,
                    () => _deleteCell(cell.id),
                  ),
                  _selBtn(
                    'Deselect cell',
                    Icons.close,
                    () => setState(() {
                      _selectedCellId = null;
                      _vertexEdit = false;
                      _liveBorderWidth = null;
                    }),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Floating bottom context bar when using the Stamp tool: pick/edit stamp,
  /// adjust size, color tint (or original colors), flip H/V, rotate 90°, and
  /// opacity.
  Widget _stampContextBar(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final st = _activeStamp;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 8,
      child: Center(
        child: Material(
          key: const Key('stamp-context-bar'),
          elevation: 4,
          borderRadius: BorderRadius.circular(10),
          color: cs.surfaceContainer,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  InkWell(
                    key: const Key('stamp-bar-picker'),
                    borderRadius: BorderRadius.circular(6),
                    onTap: _showStampPickerMenu,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (st != null)
                            StampThumbnail(png: st.png, size: 24)
                          else
                            const Icon(Icons.approval, size: 18),
                          const SizedBox(width: 6),
                          Text(
                            st?.name ?? 'Default dot',
                            style: Theme.of(context).textTheme.labelMedium,
                          ),
                          const Icon(Icons.arrow_drop_down, size: 16),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _CompactStepper(
                    leadingIcon: Icons.photo_size_select_large,
                    valueText: '${_stampSize.round()}px',
                    decKey: const Key('stamp-size-dec'),
                    incKey: const Key('stamp-size-inc'),
                    decTooltip: 'Decrease stamp size (-8 px)',
                    incTooltip: 'Increase stamp size (+8 px)',
                    onDec: _stampSize > 16
                        ? () => setState(
                            () => _stampSize = (_stampSize - 8).clamp(16, 512))
                        : null,
                    onInc: _stampSize < 512
                        ? () => setState(
                            () => _stampSize = (_stampSize + 8).clamp(16, 512))
                        : null,
                  ),
                  const SizedBox(width: 8),
                  Tooltip(
                    message: _stampTintColor == null
                        ? 'Stamp color: original (click to tint)'
                        : 'Stamp tint: ${colorName(_stampTintColor!)} (click to change)',
                    child: InkWell(
                      key: const Key('stamp-color-btn'),
                      borderRadius: BorderRadius.circular(14),
                      onTap: () async {
                        final picked = await showDialog<Color>(
                          context: context,
                          builder: (_) => _InkPaletteDialog(
                            initial: _stampTintColor ?? _color,
                          ),
                        );
                        if (picked != null && mounted) {
                          setState(() => _stampTintColor = picked);
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(5),
                        child: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            color: _stampTintColor ?? Colors.transparent,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: _stampTintColor != null
                                  ? cs.primary
                                  : cs.outline,
                              width: _stampTintColor != null ? 2 : 1.5,
                            ),
                          ),
                          child: _stampTintColor == null
                              ? const Icon(Icons.palette_outlined, size: 13)
                              : null,
                        ),
                      ),
                    ),
                  ),
                  if (_stampTintColor != null)
                    IconButton(
                      key: const Key('stamp-color-reset'),
                      icon: const Icon(Icons.format_color_reset, size: 18),
                      tooltip: 'Reset to original stamp colors',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => setState(() => _stampTintColor = null),
                    ),
                  IconButton(
                    key: const Key('stamp-flip-h'),
                    tooltip: 'Flip stamp horizontal',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.flip,
                      size: 18,
                      color: _stampFlipH ? cs.primary : null,
                    ),
                    onPressed: () =>
                        setState(() => _stampFlipH = !_stampFlipH),
                  ),
                  IconButton(
                    key: const Key('stamp-flip-v'),
                    tooltip: 'Flip stamp vertical',
                    visualDensity: VisualDensity.compact,
                    icon: RotatedBox(
                      quarterTurns: 1,
                      child: Icon(
                        Icons.flip,
                        size: 18,
                        color: _stampFlipV ? cs.primary : null,
                      ),
                    ),
                    onPressed: () =>
                        setState(() => _stampFlipV = !_stampFlipV),
                  ),
                  IconButton(
                    key: const Key('stamp-rotate-90'),
                    tooltip: 'Rotate stamp 90° (currently $_stampRotateDeg°)',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.rotate_90_degrees_cw,
                      size: 18,
                      color: _stampRotateDeg != 0 ? cs.primary : null,
                    ),
                    onPressed: () => setState(
                      () => _stampRotateDeg = (_stampRotateDeg + 90) % 360,
                    ),
                  ),
                  const SizedBox(width: 4),
                  _CompactStepper(
                    leadingIcon: Icons.opacity,
                    valueText: '${(_stampOpacity * 100).round()}%',
                    decKey: const Key('stamp-opacity-dec'),
                    incKey: const Key('stamp-opacity-inc'),
                    decTooltip: 'Decrease opacity (-10%)',
                    incTooltip: 'Increase opacity (+10%)',
                    onDec: _stampOpacity > 0.11
                        ? () => setState(() => _stampOpacity =
                            ((_stampOpacity - 0.1) * 10).round() / 10.0)
                        : null,
                    onInc: _stampOpacity < 0.99
                        ? () => setState(() => _stampOpacity =
                            ((_stampOpacity + 0.1) * 10).round() / 10.0)
                        : null,
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    key: const Key('stamp-manage-btn'),
                    icon: const Icon(Icons.edit_note, size: 18),
                    tooltip: 'Create / edit / delete stamps',
                    visualDensity: VisualDensity.compact,
                    onPressed: _openStampManager,
                  ),
                ],
              ),
            ),
          ),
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

/// Render metadata for one comic panel cell on the page overlay.
class _StyledCellBorder {
  const _StyledCellBorder({
    required this.id,
    required this.polygons,
    required this.borderWidth,
    required this.borderColor,
    required this.gutterEnabled,
    required this.onTop,
    this.dashed = false,
  });

  final String id;
  final List<List<Offset>> polygons;
  final double borderWidth;
  final Color borderColor;
  final bool gutterEnabled;
  final bool onTop;

  /// BorderStyle.dashed: stroke the border as dash runs instead of solid.
  final bool dashed;

  /// Layer order: 0 = on bottom (gutter off), 1 = normal (gutter on),
  /// 2 = on top (gutter off).
  int get layer => gutterEnabled ? 1 : (onTop ? 2 : 0);
}

/// Cell borders over the raster, under the same viewport transform.
class _CellOverlayPainter extends CustomPainter {
  _CellOverlayPainter(
    this.cells,
    this.vp, {
    this.selectedCellId,
    this.hoveredCellId,
    this.sidebarHoveredCellId,
    this.gizmo,
    this.draggingVertex = false,
    this.polyPts = const [],
    this.polyNearStart = false,
    this.freehandPts = const [],
    this.freehandNearStart = false,
    this.hoverPagePt,
    this.handles = const [],
    this.selRect,
  }) : super(repaint: vp);

  final List<_StyledCellBorder> cells;
  final CanvasViewport vp;
  final String? selectedCellId;
  final String? hoveredCellId;
  final String? sidebarHoveredCellId;
  final CellTransformGizmo? gizmo;
  final bool draggingVertex;

  /// In-progress custom polygon placement (page space).
  final List<Offset> polyPts;
  final bool polyNearStart;

  /// In-progress freehand cell drawing (page space).
  final List<Offset> freehandPts;
  final bool freehandNearStart;
  final Offset? hoverPagePt;

  /// Vertex handles of the cell being drag-edited outside cellEdit mode.
  final List<Offset> handles;

  /// In-progress shape-selection drag box (page space).
  final Rect? selRect;

  static Path _pathFor(List<List<Offset>> polygons) {
    final p = Path();
    for (final poly in polygons) {
      if (poly.length < 2) continue;
      p.addPolygon(poly, true);
    }
    return p;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final s = vp.scale == 0 ? 1.0 : vp.scale;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(vp.offsetX, vp.offsetY);
    if (vp.rotation != 0) canvas.rotate(vp.rotation);
    canvas.scale(s);

    if (cells.isNotEmpty) {
      final sorted = List<_StyledCellBorder>.of(cells)
        ..sort((a, b) => a.layer.compareTo(b.layer));

      // Precompute filled paths per layer so lower-layer cells clip cleanly
      // behind overlapping higher-layer cells when gutter is disabled.
      final layerPaths = <int, Path>{};
      for (final cell in sorted) {
        final cellPath = _pathFor(cell.polygons);
        final prev = layerPaths[cell.layer];
        layerPaths[cell.layer] = prev == null
            ? cellPath
            : Path.combine(PathOperation.union, prev, cellPath);
      }

      final pageBoundsPath = Path()
        ..addRect(const Rect.fromLTWH(-4096, -4096, 16384, 16384));

      for (final cell in sorted) {
        final cellPath = _pathFor(cell.polygons);
        // Combine all cells strictly above this cell's layer.
        Path? higherUnion;
        for (final entry in layerPaths.entries) {
          if (entry.key <= cell.layer) continue;
          higherUnion = higherUnion == null
              ? entry.value
              : Path.combine(PathOperation.union, higherUnion, entry.value);
        }

        canvas.save();
        if (higherUnion != null) {
          canvas.clipPath(
            Path.combine(PathOperation.difference, pageBoundsPath, higherUnion),
          );
        }
        if (cell.id == sidebarHoveredCellId) {
          canvas.drawPath(
            cellPath,
            Paint()
              ..color = const Color(0xEE1E88E5)
              ..style = PaintingStyle.stroke
              ..strokeJoin = StrokeJoin.miter
              ..strokeMiterLimit = 2.5
              ..strokeWidth = (math.max(cell.borderWidth, 2.0) + 5) / s,
          );
        } else if (cell.id == hoveredCellId && cell.id != selectedCellId) {
          canvas.drawPath(
            cellPath,
            Paint()
              ..color = const Color(0xBBFF9800)
              ..style = PaintingStyle.stroke
              ..strokeJoin = StrokeJoin.miter
              ..strokeWidth = (math.max(cell.borderWidth, 2.0) + 5) / s,
          );
        }
        if (cell.id == selectedCellId) {
          canvas.drawPath(
            cellPath,
            Paint()
              ..color = const Color(0x661E88E5)
              ..style = PaintingStyle.stroke
              ..strokeJoin = StrokeJoin.miter
              ..strokeWidth = (math.max(cell.borderWidth, 1.5) + 4) / s,
          );
        }
        if (cell.borderWidth > 0) {
          final borderPaint = Paint()
            ..color = cell.borderColor
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.miter
            ..strokeMiterLimit = 2.5
            ..strokeCap = StrokeCap.square
            ..strokeWidth = cell.borderWidth / s;
          if (cell.dashed) {
            // TS drawCellBorder parity: dash = width*3, gap = width*2.4
            // (screen space, matching the /s stroke width).
            for (final poly in cell.polygons) {
              dashClosedPolyline(
                canvas,
                borderPaint,
                poly,
                dash: math.max(cell.borderWidth * 3.0 / s, 1.0),
                gap: math.max(cell.borderWidth * 2.4 / s, 1.0),
              );
            }
          } else {
            canvas.drawPath(cellPath, borderPaint);
          }
        }
        canvas.restore();
      }
    }

    // Active Cell Move/Edit transform gizmo: dashed outer box, corner/edge
    // resize squares, top-center rotate knob, and circular vertex handles
    // (omitted on freehand & ellipse cells).
    final g = gizmo;
    if (g != null) {
      final boxPaint = Paint()
        ..color = const Color(0xCC1E88E5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5 / s;
      canvas.drawRect(g.boxRect, boxPaint);
      // Stem to rotate handle
      canvas.drawLine(g.boxRect.topCenter, g.rotateHandle, boxPaint);

      final fill = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill;
      final stroke = Paint()
        ..color = const Color(0xFF1E88E5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2 / s;

      // Resize handles (squares)
      final hs = 5 / s;
      for (final pt in g.resizeHandles.values) {
        final r = Rect.fromCenter(center: pt, width: hs * 2, height: hs * 2);
        canvas.drawRect(r, fill);
        canvas.drawRect(r, stroke);
      }

      // Rotate knob (circle with amber/blue accent)
      canvas.drawCircle(g.rotateHandle, 6.5 / s, fill);
      canvas.drawCircle(
        g.rotateHandle,
        6.5 / s,
        Paint()
          ..color = const Color(0xFFF57C00)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 / s,
      );

      // Individual vertex handles (circles directly on vertices; empty for
      // freehand & ellipse cells).
      for (final v in g.vertexHandles) {
        canvas.drawCircle(v, 5.5 / s, fill);
        canvas.drawCircle(v, 5.5 / s, stroke);
      }
    }

    // Custom polygon placement: connected segments + rubber-band preview +
    // handle on every connection point + green closeable start handle.
    if (polyPts.isNotEmpty) {
      final linePaint = Paint()
        ..color = const Color(0xFF1E88E5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2 / s;
      if (polyPts.length >= 2) {
        final path = Path()..moveTo(polyPts.first.dx, polyPts.first.dy);
        for (final p in polyPts.skip(1)) {
          path.lineTo(p.dx, p.dy);
        }
        canvas.drawPath(path, linePaint);
      }
      if (hoverPagePt != null) {
        canvas.drawLine(
          polyPts.last,
          polyNearStart ? polyPts.first : hoverPagePt!,
          Paint()
            ..color = const Color(0x881E88E5)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5 / s,
        );
      }
      final dot = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill;
      final ring = Paint()
        ..color = const Color(0xFF1E88E5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2 / s;
      for (var i = 1; i < polyPts.length; i++) {
        canvas.drawCircle(polyPts[i], 5.5 / s, dot);
        canvas.drawCircle(polyPts[i], 5.5 / s, ring);
      }
      // Start handle (free end to click and attach/finish)
      final startFill = Paint()
        ..color = polyNearStart
            ? const Color(0xFF2E7D32)
            : (polyPts.length >= 3 ? const Color(0xFFE8F5E9) : Colors.white)
        ..style = PaintingStyle.fill;
      final startRing = Paint()
        ..color = const Color(0xFF2E7D32)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5 / s;
      canvas.drawCircle(polyPts.first, (polyNearStart ? 9 : 7.5) / s, startFill);
      canvas.drawCircle(polyPts.first, (polyNearStart ? 9 : 7.5) / s, startRing);
    }

    // Freehand cell drawing: path + green start handle to close on.
    if (freehandPts.isNotEmpty) {
      if (freehandPts.length >= 2) {
        final path = Path()..moveTo(freehandPts.first.dx, freehandPts.first.dy);
        for (final p in freehandPts.skip(1)) {
          path.lineTo(p.dx, p.dy);
        }
        canvas.drawPath(
          path,
          Paint()
            ..color = const Color(0xFF1E88E5)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2 / s
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      }
      final startFill = Paint()
        ..color = freehandNearStart
            ? const Color(0xFF2E7D32)
            : const Color(0xFFE8F5E9)
        ..style = PaintingStyle.fill;
      final startRing = Paint()
        ..color = const Color(0xFF2E7D32)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5 / s;
      canvas.drawCircle(
          freehandPts.first, (freehandNearStart ? 9.5 : 8) / s, startFill);
      canvas.drawCircle(
          freehandPts.first, (freehandNearStart ? 9.5 : 8) / s, startRing);
    }

    if (handles.isNotEmpty && g == null) {
      if (draggingVertex && handles.length >= 3) {
        canvas.drawPath(
          Path()..addPolygon(handles, true),
          Paint()
            ..color = const Color(0xFF1E88E5)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2 / s,
        );
      }
      final dot = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill;
      final ring = Paint()
        ..color = const Color(0xFF1E88E5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2 / s;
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
      old.cells != cells ||
      old.selectedCellId != selectedCellId ||
      old.hoveredCellId != hoveredCellId ||
      old.sidebarHoveredCellId != sidebarHoveredCellId ||
      old.gizmo != gizmo ||
      old.draggingVertex != draggingVertex ||
      old.polyPts != polyPts ||
      old.polyNearStart != polyNearStart ||
      old.freehandPts != freehandPts ||
      old.freehandNearStart != freehandNearStart ||
      old.hoverPagePt != hoverPagePt ||
      old.handles != handles ||
      old.selRect != selRect;
}

/// Draws an [AntsPainter] under the viewport transform so marching ants track
/// the page like every other overlay (stroke widths stay screen-constant).
class _AntsHostPainter extends CustomPainter {
  _AntsHostPainter(this.vp, this.ants)
      : super(
          repaint: Listenable.merge([
            vp,
            if (ants.phaseNotifier != null) ants.phaseNotifier!,
          ]),
        );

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

/// Slice J: per-page gutter + border thickness + page-wide border color dialog.
class _PageSetupDialog extends StatefulWidget {
  const _PageSetupDialog({
    required this.gutter,
    required this.border,
    required this.borderColor,
  });

  final double gutter;
  final double border;
  final Color borderColor;

  @override
  State<_PageSetupDialog> createState() => _PageSetupDialogState();
}

class _PageSetupDialogState extends State<_PageSetupDialog> {
  late double _gutter = widget.gutter.clamp(0, 80);
  late double _border = widget.border.clamp(0, 12);
  late Color _borderColor = widget.borderColor;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('Page setup'),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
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
                      width: 110,
                      child: Text('Border: ${_border.toStringAsFixed(1)}')),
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
              const SizedBox(height: 10),
              Row(
                children: [
                  Text('Border color: ${colorName(_borderColor)}'),
                  const SizedBox(width: 8),
                  Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      color: _borderColor,
                      shape: BoxShape.circle,
                      border: Border.all(color: cs.outline),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final sw in kInkSwatches.take(12))
                    Tooltip(
                      message: 'Border color: ${sw.$1}',
                      child: InkWell(
                        key: ValueKey<String>('page-border-color-${sw.$1}'),
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => setState(() => _borderColor = sw.$2),
                        child: Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: sw.$2,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: colorToHex(_borderColor) ==
                                      colorToHex(sw.$2)
                                  ? cs.primary
                                  : cs.outlineVariant,
                              width: colorToHex(_borderColor) ==
                                      colorToHex(sw.$2)
                                  ? 2.5
                                  : 1,
                            ),
                          ),
                        ),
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
          onPressed: () =>
              Navigator.pop(context, (_gutter, _border, _borderColor)),
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

/// Result of the top-object style dialog.
class _TopStyleResult {
  const _TopStyleResult({
    required this.borderWidth,
    required this.borderColor,
    required this.onTop,
    required this.gutterEnabled,
    required this.gutterWidth,
  });

  final double borderWidth;
  final Color borderColor;
  final bool onTop;
  final bool gutterEnabled;
  final double gutterWidth;
}

/// Border / on-top / gutter dialog for balloon & text-field top objects,
/// mirroring the per-cell style dialog.
class _TopStyleDialog extends StatefulWidget {
  const _TopStyleDialog({
    required this.title,
    required this.showGutter,
    required this.borderWidth,
    required this.borderColor,
    required this.onTop,
    required this.gutterEnabled,
    required this.gutterWidth,
  });

  final String title;
  final bool showGutter;
  final double borderWidth;
  final Color borderColor;
  final bool onTop;
  final bool gutterEnabled;
  final double gutterWidth;

  @override
  State<_TopStyleDialog> createState() => _TopStyleDialogState();
}

class _TopStyleDialogState extends State<_TopStyleDialog> {
  late double _bw = widget.borderWidth;
  late Color _bc = widget.borderColor;
  late bool _onTop = widget.onTop;
  late bool _gut = widget.gutterEnabled;
  late double _gw = widget.gutterWidth;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Text('Border'),
              const SizedBox(width: 8),
              _CompactStepper(
                valueText: _bw.toStringAsFixed(1),
                decKey: const Key('top-style-border-dec'),
                incKey: const Key('top-style-border-inc'),
                decTooltip: 'Decrease border (-0.5 px)',
                incTooltip: 'Increase border (+0.5 px)',
                onDec: _bw > 0
                    ? () => setState(() => _bw = (_bw - 0.5).clamp(0, 24))
                    : null,
                onInc: _bw < 24
                    ? () => setState(() => _bw = (_bw + 0.5).clamp(0, 24))
                    : null,
              ),
              const SizedBox(width: 8),
              Tooltip(
                message: 'Border color: ${colorName(_bc)}',
                child: InkWell(
                  key: const Key('top-style-color'),
                  onTap: () async {
                    final c = await showDialog<Color>(
                      context: context,
                      builder: (context) => _InkPaletteDialog(initial: _bc),
                    );
                    if (c != null && mounted) setState(() => _bc = c);
                  },
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: _bc,
                      shape: BoxShape.circle,
                      border: Border.all(color: cs.outline),
                    ),
                  ),
                ),
              ),
            ],
          ),
          SwitchListTile(
            key: const Key('top-style-ontop'),
            value: _onTop,
            title: const Text('On top of cells'),
            onChanged: (v) => setState(() => _onTop = v),
          ),
          if (widget.showGutter) ...[
            SwitchListTile(
              key: const Key('top-style-gutter'),
              value: _gut,
              title: const Text('Gutter (inner padding)'),
              onChanged: (v) => setState(() => _gut = v),
            ),
            if (_gut)
              _CompactStepper(
                valueText: '${_gw.round()}px',
                decKey: const Key('top-style-gutter-dec'),
                incKey: const Key('top-style-gutter-inc'),
                decTooltip: 'Decrease gutter (-2 px)',
                incTooltip: 'Increase gutter (+2 px)',
                onDec: () =>
                    setState(() => _gw = (_gw - 2).clamp(0, 100).toDouble()),
                onInc: () =>
                    setState(() => _gw = (_gw + 2).clamp(0, 100).toDouble()),
              ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('top-style-apply'),
          onPressed: () => Navigator.pop(
            context,
            _TopStyleResult(
              borderWidth: _bw,
              borderColor: _bc,
              onTop: _onTop,
              gutterEnabled: _gut,
              gutterWidth: _gw,
            ),
          ),
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

class _CellStyleResult {
  const _CellStyleResult({
    required this.borderWidth,
    required this.borderColor,
    required this.gutterEnabled,
    required this.gutterWidth,
    required this.onTop,
    required this.borderStyle,
    required this.borderNibAngle,
    required this.borderTexture,
  });

  final double? borderWidth;
  final Color? borderColor;
  final bool gutterEnabled;
  final double? gutterWidth;
  final bool onTop;

  /// solid|calligraphy|jagged|dashed|none — always explicit (the dialog owns
  /// the full style choice); nib radians (calligraphy only) + texture flag.
  final String borderStyle;
  final double? borderNibAngle;
  final bool borderTexture;
}

/// Per-cell style & overlap dialog: border thickness/color overrides, gutter
/// on/off + custom gutter width, and on-top / on-bottom stacking.
class _CellStyleDialog extends StatefulWidget {
  const _CellStyleDialog({
    required this.cellId,
    required this.pageBorderWidth,
    required this.pageBorderColor,
    required this.pageGutter,
    required this.borderWidth,
    required this.borderColor,
    required this.gutterEnabled,
    required this.gutterWidth,
    required this.onTop,
    this.borderStyle,
    this.borderNibAngle,
    this.borderTexture,
  });

  final String cellId;
  final double pageBorderWidth;
  final Color pageBorderColor;
  final double pageGutter;
  final double? borderWidth;
  final Color? borderColor;
  final bool gutterEnabled;
  final double? gutterWidth;
  final bool onTop;

  /// Current line style (null = solid), calligraphy nib radians, texture flag.
  final String? borderStyle;
  final double? borderNibAngle;
  final bool? borderTexture;

  @override
  State<_CellStyleDialog> createState() => _CellStyleDialogState();
}

/// Compact `-` / `+` stepper with a tight 2px gap between the buttons and a
/// numeric readout beside them.
class _CompactStepper extends StatelessWidget {
  const _CompactStepper({
    required this.valueText,
    required this.decKey,
    required this.incKey,
    required this.decTooltip,
    required this.incTooltip,
    required this.onDec,
    required this.onInc,
    this.leadingIcon,
  });

  final String valueText;
  final Key decKey;
  final Key incKey;
  final String decTooltip;
  final String incTooltip;
  final VoidCallback? onDec;
  final VoidCallback? onInc;
  final IconData? leadingIcon;

  Widget _btn(
    BuildContext context, {
    required Key key,
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(5),
        onTap: onPressed,
        child: Container(
          width: 24,
          height: 24,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: onPressed != null
                ? cs.surfaceContainerHighest
                : cs.surfaceContainerHighest.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: cs.outlineVariant),
          ),
          child: Icon(
            icon,
            size: 14,
            color: onPressed != null
                ? cs.onSurface
                : cs.onSurface.withValues(alpha: 0.35),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (leadingIcon != null) ...[
          Icon(leadingIcon, size: 15),
          const SizedBox(width: 4),
        ],
        _btn(
          context,
          key: decKey,
          tooltip: decTooltip,
          icon: Icons.remove,
          onPressed: onDec,
        ),
        const SizedBox(width: 2),
        _btn(
          context,
          key: incKey,
          tooltip: incTooltip,
          icon: Icons.add,
          onPressed: onInc,
        ),
        const SizedBox(width: 5),
        Text(
          valueText,
          style: Theme.of(context).textTheme.labelSmall,
        ),
      ],
    );
  }
}

class _CellStyleDialogState extends State<_CellStyleDialog> {
  late bool _customWidth = widget.borderWidth != null;
  late double _width =
      (widget.borderWidth ?? widget.pageBorderWidth).clamp(0, 24);
  late bool _customColor = widget.borderColor != null;
  late Color _color = widget.borderColor ?? widget.pageBorderColor;
  late bool _gutterEnabled = widget.gutterEnabled;
  late bool _customGutterWidth = widget.gutterWidth != null;
  late double _gutterWidth =
      (widget.gutterWidth ?? widget.pageGutter).clamp(0, 200);
  late bool _onTop = widget.onTop;
  late String _style = widget.borderStyle ?? 'solid';
  late double _nib = widget.borderNibAngle ?? math.pi / 4;
  late bool _texture = widget.borderTexture ?? false;

  void _stepWidth(double delta) {
    setState(() {
      _width = (((_width + delta).clamp(0.0, 24.0)) * 2).round() / 2.0;
    });
  }

  void _stepGutter(double delta) {
    setState(() {
      _gutterWidth = (_gutterWidth + delta).clamp(0.0, 200.0).roundToDouble();
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text('Cell style — ${widget.cellId}'),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                key: const Key('cell-custom-width-switch'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Custom border thickness'),
                subtitle: Text(_customWidth
                    ? '${_width.toStringAsFixed(1)} px'
                    : 'Using page default (${widget.pageBorderWidth.toStringAsFixed(1)} px)'),
                value: _customWidth,
                onChanged: (v) => setState(() => _customWidth = v),
              ),
              if (_customWidth)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: _CompactStepper(
                    leadingIcon: Icons.line_weight,
                    valueText: '${_width.toStringAsFixed(1)} px',
                    decKey: const Key('cell-border-width-dec'),
                    incKey: const Key('cell-border-width-inc'),
                    decTooltip: 'Decrease border thickness (-0.5 px)',
                    incTooltip: 'Increase border thickness (+0.5 px)',
                    onDec: _width > 0 ? () => _stepWidth(-0.5) : null,
                    onInc: _width < 24 ? () => _stepWidth(0.5) : null,
                  ),
                ),
              const Divider(height: 16),
              SwitchListTile(
                key: const Key('cell-custom-color-switch'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Custom border color'),
                subtitle: Text(_customColor
                    ? colorName(_color)
                    : 'Using page default (${colorName(widget.pageBorderColor)})'),
                value: _customColor,
                onChanged: (v) => setState(() => _customColor = v),
              ),
              if (_customColor) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final sw in kInkSwatches.take(12))
                      Tooltip(
                        message: 'Cell border color: ${sw.$1}',
                        child: InkWell(
                          key: ValueKey<String>('cell-border-color-${sw.$1}'),
                          borderRadius: BorderRadius.circular(14),
                          onTap: () => setState(() => _color = sw.$2),
                          child: Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: sw.$2,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: colorToHex(_color) == colorToHex(sw.$2)
                                    ? cs.primary
                                    : cs.outlineVariant,
                                width: colorToHex(_color) == colorToHex(sw.$2)
                                    ? 2.5
                                    : 1,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              const Divider(height: 16),
              const Padding(
                padding: EdgeInsets.only(top: 8, bottom: 4),
                child: Text('Border line style'),
              ),
              Wrap(
                key: const Key('cell-style-picker'),
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final s in const [
                    ('solid', 'Solid'),
                    ('calligraphy', 'Calligraphy'),
                    ('jagged', 'Jagged'),
                    ('dashed', 'Dashed'),
                    ('none', 'None'),
                  ])
                    ChoiceChip(
                      key: Key('cell-style-${s.$1}'),
                      label: Text(s.$2),
                      selected: _style == s.$1,
                      onSelected: (_) => setState(() => _style = s.$1),
                    ),
                ],
              ),
              if (_style == 'calligraphy')
                Row(
                  children: [
                    const Text('Nib'),
                    Expanded(
                      child: Slider(
                        key: const Key('cell-style-nib'),
                        value: _nib.clamp(0.0, math.pi),
                        max: math.pi,
                        label: '${(_nib / math.pi * 180).round()}°',
                        onChanged: (v) => setState(() => _nib = v),
                      ),
                    ),
                    Text('${(_nib / math.pi * 180).round()}°'),
                  ],
                ),
              SwitchListTile(
                key: const Key('cell-style-texture-switch'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Textured stroke'),
                subtitle:
                    const Text('Rough hand-drawn jitter (deterministic)'),
                value: _texture,
                onChanged: (v) => setState(() => _texture = v),
              ),
              SwitchListTile(
                key: const Key('cell-gutter-switch'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Gutter'),
                subtitle: Text(_gutterEnabled
                    ? 'Other cells reform around this cell'
                    : 'Gutter off — other cells can overlap this cell'),
                value: _gutterEnabled,
                onChanged: (v) => setState(() => _gutterEnabled = v),
              ),
              if (_gutterEnabled) ...[
                SwitchListTile(
                  key: const Key('cell-custom-gutter-switch'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Custom gutter width'),
                  subtitle: Text(_customGutterWidth
                      ? '${_gutterWidth.round()} px'
                      : 'Using page default (${widget.pageGutter.round()} px)'),
                  value: _customGutterWidth,
                  onChanged: (v) => setState(() => _customGutterWidth = v),
                ),
                if (_customGutterWidth)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: _CompactStepper(
                      valueText: '${_gutterWidth.round()} px',
                      decKey: const Key('cell-gutter-width-dec'),
                      incKey: const Key('cell-gutter-width-inc'),
                      decTooltip: 'Decrease gutter (-1 px)',
                      incTooltip: 'Increase gutter (+1 px)',
                      onDec: _gutterWidth > 0 ? () => _stepGutter(-1.0) : null,
                      onInc: _gutterWidth < 200 ? () => _stepGutter(1.0) : null,
                    ),
                  ),
              ],
              if (!_gutterEnabled) ...[
                const SizedBox(height: 8),
                const Text('Overlap stacking'),
                const SizedBox(height: 6),
                SegmentedButton<bool>(
                  key: const Key('cell-stacking-segmented'),
                  segments: const [
                    ButtonSegment<bool>(
                      value: true,
                      label: Text('On top'),
                      icon: Icon(Icons.flip_to_front, size: 16),
                    ),
                    ButtonSegment<bool>(
                      value: false,
                      label: Text('On bottom'),
                      icon: Icon(Icons.flip_to_back, size: 16),
                    ),
                  ],
                  selected: {_onTop},
                  onSelectionChanged: (s) =>
                      setState(() => _onTop = s.first),
                ),
              ],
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
          onPressed: () => Navigator.pop(
            context,
            _CellStyleResult(
              borderWidth: _customWidth ? _width : null,
              borderColor: _customColor ? _color : null,
              gutterEnabled: _gutterEnabled,
              gutterWidth: (_gutterEnabled && _customGutterWidth)
                  ? _gutterWidth
                  : null,
              onTop: _onTop,
              borderStyle: _style,
              borderNibAngle: _style == 'calligraphy' ? _nib : null,
              borderTexture: _texture,
            ),
          ),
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

/// Toolbar icon per CORE_PACK tool id (GIMP-aligned, zero duplicates).
IconData toolIcon(String id) => gimpToolIcon(id);

Future<List<CellShapeDto>> loadStockTemplateShapes(String id) async {
  try {
    return await cellTemplateShapes(id: id, w: 1600, h: 2200);
  } catch (_) {
    return const [];
  }
}

/// Storage endpoint manager: supports multiple uniquely-named endpoints per
/// provider kind, per-endpoint sync/import & delete, and adding new endpoints.
/// iCloud shows its capability probe state instead of fields (AGENTS.md rule 5).
class StorageDialog extends StatefulWidget {
  const StorageDialog({super.key, required this.providers});

  final ProvidersBackend providers;

  @override
  State<StorageDialog> createState() => _StorageDialogState();
}

/// Indeterminate progress bar + status label shown during network/IO work
/// (testing an endpoint, syncing, importing, or exporting).
class _ActivityIndicator extends StatelessWidget {
  const _ActivityIndicator({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: const Key('remote-activity-indicator'),
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const LinearProgressIndicator(),
          const SizedBox(height: 6),
          Text(
            label,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// Compact collapsible HTTP trace viewer for WebDAV / Drive troubleshooting
/// (credentials are never logged by Rust).
class _TraceBox extends StatelessWidget {
  const _TraceBox({required this.lines, this.initiallyExpanded = false});

  final List<String> lines;
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    if (lines.isEmpty) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: const Key('remote-trace-box'),
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 4),
          dense: true,
          initiallyExpanded: initiallyExpanded,
          title: Text(
            'Activity trace (${lines.length})',
            style: Theme.of(context).textTheme.labelMedium,
          ),
          children: [
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 140),
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(6),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  lines.join('\n'),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                        fontSize: 11,
                      ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StorageDialogState extends State<StorageDialog> {
  List<ProviderRow> _rows = const [];
  String _active = 'local';
  String? _syncTargetId;
  bool _setAsSyncTargetOnSave = false;
  String _kind = 'local';
  String? _editingId;
  final TextEditingController _name = TextEditingController();
  final TextEditingController _url = TextEditingController();
  final TextEditingController _user = TextEditingController();
  final TextEditingController _pass = TextEditingController();
  final TextEditingController _token = TextEditingController();
  final TextEditingController _folder = TextEditingController();
  String _report = '';
  List<String> _trace = const [];
  bool _hasError = false;
  bool _busy = false;
  String _busyLabel = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _user.dispose();
    _pass.dispose();
    _token.dispose();
    _folder.dispose();
    super.dispose();
  }

  static String _kindLabel(String kind) => switch (kind) {
        'local' => 'Local folder',
        'webdav' => 'WebDAV',
        'googleDrive' => 'Google Drive',
        'iCloud' => 'iCloud Drive',
        _ => kind,
      };

  /// Deduplicated provider-type options derived from `_rows` so the Provider
  /// dropdown always has at most one item per provider kind.
  List<({String kind, String label, bool available})> _kindOptions() {
    final byKind = <String, ({String kind, String label, bool available})>{};
    for (final r in _rows) {
      byKind.putIfAbsent(
        r.kind,
        () => (
          kind: r.kind,
          label: _kindLabel(r.kind),
          available: r.available,
        ),
      );
    }
    const order = ['local', 'webdav', 'googleDrive', 'iCloud', 'sftp'];
    final out = <({String kind, String label, bool available})>[];
    for (final k in order) {
      final opt = byKind.remove(k);
      if (opt != null) out.add(opt);
    }
    out.addAll(byKind.values);
    return out;
  }

  List<ProviderRow> get _configuredEndpoints =>
      _rows.where((r) => r.configured && r.kind != 'local').toList();

  Future<void> _load() async {
    final rows = await widget.providers.list();
    final active = await widget.providers.active();
    final syncTarget = await widget.providers.syncTarget();
    if (!mounted) return;
    ProviderRow? activeRow;
    for (final r in rows) {
      if (r.id == active) {
        activeRow = r;
        break;
      }
    }
    if (activeRow == null) {
      for (final r in rows) {
        if (r.kind == active) {
          activeRow = r;
          break;
        }
      }
    }
    setState(() {
      _rows = rows;
      _active = active;
      _syncTargetId = syncTarget;
      _kind = activeRow?.kind ?? 'local';
      if (activeRow != null &&
          activeRow.configured &&
          activeRow.kind != 'local') {
        _editingId = activeRow.id;
        _setAsSyncTargetOnSave = activeRow.isSyncTarget || activeRow.id == syncTarget;
        _name.text = activeRow.name;
        _url.text = activeRow.url;
        _user.text = activeRow.user;
        _folder.text = activeRow.folder;
        _pass.clear();
        _token.clear();
      } else {
        _editingId = null;
        _setAsSyncTargetOnSave = false;
        _name.clear();
        _url.clear();
        _user.clear();
        _folder.clear();
        _pass.clear();
        _token.clear();
      }
    });
  }

  void _selectEndpoint(ProviderRow row) {
    setState(() {
      _editingId = row.id;
      _kind = row.kind;
      _setAsSyncTargetOnSave = row.isSyncTarget || row.id == _syncTargetId;
      _name.text = row.name;
      _url.text = row.url;
      _user.text = row.user;
      _folder.text = row.folder;
      _pass.clear();
      _token.clear();
      _report = '';
    });
  }

  void _startNewEndpoint() {
    final opts = _kindOptions();
    final defaultKind = _kind != 'local'
        ? _kind
        : (opts.any((o) => o.kind == 'webdav') ? 'webdav' : 'local');
    setState(() {
      _editingId = null;
      _setAsSyncTargetOnSave = false;
      _kind = defaultKind;
      _name.clear();
      _url.clear();
      _user.clear();
      _pass.clear();
      _token.clear();
      _folder.clear();
      _report = '';
    });
  }

  Future<void> _toggleSyncTarget(ProviderRow row) async {
    final clearing = row.isSyncTarget || row.id == _syncTargetId;
    final label = row.name.isEmpty ? row.label : row.name;
    setState(() {
      _busy = true;
      _busyLabel = clearing
          ? 'Clearing sync location…'
          : 'Setting "$label" as sync location & creating .books/…';
      _report = '';
      _trace = const [];
      _hasError = false;
    });
    try {
      final res = await widget.providers.setSyncTarget(
        clearing ? null : row.id,
        createBooksDir: !clearing,
      );
      if (!mounted) return;
      setState(() {
        _report = res.message;
        _trace = res.trace;
        _hasError = !res.ok;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _report = 'Sync location update failed: $e';
        _hasError = true;
      });
    }
    if (mounted) setState(() => _busy = false);
    await _load();
  }

  Future<void> _save() async {
    // UX-R3-02: refuse to activate a provider this platform can't serve.
    final opts = _kindOptions();
    bool available = true;
    for (final o in opts) {
      if (o.kind == _kind) {
        available = o.available;
        break;
      }
    }
    if (!available && _kind != 'local') {
      setState(() => _report = '$_kind is unavailable on this platform');
      return;
    }
    final trimmedName = _name.text.trim();
    if (_kind != 'local') {
      if (trimmedName.isEmpty &&
          _editingId == null &&
          _configuredEndpoints.any((r) => r.kind == _kind)) {
        setState(() =>
            _report = 'Save failed: please enter a unique endpoint name.');
        return;
      }
      if (trimmedName.isNotEmpty) {
        final dup = _configuredEndpoints.any((r) =>
            r.id != _editingId &&
            r.name.trim().toLowerCase() == trimmedName.toLowerCase());
        if (dup) {
          setState(() => _report =
              "Save failed: An endpoint named '$trimmedName' already exists; choose a unique name");
          return;
        }
      }
    }
    setState(() {
      _busy = true;
      _busyLabel = _kind == 'local'
          ? 'Activating local folder…'
          : 'Testing connection to ${_kindLabel(_kind)}…';
      _report = '';
      _trace = const [];
      _hasError = false;
    });
    try {
      String? testMsg;
      if (_kind != 'local') {
        final test = await widget.providers.testConnection(
          _kind,
          id: _editingId ?? '',
          name: trimmedName,
          url: _url.text,
          user: _user.text,
          pass: _pass.text,
          token: _token.text,
          folder: _folder.text,
        );
        if (!mounted) return;
        if (!test.ok) {
          setState(() {
            _report = 'Connection test failed: ${test.message}';
            _trace = test.trace;
            _hasError = true;
            _busy = false;
          });
          return;
        }
        testMsg = test.message;
        setState(() {
          _busyLabel = 'Saving endpoint…';
          _trace = test.trace;
        });
      }
      await widget.providers.configure(
        _kind,
        id: _editingId ?? '',
        name: trimmedName,
        url: _url.text,
        user: _user.text,
        pass: _pass.text,
        token: _token.text,
        folder: _folder.text,
      );
      if (!mounted) return;
      String? syncNote;
      if (_kind != 'local' && _setAsSyncTargetOnSave) {
        final savedId = await widget.providers.active();
        if (!mounted) return;
        setState(() => _busyLabel = 'Creating .books/ sync folder…');
        final sr = await widget.providers.setSyncTarget(
          savedId,
          createBooksDir: true,
        );
        if (!mounted) return;
        if (sr.trace.isNotEmpty) {
          _trace = [..._trace, ...sr.trace];
        }
        if (!sr.ok) {
          setState(() {
            _report = 'Saved endpoint, but sync setup failed: ${sr.message}';
            _hasError = true;
          });
          setState(() => _busy = false);
          await _load();
          return;
        }
        syncNote = '.books/ sync location ready';
      } else if (_editingId != null &&
          _editingId == _syncTargetId &&
          !_setAsSyncTargetOnSave) {
        await widget.providers.setSyncTarget(null, createBooksDir: false);
      }
      final label = trimmedName.isEmpty ? _kind : trimmedName;
      final extra = [
        if (testMsg != null && testMsg.isNotEmpty) testMsg,
        ?syncNote,
      ].join(' · ');
      setState(() {
        _report = extra.isNotEmpty
            ? 'Saved and activated: $label ($extra)'
            : 'Saved and activated: $label';
        _hasError = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _report = 'Save failed: $e';
        _hasError = true;
      });
    }
    if (mounted) setState(() => _busy = false);
    await _load();
  }

  Future<void> _test() async {
    setState(() {
      _busy = true;
      _busyLabel = 'Testing connection to ${_kindLabel(_kind)}…';
      _report = '';
      _trace = const [];
      _hasError = false;
    });
    try {
      final res = await widget.providers.testConnection(
        _kind,
        id: _editingId ?? '',
        name: _name.text.trim(),
        url: _url.text,
        user: _user.text,
        pass: _pass.text,
        token: _token.text,
        folder: _folder.text,
      );
      if (!mounted) return;
      setState(() {
        _report = res.ok
            ? 'Connection OK: ${res.message}'
            : 'Connection test failed: ${res.message}';
        _trace = res.trace;
        _hasError = !res.ok;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _report = 'Connection test failed: $e';
        _hasError = true;
      });
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _sync({String? endpointId}) async {
    final target = endpointId ?? _editingId;
    final row = _rows.where((r) => r.id == target).firstOrNull;
    final label = row?.label ?? _kindLabel(_kind);
    setState(() {
      _busy = true;
      _busyLabel = 'Syncing with $label…';
      _report = '';
      _trace = const [];
      _hasError = false;
    });
    try {
      final r = await widget.providers.sync(
        kind: (target != null && target != 'local') ? target : null,
      );
      if (!mounted) return;
      setState(() {
        _report = 'Synced: pushed ${r.pushed}, pulled ${r.pulled}'
            '${r.conflicts.isEmpty ? '' : ', conflicts ${r.conflicts.join(", ")}'}'
            '${r.errors.isEmpty ? '' : ', errors ${r.errors.join(", ")}'}';
        _trace = r.trace;
        _hasError = r.errors.isNotEmpty;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _report = 'Sync failed: $e';
        _hasError = true;
      });
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _deleteEndpoint(String id) async {
    setState(() {
      _busy = true;
      _busyLabel = 'Deleting endpoint…';
    });
    try {
      await widget.providers.deleteEndpoint(id);
      if (!mounted) return;
      setState(() {
        _report = 'Deleted endpoint';
        _trace = const [];
        _hasError = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _report = 'Delete failed: $e';
        _hasError = true;
      });
    }
    if (mounted) setState(() => _busy = false);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final kindOpts = _kindOptions();
    final configured = _configuredEndpoints;
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('Storage providers'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Configured endpoints',
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                  TextButton.icon(
                    key: const Key('storage-new-endpoint-btn'),
                    onPressed: _busy ? null : _startNewEndpoint,
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('New endpoint'),
                  ),
                ],
              ),
              if (configured.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    'No remote endpoints yet — choose a provider below to add one.',
                    style: theme.textTheme.bodySmall,
                  ),
                )
              else
                Column(
                  children: [
                    for (final r in configured)
                      Container(
                        key: Key('storage-endpoint-${r.id}'),
                        margin: const EdgeInsets.only(bottom: 4),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: _editingId == r.id
                                ? theme.colorScheme.primary
                                : theme.dividerColor,
                            width: _editingId == r.id ? 1.5 : 1,
                          ),
                        ),
                        child: ListTile(
                          dense: true,
                          selected: _editingId == r.id,
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '${r.name.isEmpty ? r.label : r.name}'
                                  '${r.id == _active ? ' (active)' : ''}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (r.isSyncTarget || r.id == _syncTargetId)
                                Container(
                                  margin: const EdgeInsets.only(left: 6),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.primaryContainer,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    'Sync location',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color:
                                          theme.colorScheme.onPrimaryContainer,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          subtitle: Text(
                            '${_kindLabel(r.kind)}'
                            '${r.url.isNotEmpty ? ' · ${r.url}' : ''}'
                            '${r.folder.isNotEmpty ? ' · folder ${r.folder}' : ''}',
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: _busy ? null : () => _selectEndpoint(r),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                key: Key('storage-sync-target-${r.id}'),
                                icon: Icon(
                                  (r.isSyncTarget || r.id == _syncTargetId)
                                      ? Icons.cloud_done
                                      : Icons.cloud_done_outlined,
                                  size: 18,
                                  color:
                                      (r.isSyncTarget || r.id == _syncTargetId)
                                          ? theme.colorScheme.primary
                                          : null,
                                ),
                                tooltip: (r.isSyncTarget ||
                                        r.id == _syncTargetId)
                                    ? 'Clear as sync location'
                                    : 'Designate as sync location (.books/)',
                                onPressed: _busy
                                    ? null
                                    : () => _toggleSyncTarget(r),
                              ),
                              IconButton(
                                key: Key('storage-sync-${r.id}'),
                                icon: const Icon(Icons.sync, size: 18),
                                tooltip:
                                    'Sync / import ${r.name.isEmpty ? r.label : r.name}',
                                onPressed: _busy
                                    ? null
                                    : () => _sync(endpointId: r.id),
                              ),
                              IconButton(
                                key: Key('storage-delete-${r.id}'),
                                icon:
                                    const Icon(Icons.delete_outline, size: 18),
                                tooltip:
                                    'Delete ${r.name.isEmpty ? r.label : r.name}',
                                onPressed: _busy
                                    ? null
                                    : () => _deleteEndpoint(r.id),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              const Divider(height: 16),
              DropdownButtonFormField<String>(
                value: kindOpts.any((o) => o.kind == _kind) ? _kind : 'local',
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Provider'),
                items: [
                  for (final o in kindOpts)
                    DropdownMenuItem(
                      // UX-R3-02: unavailable providers stay selectable for
                      // viewing but cannot be saved/activated.
                      enabled: o.available || o.kind == 'local',
                      value: o.kind,
                      child: Text(
                        '${o.label}'
                        '${o.kind == 'local' && _active == 'local' ? ' (active)' : ''}'
                        '${o.available || o.kind == 'local' ? '' : ' [unavailable]'}',
                      ),
                    ),
                ],
                onChanged: (v) {
                  final next = v ?? 'local';
                  setState(() {
                    _kind = next;
                    if (_editingId != null) {
                      final cur = _rows
                          .where((r) => r.id == _editingId)
                          .firstOrNull;
                      if (cur == null || cur.kind != next) {
                        _editingId = null;
                        _name.clear();
                        _url.clear();
                        _user.clear();
                        _pass.clear();
                        _token.clear();
                        _folder.clear();
                      }
                    }
                  });
                },
              ),
              if (_kind != 'local')
                TextField(
                  key: const Key('storage-name-field'),
                  controller: _name,
                  textInputAction: TextInputAction.next,
                  onSubmitted: (_) {
                    if (!_busy) _save();
                  },
                  decoration: const InputDecoration(
                    labelText: 'Endpoint name (unique)',
                    hintText: 'e.g. Home NAS, Work Drive',
                  ),
                ),
              if (_kind == 'webdav' || _kind == 'sftp') ...[
                TextField(
                  controller: _url,
                  textInputAction: TextInputAction.next,
                  onSubmitted: (_) {
                    if (!_busy) _save();
                  },
                  decoration: InputDecoration(
                    labelText: 'URL',
                    hintText: _kind == 'sftp'
                        ? 'sftp://host:22/path — bare host[:port] also works'
                        : 'https://nas.example/dav or dav://192.168.1.203:30035',
                  ),
                ),
                TextField(
                  controller: _user,
                  textInputAction: TextInputAction.next,
                  onSubmitted: (_) {
                    if (!_busy) _save();
                  },
                  decoration: const InputDecoration(labelText: 'User'),
                ),
                TextField(
                  controller: _pass,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) {
                    if (!_busy) _save();
                  },
                  decoration: InputDecoration(
                    labelText: 'Password',
                    helperText: _editingId != null
                        ? 'Leave blank to keep saved password'
                        : null,
                  ),
                  obscureText: true,
                ),
              ],
              if (_kind == 'googleDrive') ...[
                TextField(
                  controller: _token,
                  textInputAction: TextInputAction.next,
                  onSubmitted: (_) {
                    if (!_busy) _save();
                  },
                  decoration: InputDecoration(
                    labelText: 'Access token',
                    helperText: _editingId != null
                        ? 'Leave blank to keep saved token'
                        : 'OAuth consent flow deferred; paste a token',
                  ),
                  obscureText: true,
                ),
                TextField(
                  controller: _folder,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) {
                    if (!_busy) _save();
                  },
                  decoration: const InputDecoration(labelText: 'Folder id'),
                ),
              ],
              if (_kind == 'webdav' || _kind == 'googleDrive' || _kind == 'sftp')
                CheckboxListTile(
                  key: const Key('storage-use-sync-target-checkbox'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _setAsSyncTargetOnSave,
                  onChanged: _busy
                      ? null
                      : (v) => setState(
                          () => _setAsSyncTargetOnSave = v ?? false),
                  title: const Text('Use as book sync location (.books/)'),
                ),
              if (_kind == 'iCloud')
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'iCloud Drive syncs through the native iOS shell (CloudKit). '
                    'On this platform the provider reports unavailable.',
                  ),
                ),
              if (_kind == 'local')
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text('Books live in the local library folder.'),
                ),
              if (_busy) _ActivityIndicator(label: _busyLabel),
              if (_report.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _report,
                    style: _hasError
                        ? TextStyle(color: theme.colorScheme.error)
                        : null,
                  ),
                ),
              if (_trace.isNotEmpty)
                _TraceBox(lines: _trace, initiallyExpanded: _hasError),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
        if (_kind != 'local')
          OutlinedButton(
            key: const Key('storage-test-btn'),
            onPressed: _busy ? null : _test,
            child: const Text('Test'),
          ),
        OutlinedButton(
          onPressed: _busy ? null : () => _sync(),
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

/// Import / pull books from a chosen named storage endpoint.
class _ImportDialog extends StatefulWidget {
  const _ImportDialog({required this.providers});

  final ProvidersBackend providers;

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  List<ProviderRow> _endpoints = const [];
  String? _selectedId;
  String _report = '';
  List<String> _trace = const [];
  bool _hasError = false;
  bool _busy = false;
  String _busyLabel = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = await widget.providers.list();
    final active = await widget.providers.active();
    if (!mounted) return;
    final configured =
        rows.where((r) => r.configured && r.kind != 'local').toList();
    String? next = _selectedId;
    if (next == null || !configured.any((r) => r.id == next)) {
      if (configured.any((r) => r.id == active)) {
        next = active;
      } else if (configured.isNotEmpty) {
        next = configured.first.id;
      } else {
        next = null;
      }
    }
    setState(() {
      _endpoints = configured;
      _selectedId = next;
    });
  }

  Future<void> _runImport() async {
    final id = _selectedId;
    if (id == null) return;
    final row = _endpoints.where((e) => e.id == id).firstOrNull;
    final label = row?.label ?? id;
    setState(() {
      _busy = true;
      _busyLabel = 'Importing from $label…';
      _report = '';
      _trace = const [];
      _hasError = false;
    });
    try {
      final r = await widget.providers.sync(kind: id);
      if (!mounted) return;
      setState(() {
        _report = r.errors.isEmpty
            ? 'Imported from $label: pulled ${r.pulled}, pushed ${r.pushed}'
                '${r.conflicts.isEmpty ? '' : ', conflicts ${r.conflicts.join(", ")}'}'
            : 'Import errors: ${r.errors.join(", ")}';
        _trace = r.trace;
        _hasError = r.errors.isNotEmpty;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _report = 'Import failed: $e';
        _hasError = true;
      });
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final selected =
        _endpoints.where((r) => r.id == _selectedId).firstOrNull;
    return AlertDialog(
      title: const Text('Import from endpoint'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: _endpoints.isEmpty
                      ? const Text(
                          'No remote endpoints configured yet. '
                          'Click the gear icon to add one.',
                        )
                      : DropdownButtonFormField<String>(
                          key: const Key('import-endpoint-dropdown'),
                          value: _selectedId,
                          isExpanded: true,
                          decoration:
                              const InputDecoration(labelText: 'Endpoint'),
                          items: [
                            for (final r in _endpoints)
                              DropdownMenuItem(
                                value: r.id,
                                child: Text(
                                  '${r.label}${r.available ? '' : ' [unavailable]'}',
                                ),
                              ),
                          ],
                          onChanged: (v) => setState(() => _selectedId = v),
                        ),
                ),
                IconButton(
                  icon: const Icon(Icons.settings),
                  tooltip: 'Storage providers',
                  onPressed: _busy
                      ? null
                      : () async {
                          await showDialog<void>(
                            context: context,
                            builder: (_) =>
                                StorageDialog(providers: widget.providers),
                          );
                          await _load();
                        },
                ),
              ],
            ),
            if (selected != null &&
                (selected.url.isNotEmpty || selected.folder.isNotEmpty))
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  selected.url.isNotEmpty
                      ? selected.url
                      : 'Folder: ${selected.folder}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            if (_busy) _ActivityIndicator(label: _busyLabel),
            if (_report.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _report,
                  style: _hasError
                      ? TextStyle(color: Theme.of(context).colorScheme.error)
                      : null,
                ),
              ),
            if (_trace.isNotEmpty)
              _TraceBox(lines: _trace, initiallyExpanded: _hasError),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
        FilledButton(
          key: const Key('import-confirm-btn'),
          onPressed: (_busy || _selectedId == null) ? null : _runImport,
          child: const Text('Import / Sync'),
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
    required this.library,
    required this.exportBackend,
    required this.shareBackend,
    required this.providers,
  });

  final BookMetaDto book;
  final String pageId;
  final LibraryBackend library;
  final ExportBackend exportBackend;
  final ShareBackend shareBackend;
  final ProvidersBackend providers;

  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  String _scope = 'page'; // 'page' | 'book'
  String _format = 'png';
  bool _paper = true;
  bool _bleed = false;
  double _quality = 92;
  String _dest = 'local';
  List<ProviderRow> _rows = const [];
  String _report = '';
  List<String> _trace = const [];
  bool _hasError = false;
  Uri? _exportedUri;
  bool _busy = false;
  String _busyLabel = '';

  @override
  void initState() {
    super.initState();
    widget.providers.list().then((rows) {
      if (mounted) setState(() => _rows = rows);
    });
  }

  /// File extension for the library rel path — the webtoon strip is a PNG.
  String get _ext => _format == 'webtoon' ? 'png' : _format;

  Future<void> _save() async {
    final destRow = _rows.where((e) => e.id == _dest).firstOrNull;
    final destLabel = (destRow != null && destRow.name.isNotEmpty)
        ? destRow.label
        : _dest;
    setState(() {
      _busy = true;
      _busyLabel = _dest == 'local'
          ? 'Saving export…'
          : 'Exporting & uploading to $destLabel…';
      _exportedUri = null;
      _report = '';
      _trace = const [];
      _hasError = false;
    });
    try {
      // UX-R3-02/BUG-R3-05: exports land in the user's library (exports/),
      // reachable from a file manager on every platform; remote destinations
      // upload just the exported file via bookPrefix: rel so exports stay fast.
      final rel = _scope == 'book'
          ? 'exports/${widget.book.id}-book.$_ext'
          : 'exports/${widget.book.id}-${widget.pageId}.$_ext';
      if (_scope == 'book') {
        await widget.exportBackend.saveBook(widget.book.id, _format,
            _quality.round(), rel,
            paper: _paper, bleed: _bleed);
      } else {
        await widget.exportBackend.save(widget.book.id, widget.pageId,
            _format, _quality.round(), rel,
            paper: _paper, bleed: _bleed);
      }
      final root = await widget.library.root();
      if (_dest == 'local') {
        final uri = exportDestinationUri(
          dest: 'local',
          libraryRoot: root,
          rows: _rows,
        );
        if (!mounted) return;
        setState(() {
          _exportedUri = uri;
          _report = 'Saved to library: $rel';
        });
      } else {
        final r = await widget.providers.sync(bookPrefix: rel, kind: _dest);
        if (!mounted) return;
        final uri = r.errors.isEmpty
            ? (exportDestinationUri(
                    dest: _dest, libraryRoot: root, rows: _rows) ??
                exportDestinationUri(
                    dest: 'local', libraryRoot: root, rows: _rows))
            : null;
        setState(() {
          _exportedUri = uri;
          _report = r.errors.isEmpty
              ? 'Synced $destLabel: pushed ${r.pushed}, pulled ${r.pulled}'
              : 'Sync errors: ${r.errors.join(", ")}';
          _trace = r.trace;
          _hasError = r.errors.isNotEmpty;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _report = 'Export failed: $e';
        _hasError = true;
      });
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _openExportedLocation() async {
    final uri = _exportedUri;
    if (uri == null) return;
    final ok = await widget.shareBackend.openLocation(uri);
    if (!mounted || ok) return;
    setState(() => _report = 'Could not open location: $uri');
  }

  Future<void> _email() async {
    if (!widget.shareBackend.isSupported) {
      setState(() => _report = kEmailUnsupportedMessage);
      return;
    }
    setState(() {
      _busy = true;
      _busyLabel = 'Preparing export for share…';
      _report = '';
      _hasError = false;
    });
    try {
      final f = _scope == 'book'
          ? await widget.exportBackend.exportBook(widget.book.id, _format,
              _quality.round(),
              paper: _paper, bleed: _bleed)
          : await widget.exportBackend.export(widget.book.id, widget.pageId,
              _format, _quality.round(),
              paper: _paper, bleed: _bleed);
      final path = await writeTempExport(f);
      try {
        await widget.shareBackend.share(
            path, f.mime, 'Sketchist export: ${widget.book.title}');
      } finally {
        await cleanupTempExport(path);
      }
      if (!mounted) return;
      setState(() => _report = 'Handed to share sheet: $path');
    } on UnimplementedError {
      if (!mounted) return;
      setState(() => _report = kEmailUnsupportedMessage);
    } catch (e) {
      if (!mounted) return;
      setState(() => _report = 'Email failed: $e');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_scope == 'book' ? 'Export book' : 'Export page'),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
            Row(
              children: [
                const Text('Scope'),
                const SizedBox(width: 8),
                for (final s in const [
                  ('page', 'Page'),
                  ('book', 'Whole book'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      key: Key('export-scope-${s.$1}'),
                      label: Text(s.$2),
                      selected: _scope == s.$1,
                      onSelected: (_) => setState(() {
                        _scope = s.$1;
                        // Keep the format valid for the scope.
                        if (_scope == 'book' &&
                            !const ['pdf', 'cbz', 'webtoon'].contains(_format)) {
                          _format = 'pdf';
                        }
                        if (_scope == 'page' &&
                            (_format == 'cbz' || _format == 'webtoon')) {
                          _format = 'pdf';
                        }
                      }),
                    ),
                  ),
              ],
            ),
            for (final f in _scope == 'book'
                ? const ['pdf', 'cbz', 'webtoon']
                : const ['png', 'svg', 'pdf'])
              RadioListTile<String>(
                key: Key('export-format-$f'),
                value: f,
                groupValue: _format,
                title: Text(switch (f) {
                  'cbz' => 'CBZ (comic book archive)',
                  'webtoon' => 'WEBTOON (vertical strip)',
                  _ => f.toUpperCase(),
                }),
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
            // CBZ stores full-size page PNGs and the webtoon strip is a
            // fixed 1080px stack — quality (a PDF raster scale) does not
            // apply to either.
            if (!(_scope == 'book' &&
                (_format == 'cbz' || _format == 'webtoon')))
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
                    value: _rows.any((r) => r.id == _dest) || _dest == 'local'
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
                            value: r.id,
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
                  onPressed: () async {
                    await showDialog<void>(
                      context: context,
                      builder: (_) =>
                          StorageDialog(providers: widget.providers),
                    );
                    final rows = await widget.providers.list();
                    if (mounted) {
                      setState(() {
                        _rows = rows;
                        if (_dest != 'local' &&
                            !_rows.any((r) => r.id == _dest)) {
                          _dest = 'local';
                        }
                      });
                    }
                  },
                ),
              ],
            ),
            if (_busy) _ActivityIndicator(label: _busyLabel),
            if (_report.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _report,
                  style: _hasError
                      ? TextStyle(color: Theme.of(context).colorScheme.error)
                      : null,
                ),
              ),
            if (_trace.isNotEmpty)
              _TraceBox(lines: _trace, initiallyExpanded: _hasError),
            ],
          ),
        ),
      ),
      actions: [
        IconButton(
          key: const Key('export-open-location-btn'),
          icon: Icon(
            Icons.folder_open,
            color: _exportedUri != null
                ? Theme.of(context).colorScheme.primary
                : null,
          ),
          tooltip: _exportedUri == null
              ? 'Open export location (export first)'
              : 'Open ${_exportedUri!.scheme == 'file' ? _exportedUri!.toFilePath() : _exportedUri.toString()}',
          onPressed:
              (_busy || _exportedUri == null) ? null : _openExportedLocation,
        ),
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
        if (widget.shareBackend.isSupported)
          OutlinedButton(
            onPressed: _busy ? null : _email,
            child: const Text('Email'),
          )
        else
          Tooltip(
            message: kEmailUnsupportedMessage,
            child: GestureDetector(
              key: const Key('export-email-disabled-tap'),
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _report = kEmailUnsupportedMessage),
              child: const IgnorePointer(
                child: OutlinedButton(
                  onPressed: null,
                  child: Text('Email'),
                ),
              ),
            ),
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

/// Slice H help popup: input settings + current shortcut table + rebind.
class _HelpDialog extends StatefulWidget {
  const _HelpDialog({
    required this.shortcuts,
    required this.stylusOnly,
    required this.onStylusOnlyChanged,
    required this.onRebind,
  });

  final Map<String, ShortcutBinding> shortcuts;
  final bool stylusOnly;
  final Future<void> Function(bool) onStylusOnlyChanged;
  final Future<void> Function() onRebind;

  @override
  State<_HelpDialog> createState() => _HelpDialogState();
}

class _HelpDialogState extends State<_HelpDialog> {
  late bool _stylusOnly = widget.stylusOnly;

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
              Text(
                'Touch & stylus',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              SwitchListTile(
                key: const Key('stylus-only-toggle'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Stylus only (palm rejection)'),
                subtitle: Text(
                  _stylusOnly
                      ? 'Only stylus/Apple Pencil draws; 1 or 2 fingers pan & zoom.'
                      : '1 finger or stylus draws; 2 fingers pan & pinch-zoom.',
                ),
                value: _stylusOnly,
                onChanged: (v) {
                  setState(() => _stylusOnly = v);
                  widget.onStylusOnlyChanged(v);
                },
              ),
              const Divider(height: 24),
              for (final d in kShortcuts)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(child: Text(d.label)),
                      Text(
                        widget.shortcuts[d.action]?.display ?? d.def.display,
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
            widget.onRebind();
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

String colorToHex(Color c) {
  final r = (c.r * 255).round().clamp(0, 255);
  final g = (c.g * 255).round().clamp(0, 255);
  final b = (c.b * 255).round().clamp(0, 255);
  final v = (r << 16) | (g << 8) | b;
  return '#${v.toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

Color parseHexColor(
  String? raw, {
  Color fallback = const Color(0xFF101014),
}) {
  if (raw == null) return fallback;
  final s = raw.trim().replaceFirst('#', '');
  if (s.length != 6) return fallback;
  final rgb = int.tryParse(s, radix: 16);
  if (rgb == null) return fallback;
  return Color(0xFF000000 | rgb);
}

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

/// The editor-boot prewarm field: a real (invisible, focus-grabbing)
/// `TextField` styled like the inline editor's, mounted for a few frames so
/// debug-mode JIT compiles Material's text-input path — and the engine warms
/// its first non-system-font shaping — before any user interaction. Without
/// it, the app's FIRST inline edit paid one ~8.5s build-phase frame (Quadro
/// M2200 box, 2026-12-16 repro); every later field was instant.
class _TextEditingPrewarmField extends StatelessWidget {
  const _TextEditingPrewarmField();

  @override
  Widget build(BuildContext context) {
    return TextField(
      autofocus: true,
      expands: true,
      minLines: null,
      maxLines: null,
      style: const TextStyle(
        fontFamily: 'Comic Neue',
        height: 1.15,
      ),
      decoration: const InputDecoration(border: InputBorder.none),
    );
  }
}
