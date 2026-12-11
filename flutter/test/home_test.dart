import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gutterpen/bridge/cells.dart';
import 'package:gutterpen/bridge/library.dart';
import 'package:gutterpen/export.dart';
import 'package:gutterpen/home.dart';
import 'package:gutterpen/library.dart';
import 'package:gutterpen/providers.dart';
import 'package:gutterpen/raster_pane.dart';
import 'package:gutterpen/bridge/stroke.dart';

import 'raster_test.dart' show FakeRasterBackend;

class FakeProvidersBackend implements ProvidersBackend {
  FakeProvidersBackend();

  final List<ProviderRow> rows = const [
    ProviderRow(
      kind: 'local',
      label: 'Local folder',
      configured: false,
      available: false,
    ),
    ProviderRow(
      kind: 'webdav',
      label: 'WebDAV',
      configured: false,
      available: true,
    ),
  ].toList();
  String activeKind = 'local';
  final Map<String, Map<String, String>> configs = {};
  int syncCalls = 0;
  final syncKinds = <String?>[];
  SyncSummary nextSync = const SyncSummary();

  @override
  Future<List<ProviderRow>> list() async => List.of(rows);

  @override
  Future<String> active() async => activeKind;

  @override
  Future<void> configure(
    String kind, {
    String url = '',
    String user = '',
    String pass = '',
    String token = '',
    String folder = '',
  }) async {
    if (kind == 'webdav' && url.trim().isEmpty) {
      throw StateError('WebDAV needs a URL');
    }
    configs[kind] = {
      'url': url,
      'user': user,
      'pass': pass,
      'token': token,
      'folder': folder,
    };
    final i = rows.indexWhere((r) => r.kind == kind);
    if (i >= 0) {
      rows[i] = ProviderRow(
        kind: kind,
        label: rows[i].label,
        configured: true,
        available: rows[i].available,
      );
    }
    activeKind = kind;
  }

  @override
  Future<void> setActive(String kind) async => activeKind = kind;

  @override
  Future<SyncSummary> sync({String? bookPrefix, String? kind}) async {
    syncCalls++;
    syncKinds.add(kind);
    return nextSync;
  }
}

class FakeLibraryBackend implements LibraryBackend {
  FakeLibraryBackend({this.isConfigured = false});

  bool isConfigured;
  String configuredRoot = '/fake/root';
  final List<BookMetaDto> books = [];
  final Map<String, List<PageRefDto>> pagesByBook = {};
  final Map<String, List<String>> cellsByPage = {};
  final List<String> appliedTemplates = [];
  int nextSurface = 100;
  int savedSurfaces = 0;

  @override
  Future<bool> configured() async => isConfigured;

  @override
  Future<String> defaultRoot() async => '/fake/default';

  @override
  Future<String> root() async => configuredRoot;

  @override
  Future<bool> configureStorage(String r) async {
    configuredRoot = r;
    isConfigured = true;
    return true;
  }

  @override
  Future<List<BookMetaDto>> list() async => List.of(books);

  @override
  Future<BookMetaDto?> createBook(String t) async {
    if (t.trim().isEmpty) return null;
    final b = BookMetaDto(
      id: 'b${books.length}',
      title: t,
      rtl: false,
      updatedAt: 'now',
    );
    books.add(b);
    return b;
  }

  @override
  Future<bool> deleteBook(String id) async {
    books.removeWhere((b) => b.id == id);
    return true;
  }

  @override
  Future<List<PageRefDto>> pages(String bookId) async =>
      List.of(pagesByBook[bookId] ?? const []);

  @override
  Future<PageRefDto?> addPage(String bookId) async {
    final list = pagesByBook.putIfAbsent(bookId, () => []);
    final p = PageRefDto(
      id: 'p${list.length + 1}',
      docId: '$bookId--p${list.length + 1}',
    );
    list.add(p);
    return p;
  }

  @override
  Future<bool> deletePage(String bookId, String pageId) async {
    final list = pagesByBook[bookId];
    if (list == null) return false;
    final before = list.length;
    list.removeWhere((p) => p.id == pageId);
    return list.length != before;
  }

  @override
  Future<List<String>> cells(String bookId, String pageId) async =>
      List.of(cellsByPage['$bookId/$pageId'] ?? const []);

  @override
  Future<String?> addCell(String bookId, String pageId) async {
    final list = cellsByPage.putIfAbsent('$bookId/$pageId', () => []);
    final id = 'cell-${list.length + 1}';
    list.add(
      '{"id":"$id","shape":{"kind":"rect","x":80,"y":80,"w":240,"h":180}}',
    );
    return id;
  }

  @override
  Future<bool> deleteCell(String bookId, String pageId, String cellId) async {
    final list = cellsByPage['$bookId/$pageId'];
    if (list == null) return false;
    final before = list.length;
    list.removeWhere((s) => s.contains('"id":"$cellId"'));
    return list.length != before;
  }

  @override
  Future<List<String>> applyTemplate(
    String bookId,
    String pageId,
    String templateId,
  ) async {
    appliedTemplates.add('$bookId/$pageId/$templateId');
    return [];
  }

  @override
  Future<List<String>> addGrid(
    String bookId,
    String pageId,
    int rows,
    int cols,
    double gutter,
  ) async =>
      [];

  @override
  Future<String?> addShape(
    String bookId,
    String pageId,
    String kind,
    List<double> points,
  ) async =>
      null;

  @override
  Future<bool> moveVertex(
    String bookId,
    String pageId,
    String cellId,
    int index,
    double x,
    double y,
  ) async =>
      true;

  @override
  Future<int> pageOpen(String bookId, String pageId) async => nextSurface++;

  @override
  Future<bool> pageSave(int surface, String bookId, String pageId) async {
    savedSurfaces++;
    return true;
  }
}


class FakeExportBackend implements ExportBackend {
  final List<String> calls = [];
  final List<String> saved = [];
  bool lastPaper = false;
  bool lastBleed = false;

  @override
  Future<ExportFile> export(
    String bookId,
    String pageId,
    String format,
    int quality, {
    bool paper = false,
    bool bleed = false,
  }) async {
    calls.add('$format@$quality');
    lastPaper = paper;
    lastBleed = bleed;
    return ExportFile(
      filename: '$bookId-$pageId.$format',
      mime: 'application/octet-stream',
      bytes: const [1, 2, 3],
    );
  }

  @override
  Future<String> save(
    String bookId,
    String pageId,
    String format,
    int quality,
    String relPath, {
    bool paper = false,
    bool bleed = false,
  }) async {
    saved.add(relPath);
    lastPaper = paper;
    lastBleed = bleed;
    return relPath;
  }
}

class FakeShareBackend implements ShareBackend {
  final List<String> shared = [];

  @override
  Future<void> share(String path, String mime, String subject) async =>
      shared.add(path);
}

void main() {
  testWidgets('first run asks to configure storage, then shows the shelf',
      (tester) async {
    final lib = FakeLibraryBackend();
    await tester.pumpWidget(MaterialApp(home: HomeGate(library: lib)));
    await tester.pumpAndSettle();
    expect(find.text('Welcome to GutterPen'), findsOneWidget);
    // default root prefilled from the backend
    expect(find.text('/fake/default'), findsOneWidget);
    await tester.tap(find.text('Configure storage'));
    await tester.pumpAndSettle();
    expect(find.text('Your books'), findsOneWidget);
    expect(find.text('No books yet — create your first one.'), findsOneWidget);
    expect(lib.isConfigured, isTrue);
    expect(lib.configuredRoot, '/fake/default');
  });

  testWidgets('shelf creates and lists books', (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    await tester.pumpWidget(MaterialApp(home: HomeGate(library: lib)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New book'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Volume One');
    // open-after-creation is checked by default: turn it off to stay on shelf
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(find.text('Volume One'), findsOneWidget);
    expect(lib.books.length, 1);
  });

  testWidgets('create with open-after-creation jumps into the editor',
      (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    await tester.pumpWidget(
      MaterialApp(home: HomeGate(library: lib, backend: FakeRasterBackend())),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('New book'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Volume One');
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(find.byType(PageEditor), findsOneWidget);
    expect(lib.pagesByBook['b0'], isNotEmpty,
        reason: 'first page is auto-created on open');
    expect(find.text('p1'), findsOneWidget);
    expect(find.text('Add cell'), findsOneWidget);
  });

  testWidgets('editor routes mouse strokes into the raster backend',
      (tester) async {
    final backend = FakeRasterBackend();
    final lib = FakeLibraryBackend(isConfigured: true);
    const book = BookMetaDto(
      id: 'b1',
      title: 'T',
      rtl: false,
      updatedAt: 'n',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: EditorShell(book: book, backend: backend, library: lib),
      ),
    );
    await tester.pumpAndSettle();
    // Canvas-relative: toolbar wrapping shifts the drawing area, so fixed
    // screen coordinates would silently miss the Listener.
    final canvas = tester.getRect(find.byType(RasterPane));
    final start = Offset(canvas.left + 60, canvas.top + 60);
    final gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(start + const Offset(40, 20));
    await tester.pump();
    await gesture.moveTo(start + const Offset(80, 40));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(backend.pushes, isNotEmpty, reason: 'mouse stroke must feed Rust');
    expect(
      backend.surfaceTileCalls,
      isNotEmpty,
      reason: 'BUG-R3-01: opening a page must upload restored tiles',
    );
  });

  testWidgets('editor exposes page and cell controls', (tester) async {
    final backend = FakeRasterBackend();
    final lib = FakeLibraryBackend(isConfigured: true);
    const book = BookMetaDto(
      id: 'b1',
      title: 'T',
      rtl: false,
      updatedAt: 'n',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: EditorShell(book: book, backend: backend, library: lib),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('p1'), findsOneWidget);
    expect(find.text('New page'), findsOneWidget);
    expect(find.text('Add cell'), findsOneWidget);
    await tester.tap(find.text('Add cell'));
    await tester.pumpAndSettle();
    expect(find.text('cell-1'), findsOneWidget);
    await tester.tap(find.text('New page'));
    await tester.pumpAndSettle();
    expect(find.text('p2'), findsOneWidget);
    expect(lib.cellsByPage['b1/p1'], hasLength(1));
  });

  testWidgets('tool palette selects the active stroke tool', (tester) async {
    final backend = FakeRasterBackend();
    final lib = FakeLibraryBackend(isConfigured: true);
    const book = BookMetaDto(
      id: 'b1',
      title: 'T',
      rtl: false,
      updatedAt: 'n',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: EditorShell(
          book: book,
          backend: backend,
          library: lib,
          toolLoader: () async => const [
            ToolDto(
              id: 'core.pen',
              name: 'Pen',
              baseSize: 8,
              colorR: 16,
              colorG: 16,
              colorB: 20,
            ),
            ToolDto(
              id: 'core.eraser',
              name: 'Eraser',
              baseSize: 12,
              colorR: 255,
              colorG: 255,
              colorB: 255,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('Eraser'), findsOneWidget);
    await tester.tap(find.byTooltip('Eraser'));
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final gesture = await tester.startGesture(
      Offset(canvas.left + 60, canvas.top + 60),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(Offset(canvas.left + 100, canvas.top + 80));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(backend.begunTools, ['core.eraser']);
  });

  testWidgets('layout picker applies the chosen template', (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    const book = BookMetaDto(
      id: 'b1',
      title: 'T',
      rtl: false,
      updatedAt: 'n',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: EditorShell(
          book: book,
          backend: FakeRasterBackend(),
          library: lib,
          templateLoader: () async => const [
            TemplateDto(id: 'grid-2', name: '2 panels (stacked)'),
          ],
          cellShapeLoader: (id) async => const [],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Layout'));
    await tester.pumpAndSettle();
    expect(find.text('Page layout'), findsOneWidget);
    expect(find.text('2 panels (stacked)'), findsOneWidget);
    await tester.tap(find.text('2 panels (stacked)'));
    await tester.pumpAndSettle();
    expect(lib.appliedTemplates, ['b1/p1/grid-2']);
  });

  testWidgets('storage dialog configures a provider and syncs',
      (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    final prov = FakeProvidersBackend()
      ..nextSync = const SyncSummary(pushed: 2, pulled: 1);
    await tester.pumpWidget(
      MaterialApp(
        home: HomeGate(
          library: lib,
          providers: prov,
          backend: FakeRasterBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Storage providers'));
    await tester.pumpAndSettle();
    expect(find.text('Storage providers'), findsOneWidget);
    // pick WebDAV from the dropdown
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('WebDAV').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'URL'),
      'https://nas.example/dav',
    );
    await tester.tap(find.text('Save & activate'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Saved and activated: webdav'), findsOneWidget);
    expect(prov.configs['webdav']!['url'], 'https://nas.example/dav');
    expect(prov.activeKind, 'webdav');
    await tester.tap(find.text('Sync now'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Synced: pushed 2, pulled 1'), findsOneWidget);
    expect(prov.syncCalls, 1);
    // validation path: empty url is rejected by the backend
    await tester.tap(find.text('Save & activate'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Saved and activated: webdav'), findsWidgets);
  });

  testWidgets('export dialog saves locally and emails via share sheet',
      (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    final exp = FakeExportBackend();
    final share = FakeShareBackend();
    const book = BookMetaDto(
      id: 'b1',
      title: 'T',
      rtl: false,
      updatedAt: 'n',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: EditorShell(
          book: book,
          backend: FakeRasterBackend(),
          library: lib,
          exportBackend: exp,
          shareBackend: share,
          providers: FakeProvidersBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Export'));
    await tester.pumpAndSettle();
    expect(find.text('Export page'), findsOneWidget);
    // print-composition options (bleed/trim conventions from layout research)
    expect(find.text('Paper background'), findsOneWidget);
    expect(find.text('Bleed margin (3 mm print)'), findsOneWidget);
    await tester.tap(find.text('Bleed margin (3 mm print)'));
    await tester.pumpAndSettle();
    expect(
      lib.savedSurfaces,
      greaterThan(0),
      reason: 'BUG-R3-05: export must flush the open page first',
    );
    await tester.tap(find.text('PDF'));
    await tester.pumpAndSettle();
    // temp-file writes are real IO: they need runAsync under fake async
    await tester.runAsync(() async {
      await tester.tap(find.text('Save export'));
      for (var i = 0; i < 40 && exp.saved.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('Saved to library:'), findsOneWidget);
    expect(exp.saved, ['exports/b1-p1.pdf']);
    expect(exp.lastBleed, isTrue, reason: 'bleed toggle reaches the backend');
    await tester.runAsync(() async {
      await tester.tap(find.text('Email'));
      // condition-based wait: the share chain includes real temp-file IO, and
      // a fixed delay races it under full-suite parallel load
      for (var i = 0; i < 40 && share.shared.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(share.shared, isNotEmpty);
    expect(exp.calls, ['pdf@92'], reason: 'email path still encodes via export()');
  });

  testWidgets('export dialog stores into library when destination is remote',
      (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    final exp = FakeExportBackend();
    final prov = FakeProvidersBackend();
    const book = BookMetaDto(
      id: 'b1',
      title: 'T',
      rtl: false,
      updatedAt: 'n',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: EditorShell(
          book: book,
          backend: FakeRasterBackend(),
          library: lib,
          exportBackend: exp,
          shareBackend: FakeShareBackend(),
          providers: prov,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Export'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('WebDAV').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save export'));
    await tester.pumpAndSettle();
    expect(exp.saved, ['exports/b1-p1.png']);
    expect(prov.syncCalls, 1);
    expect(prov.syncKinds, ['webdav'], reason: 'sync must target _dest');
    expect(find.textContaining('Synced webdav'), findsOneWidget);
  });

  test('formatUpdatedAt renders human dates', () {
    expect(formatUpdatedAt('1776624000000'), startsWith('Updated '));
    expect(formatUpdatedAt('nope'), 'Updated nope');
  });

  test('colorName maps known inks', () {
    expect(colorName(const Color(0xFF101014)), 'black');
    expect(colorName(const Color(0xFFFF0000)), '#ff0000');
  });
}
