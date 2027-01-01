import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart'
    show
        PointerDeviceKind,
        PointerPanZoomEndEvent,
        PointerPanZoomStartEvent,
        PointerPanZoomUpdateEvent,
        PointerScrollEvent,
        PointerScaleEvent,
        kMiddleMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show DeviceOrientation, LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/bridge/cells.dart';
import 'package:sketchist/bridge/library.dart';
import 'package:sketchist/bridge/selection.dart';
import 'package:sketchist/export.dart';
import 'package:sketchist/home.dart';
import 'package:sketchist/library.dart';
import 'package:sketchist/main.dart' show SketchistApp;
import 'package:sketchist/native_lib.dart';
import 'package:sketchist/orientation.dart';
import 'package:sketchist/providers.dart';
import 'package:sketchist/raster_pane.dart';
import 'package:sketchist/bridge/stroke.dart';
import 'package:sketchist/cell_editor.dart';
import 'package:sketchist/editor_widgets.dart'
    show AdaptiveBookTitle, ToolGlyph, PageThumbnailCard;
import 'package:sketchist/selection.dart';
import 'package:sketchist/stamps.dart';
import 'package:sketchist/viewport.dart';

import 'raster_test.dart'
    show FakeRasterBackend, kPngB64;
import 'lettering_test.dart' show FakeLetteringBackend;

class FakeProvidersBackend implements ProvidersBackend {
  FakeProvidersBackend();

  final List<ProviderRow> rows = const [
    ProviderRow(
      id: 'local',
      name: 'Local folder',
      kind: 'local',
      label: 'Local folder',
      configured: false,
      available: false,
    ),
    ProviderRow(
      id: 'webdav',
      name: '',
      kind: 'webdav',
      label: 'WebDAV',
      configured: false,
      available: true,
    ),
  ].toList();
  String activeKind = 'local';
  String? syncTargetId;
  final Map<String, Map<String, String>> configs = {};
  int syncCalls = 0;
  final syncKinds = <String?>[];
  final syncPrefixes = <String?>[];
  int testCalls = 0;
  SyncSummary nextSync = const SyncSummary();
  ProviderTestResult nextTest = const ProviderTestResult(
    ok: true,
    message: 'Connected (HTTP 207)',
  );
  Completer<SyncSummary>? pendingSync;
  Completer<ProviderTestResult>? pendingTest;

  // Book sync (.books/) fake state & call logs
  final List<BookSyncRow> bookSyncRows = [];
  final Map<String, List<RemoteCopyRow>> remoteCopiesByBook = {};
  final List<(String, bool)> pushBookCalls = [];
  final List<(String, String?, String?, bool)> pullBookCalls = [];
  final List<String> offloadBookCalls = [];
  final List<(String, List<String>)> deleteRemoteCopyCalls = [];
  final List<(String?, bool)> setSyncTargetCalls = [];

  static String _kindLabel(String kind) => switch (kind) {
        'local' => 'Local folder',
        'webdav' => 'WebDAV',
        'googleDrive' => 'Google Drive',
        'iCloud' => 'iCloud Drive',
        _ => kind,
      };

  @override
  Future<List<ProviderRow>> list() async => List.of(rows);

  @override
  Future<String> active() async => activeKind;

  @override
  Future<ProviderTestResult> testConnection(
    String kind, {
    String id = '',
    String name = '',
    String url = '',
    String user = '',
    String pass = '',
    String token = '',
    String folder = '',
  }) async {
    testCalls++;
    if (pendingTest != null) {
      return pendingTest!.future;
    }
    if (kind == 'webdav' && url.trim().isEmpty) {
      return const ProviderTestResult(ok: false, message: 'WebDAV needs a URL');
    }
    return nextTest;
  }

  @override
  Future<void> configure(
    String kind, {
    String id = '',
    String name = '',
    String url = '',
    String user = '',
    String pass = '',
    String token = '',
    String folder = '',
  }) async {
    final normUrl = kind == 'webdav'
        ? url
            .trim()
            .replaceFirst(RegExp(r'^davs://', caseSensitive: false), 'https://')
            .replaceFirst(RegExp(r'^dav://', caseSensitive: false), 'http://')
        : url;
    if (kind == 'webdav' && normUrl.isEmpty) {
      throw StateError('WebDAV needs a URL');
    }
    if (kind == 'local') {
      activeKind = 'local';
      return;
    }
    final trimmedName = name.trim();
    final trimmedId = id.trim();
    final String targetId;
    if (trimmedId.isNotEmpty && rows.any((r) => r.id == trimmedId && r.kind == kind)) {
      targetId = trimmedId;
    } else if (trimmedName.isEmpty) {
      targetId = kind;
    } else {
      final slug = trimmedName
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
          .replaceAll(RegExp(r'^-|-$'), '');
      targetId = '$kind-$slug';
    }
    if (trimmedName.isNotEmpty) {
      final dup = rows.any((r) =>
          r.configured &&
          r.id != targetId &&
          r.name.trim().toLowerCase() == trimmedName.toLowerCase());
      if (dup) {
        throw StateError(
          "An endpoint named '$trimmedName' already exists; choose a unique name",
        );
      }
    }
    configs[targetId] = {
      'name': trimmedName,
      'url': normUrl,
      'user': user,
      'pass': pass,
      'token': token,
      'folder': folder,
    };
    final displayName = trimmedName.isEmpty ? '' : trimmedName;
    final kLabel = _kindLabel(kind);
    final label = displayName.isEmpty ||
            displayName.toLowerCase() == kLabel.toLowerCase()
        ? kLabel
        : '$displayName ($kLabel)';
    final updated = ProviderRow(
      id: targetId,
      name: displayName,
      kind: kind,
      label: label,
      configured: true,
      available: true,
      url: normUrl,
      user: user,
      folder: folder,
    );
    // Remove unconfigured placeholder for this kind once a configured endpoint exists.
    rows.removeWhere((r) => r.kind == kind && !r.configured);
    final i = rows.indexWhere((r) => r.id == targetId);
    if (i >= 0) {
      rows[i] = updated;
    } else {
      rows.add(updated);
    }
    activeKind = targetId;
  }

  @override
  Future<void> deleteEndpoint(String id) async {
    final idx = rows.indexWhere((r) => r.id == id);
    if (idx < 0) throw StateError('unknown endpoint: $id');
    final removed = rows.removeAt(idx);
    configs.remove(id);
    if (!rows.any((r) => r.kind == removed.kind)) {
      rows.add(ProviderRow(
        id: removed.kind,
        name: '',
        kind: removed.kind,
        label: _kindLabel(removed.kind),
        configured: false,
        available: true,
      ));
    }
    if (activeKind == id) activeKind = 'local';
  }

  @override
  Future<void> setActive(String kind) async => activeKind = kind;

  @override
  Future<String?> syncTarget() async => syncTargetId;

  @override
  Future<ProviderTestResult> setSyncTarget(
    String? id, {
    bool createBooksDir = true,
  }) async {
    setSyncTargetCalls.add((id, createBooksDir));
    syncTargetId = (id == null || id.isEmpty) ? null : id;
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      rows[i] = ProviderRow(
        id: r.id,
        name: r.name,
        kind: r.kind,
        label: r.label,
        configured: r.configured,
        available: r.available,
        url: r.url,
        user: r.user,
        folder: r.folder,
        isSyncTarget: syncTargetId != null && r.id == syncTargetId,
      );
    }
    return ProviderTestResult(
      ok: true,
      message: syncTargetId == null
          ? 'Sync location cleared'
          : 'Sync location set (.books/ ready)',
    );
  }

  @override
  Future<BookSyncListResult> listBookSync() async {
    if (syncTargetId == null) {
      return const BookSyncListResult(
        ok: false,
        error: 'No sync location designated.',
      );
    }
    final target = rows.where((r) => r.id == syncTargetId).firstOrNull;
    return BookSyncListResult(
      ok: true,
      targetId: syncTargetId!,
      targetLabel: target?.label ?? syncTargetId!,
      books: List.of(bookSyncRows),
    );
  }

  @override
  Future<BookSyncActionResult> pushBook(
    String bookId, {
    bool force = false,
  }) async {
    pushBookCalls.add((bookId, force));
    return BookSyncActionResult(
      ok: true,
      bookId: bookId,
      savedRemoteCopyId: force ? 'copy-backup-push' : null,
      filesTransferred: 2,
      message: 'Pushed $bookId',
    );
  }

  @override
  Future<BookSyncActionResult> pullBook(
    String bookId, {
    String? copyId,
    String? pullAsTitle,
    bool force = false,
  }) async {
    pullBookCalls.add((bookId, copyId, pullAsTitle, force));
    return BookSyncActionResult(
      ok: true,
      bookId: bookId,
      createdBookId: pullAsTitle != null ? 'book-pull-as' : null,
      savedRemoteCopyId: (pullAsTitle == null && force) ? 'copy-backup-pull' : null,
      filesTransferred: 2,
      message: pullAsTitle != null
          ? "Pulled copy as '$pullAsTitle'"
          : 'Pulled $bookId',
    );
  }

  @override
  Future<BookSyncActionResult> offloadBook(String bookId) async {
    offloadBookCalls.add(bookId);
    return BookSyncActionResult(
      ok: true,
      bookId: bookId,
      filesTransferred: 2,
      message: 'Offloaded $bookId',
    );
  }

  @override
  Future<RemoteCopiesResult> remoteCopies(String bookId) async {
    final copies = remoteCopiesByBook[bookId] ?? const [];
    final target = rows.where((r) => r.id == syncTargetId).firstOrNull;
    return RemoteCopiesResult(
      hasSyncTarget: syncTargetId != null,
      targetLabel: target?.label ?? '',
      copies: List.of(copies),
    );
  }

  @override
  Future<BookSyncActionResult> deleteRemoteCopies(
    String bookId,
    List<String> copyIds,
  ) async {
    deleteRemoteCopyCalls.add((bookId, List.of(copyIds)));
    remoteCopiesByBook[bookId]?.removeWhere((c) {
      final k = c.isPrimary ? 'primary' : c.copyId;
      return copyIds.contains(k) || copyIds.contains(c.copyId);
    });
    return BookSyncActionResult(
      ok: true,
      bookId: bookId,
      message: 'Deleted ${copyIds.length} remote copies',
    );
  }

  @override
  Future<SyncSummary> sync({String? bookPrefix, String? kind}) async {
    syncCalls++;
    syncKinds.add(kind);
    syncPrefixes.add(bookPrefix);
    if (pendingSync != null) {
      return pendingSync!.future;
    }
    return nextSync;
  }
}

class FakeLibraryBackend implements LibraryBackend {
  FakeLibraryBackend({this.isConfigured = false, this.failConfigure = false});

  bool isConfigured;
  bool failConfigure;
  String configuredRoot = '/fake/root';
  final List<BookMetaDto> books = [];
  final Map<String, List<PageRefDto>> pagesByBook = {};
  final Map<String, List<String>> cellsByPage = {};
  final List<String> appliedTemplates = [];

  // slice J: per-page setup state + applied calls
  PageSetupDto pageSetupValue = const PageSetupDto(
    gutter: 20,
    borderWidth: 2,
    borderColor: '#101014',
  );
  final List<(String, String, double, double, String)> setupCalls = [];
  final List<(String, String, String, int, double, double)> moveVertexCalls =
      [];
  final List<(String, String, String, List<double>)> addShapeCalls = [];
  final List<(String, String, String, String, List<double>)> updateShapeCalls =
      [];
  int previewReformCalls = 0;
  final List<
      ({
        String bookId,
        String pageId,
        String cellId,
        double? borderWidth,
        String? borderColor,
        bool gutterEnabled,
        double? gutterWidth,
        bool onTop,
        String? borderStyle,
        double? borderNibAngle,
        bool? borderTexture,
      })> cellStyleCalls = [];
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
    if (failConfigure) return false;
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
  Future<BookMetaDto?> renameBook(String id, String title) async {
    final clean = title.trim();
    if (clean.isEmpty) return null;
    for (var i = 0; i < books.length; i++) {
      if (books[i].id == id) {
        final updated = BookMetaDto(
          id: id,
          title: clean,
          rtl: books[i].rtl,
          updatedAt: 'now',
        );
        books[i] = updated;
        return updated;
      }
    }
    return null;
  }

  @override
  Future<bool> deleteBook(String id) async {
    books.removeWhere((b) => b.id == id);
    return true;
  }

  final List<
      ({
        String sourceBookId,
        List<String> pageIds,
        String? targetBookId,
        String? newBookTitle,
      })> copyPagesCalls = [];

  @override
  Future<BookMetaDto> copyPages(
    String sourceBookId,
    List<String> pageIds, {
    String? targetBookId,
    String? newBookTitle,
  }) async {
    copyPagesCalls.add((
      sourceBookId: sourceBookId,
      pageIds: List.of(pageIds),
      targetBookId: targetBookId,
      newBookTitle: newBookTitle,
    ));
    BookMetaDto dst;
    if (targetBookId != null) {
      dst = books.firstWhere((b) => b.id == targetBookId);
    } else {
      dst = (await createBook(newBookTitle ?? 'Copied'))!;
    }
    final list = pagesByBook.putIfAbsent(dst.id, () => []);
    for (var i = 0; i < pageIds.length; i++) {
      final pid = 'p${list.length + 1}';
      list.add(PageRefDto(id: pid, docId: '${dst.id}--$pid'));
    }
    return dst;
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
  Future<bool> restoreDeletedCell(
      String bookId, String pageId, String cellId) async {
    // The widget fake intentionally exercises the JSON compatibility path.
    // Native snapshot restoration is covered by the Rust FFI round-trip test.
    return false;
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
  ) async {
    addShapeCalls.add((bookId, pageId, kind, List<double>.of(points)));
    final list = cellsByPage.putIfAbsent('$bookId/$pageId', () => []);
    final id = 'cell-${list.length + 1}';
    list.add(jsonEncode({
      'id': id,
      'shape': {'kind': kind, 'points': points},
    }));
    return id;
  }

  @override
  Future<bool> moveVertex(
    String bookId,
    String pageId,
    String cellId,
    int index,
    double x,
    double y,
  ) async {
    moveVertexCalls.add((bookId, pageId, cellId, index, x, y));
    return true;
  }

  @override
  Future<bool> updateShape(
    String bookId,
    String pageId,
    String cellId,
    String kind,
    List<double> points,
  ) async {
    updateShapeCalls
        .add((bookId, pageId, cellId, kind, List<double>.of(points)));
    final list = cellsByPage['$bookId/$pageId'];
    if (list != null) {
      for (var i = 0; i < list.length; i++) {
        final map = jsonDecode(list[i]) as Map<String, dynamic>;
        if (map['id'] == cellId) {
          map['shape'] = {'kind': kind, 'points': points};
          list[i] = jsonEncode(map);
          break;
        }
      }
    }
    return true;
  }

  @override
  Future<List<String>> previewReform(
    List<String> cellsJson,
    String activeId,
    String kind,
    List<double> points,
    double gutter,
  ) async {
    previewReformCalls++;
    return [
      for (final raw in cellsJson)
        (() {
          final map = jsonDecode(raw) as Map<String, dynamic>;
          if (map['id'] == activeId) {
            map['shape'] = {'kind': kind, 'points': points};
            return jsonEncode(map);
          }
          return raw;
        })(),
    ];
  }

  @override
  Future<PageSetupDto?> fetchPageSetup(String bookId, String pageId) async =>
      pageSetupValue;

  @override
  Future<bool> applyPageSetup(
    String bookId,
    String pageId,
    double gutter,
    double borderWidth,
    String borderColor,
  ) async {
    setupCalls.add((bookId, pageId, gutter, borderWidth, borderColor));
    pageSetupValue = PageSetupDto(
      gutter: gutter,
      borderWidth: borderWidth,
      borderColor: borderColor,
    );
    return true;
  }

  @override
  Future<bool> setCellStyle(
    String bookId,
    String pageId,
    String cellId, {
    double? borderWidth,
    String? borderColor,
    required bool gutterEnabled,
    double? gutterWidth,
    required bool onTop,
    String? borderStyle,
    double? borderNibAngle,
    bool? borderTexture,
  }) async {
    cellStyleCalls.add((
      bookId: bookId,
      pageId: pageId,
      cellId: cellId,
      borderWidth: borderWidth,
      borderColor: borderColor,
      gutterEnabled: gutterEnabled,
      gutterWidth: gutterWidth,
      onTop: onTop,
      borderStyle: borderStyle,
      borderNibAngle: borderNibAngle,
      borderTexture: borderTexture,
    ));
    final list = cellsByPage['$bookId/$pageId'];
    if (list != null) {
      for (var i = 0; i < list.length; i++) {
        final map = jsonDecode(list[i]) as Map<String, dynamic>;
        if (map['id'] == cellId) {
          if (borderWidth != null) {
            map['borderWidth'] = borderWidth;
          } else {
            map.remove('borderWidth');
          }
          if (borderColor != null) {
            map['borderColor'] = borderColor;
          } else {
            map.remove('borderColor');
          }
          map['gutterEnabled'] = gutterEnabled;
          if (gutterWidth != null) {
            map['gutterWidth'] = gutterWidth;
          } else {
            map.remove('gutterWidth');
          }
          map['onTop'] = onTop;
          // Style keys: null keeps the existing value (Rust parity — the
          // inline bar and undo-restore call without them).
          if (borderStyle != null) {
            map['borderStyle'] = borderStyle;
          }
          if (borderNibAngle != null) {
            map['borderNibAngle'] = borderNibAngle;
          }
          if (borderTexture != null) {
            map['borderTexture'] = borderTexture;
          }
          list[i] = jsonEncode(map);
          break;
        }
      }
    }
    return true;
  }

  @override
  Future<int> pageOpen(String bookId, String pageId) async => nextSurface++;

  @override
  Future<bool> pageSave(int surface, String bookId, String pageId) async {
    savedSurfaces++;
    return true;
  }
}


class FakeSelectionBackend implements SelectionBackend {
  final shapeCalls = <String>[];
  final floodCalls = <int>[];
  final extractCalls = <int>[];
  final eraseCalls = <int>[];
  final pasteCalls = <List<int>>[];
  final pastedClips = <ClipDto>[];
  final flipCalls = <bool>[];

  SelMaskDto nextMask = SelMaskDto(
    ox: 0,
    oy: 0,
    w: 2,
    h: 2,
    data: Uint8List.fromList([1, 1, 1, 1]),
    edge: Uint32List.fromList([0]),
  );

  @override
  Future<int> openPage(int width, int height) async => 900;

  @override
  Future<List<DirtyTile>> stamp(int page, int x, int y, int r, int g, int b) async =>
      const [];

  @override
  Future<Uint8List?> pixel(int page, int x, int y) async => null;

  @override
  Future<SelMaskDto?> flood(int page, int x, int y, int tolerance, int gap) async {
    floodCalls.add(page);
    return nextMask;
  }

  @override
  Future<SelMaskDto?> shape(
    int page,
    String kind,
    int x0,
    int y0,
    int x1,
    int y1,
  ) async {
    shapeCalls.add('$kind:$x0,$y0,$x1,$y1');
    return nextMask;
  }

  @override
  Future<SelMaskDto?> grow(SelMaskDto mask, double r, int? bw, int? bh) async =>
      mask;

  @override
  Future<SelMaskDto?> shrink(SelMaskDto mask, int r) async => mask;

  @override
  Future<ClipDto?> extract(int page, SelMaskDto mask) async {
    extractCalls.add(page);
    final w = mask.w > 0 ? mask.w : 1;
    final h = mask.h > 0 ? mask.h : 1;
    return ClipDto(
      data: Uint8List(w * h * 4),
      width: w,
      height: h,
      ox: mask.ox,
      oy: mask.oy,
    );
  }

  @override
  Future<List<DirtyTile>> erase(int page, SelMaskDto mask) async {
    eraseCalls.add(page);
    return const [];
  }

  @override
  Future<List<DirtyTile>> recolor(int page, SelMaskDto mask, int r, int g, int b) async =>
      const [];

  @override
  Future<List<DirtyTile>> invert(int page, SelMaskDto mask) async => const [];

  @override
  Future<SelEditDto?> flip(int page, SelMaskDto mask, bool horizontal) async {
    flipCalls.add(horizontal);
    return SelEditDto(mask: mask, dirty: const []);
  }

  @override
  Future<SelEditDto?> rotate(int page, SelMaskDto mask, int deg) async =>
      SelEditDto(mask: mask, dirty: const []);

  @override
  Future<SelEditDto?> stretch(int page, SelMaskDto mask, double fx, double fy) async =>
      SelEditDto(mask: mask, dirty: const []);

  @override
  Future<List<DirtyTile>> paste(int page, ClipDto clip, int dx, int dy) async {
    pasteCalls.add([dx, dy]);
    pastedClips.add(clip);
    return const [];
  }

  @override
  Future<bool> closePage(int page) async => true;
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

  final List<String> bookCalls = [];
  final List<String> bookSaved = [];

  @override
  Future<ExportFile> exportBook(
    String bookId,
    String format,
    int quality, {
    bool paper = true,
    bool bleed = false,
  }) async {
    bookCalls.add('$format@$quality');
    return ExportFile(
      filename: '$bookId-book.$format',
      mime: 'application/octet-stream',
      bytes: const [1, 2, 3],
    );
  }

  @override
  Future<String> saveBook(
    String bookId,
    String format,
    int quality,
    String relPath, {
    bool paper = true,
    bool bleed = false,
  }) async {
    bookSaved.add(relPath);
    return relPath;
  }
}

class FakeShareBackend implements ShareBackend {
  FakeShareBackend({this.isSupported = true});

  @override
  final bool isSupported;
  final List<String> shared = [];
  final List<Uri> opened = [];

  @override
  Future<void> share(String path, String mime, String subject) async =>
      shared.add(path);

  @override
  Future<bool> openLocation(Uri uri) async {
    opened.add(uri);
    return true;
  }
}

class FakeStampBackend implements StampBackend {
  final List<StampItem> stamps = [];
  final List<(int, int, int)> loadedRgba = [];
  final List<String> deletedIds = [];
  int _seq = 1;
  final Uint8List _samplePng = base64Decode(kPngB64);

  @override
  Future<List<StampItem>> list() async => List.of(stamps);

  @override
  Future<StampItem> saveSurface(
    int surface, {
    String? id,
    required String name,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw StateError('Stamp needs a name');
    final finalId = (id != null && id.isNotEmpty) ? id : 'stamp-${_seq++}';
    final item = StampItem(
      id: finalId,
      name: trimmed,
      width: 32,
      height: 32,
      png: _samplePng,
    );
    final idx = stamps.indexWhere((s) => s.id == finalId);
    if (idx >= 0) {
      stamps[idx] = item;
    } else {
      stamps.insert(0, item);
    }
    return item;
  }

  @override
  Future<List<DirtyTile>> loadSurface(int surface, Uint8List png) async =>
      const [];

  @override
  Future<List<DirtyTile>> loadRgbaSurface(
    int surface,
    Uint8List rgba,
    int width,
    int height,
  ) async {
    loadedRgba.add((surface, width, height));
    return const [];
  }

  @override
  Future<List<DirtyTile>> clearSurface(int surface) async => const [];

  @override
  Future<bool> delete(String id) async {
    deletedIds.add(id);
    stamps.removeWhere((s) => s.id == id);
    return true;
  }
}

void main() {
  testWidgets('first run provisions the default root silently (UX-TOUCH-01)',
      (tester) async {
    final lib = FakeLibraryBackend();
    await tester.pumpWidget(MaterialApp(home: HomeGate(library: lib)));
    await tester.pumpAndSettle();
    // No welcome prompt on a fresh start: defaults are provisioned and the
    // shelf opens directly (no-first-run-prompt).
    expect(find.text('Welcome to Sketchist'), findsNothing);
    expect(find.text('Your books'), findsOneWidget);
    expect(find.text('No books yet — create your first one.'), findsOneWidget);
    expect(lib.isConfigured, isTrue);
    expect(lib.configuredRoot, '/fake/default');
  });

  testWidgets('welcome editor remains the fallback when provisioning fails',
      (tester) async {
    final lib = FakeLibraryBackend(failConfigure: true);
    await tester.pumpWidget(MaterialApp(home: HomeGate(library: lib)));
    await tester.pumpAndSettle();
    expect(find.text('Welcome to Sketchist'), findsOneWidget);
    expect(find.text('/fake/default'), findsOneWidget);
    lib.failConfigure = false;
    await tester.tap(find.text('Configure storage'));
    await tester.pumpAndSettle();
    expect(find.text('Your books'), findsOneWidget);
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
    expect(find.byKey(const Key('book-thumb-b0')), findsOneWidget);
    expect(find.textContaining('0 pages'), findsOneWidget);
    expect(lib.books.length, 1);
  });

  testWidgets('shelf displays first-page thumbnail and page count per book',
      (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    final b1 = (await lib.createBook('Single Issue'))!;
    await lib.addPage(b1.id);
    final b2 = (await lib.createBook('Three-Pager'))!;
    await lib.addPage(b2.id);
    await lib.addPage(b2.id);
    await lib.addPage(b2.id);
    await lib.addCell(b2.id, 'p1');
    final backend = FakeRasterBackend();
    await tester.pumpWidget(
      MaterialApp(home: HomeGate(library: lib, backend: backend)),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(Key('book-thumb-${b1.id}')), findsOneWidget);
    expect(find.byKey(Key('book-thumb-${b2.id}')), findsOneWidget);
    expect(find.textContaining('1 page'), findsOneWidget);
    expect(find.textContaining('3 pages'), findsOneWidget);
    // Cover loader opened and closed the first page surfaces cleanly.
    expect(backend.surfaceTileCalls.length, 2);
  });

  testWidgets(
      'pressing Enter in New book dialog creates without clicking Create',
      (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    await tester.pumpWidget(
      MaterialApp(home: HomeGate(library: lib, backend: FakeRasterBackend())),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('New book'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Keyboard Issue');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(PageEditor), findsOneWidget);
    expect(find.text('Keyboard Issue'), findsOneWidget);
    expect(lib.books.single.title, 'Keyboard Issue');
  });

  testWidgets(
      'renaming book in editor and returning updates shelf name and '
      'flushes/refreshes first-page thumbnail', (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    final backend = FakeRasterBackend();
    final b = (await lib.createBook('Draft Title'))!;
    await lib.addPage(b.id);
    await tester.pumpWidget(
      MaterialApp(home: HomeGate(library: lib, backend: backend)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Draft Title'), findsOneWidget);
    final initialThumbLoads = backend.surfaceTileCalls.length;
    // Open the book from the shelf
    await tester.tap(find.text('Draft Title'));
    await tester.pumpAndSettle();
    expect(find.byType(PageEditor), findsOneWidget);
    // Drawing page combines Home + toolbar on one top row (no separate AppBar)
    // and places the editable book title at the top of the left sidebar.
    expect(find.byType(AppBar), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const Key('page-thumbnail-sidebar')),
        matching: find.byKey(const Key('editor-book-title')),
      ),
      findsOneWidget,
    );
    // Rename the book via the editable sidebar title using Enter
    await tester.tap(find.byKey(const Key('editor-book-title')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('rename-book-field')),
      'Final Comic Name',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('Final Comic Name'), findsOneWidget);
    // Modify first page (add a cell) so the cover changes
    await tester.tap(find.text('Cells'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add cell'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-cell-confirm')));
    await tester.pumpAndSettle();
    // Return to the home shelf via the Home icon button: flushes pageSave
    // before popping, then shelf reloads updated book title & thumbnail.
    await tester.tap(find.byKey(const Key('editor-home-btn')));
    await tester.pumpAndSettle();
    expect(find.text('Your books'), findsOneWidget);
    expect(find.text('Final Comic Name'), findsOneWidget);
    expect(find.text('Draft Title'), findsNothing);
    expect(lib.savedSurfaces, greaterThan(0),
        reason: 'page must flush to disk before returning to refresh thumbnail');
    expect(backend.surfaceTileCalls.length, greaterThan(initialThumbLoads + 1),
        reason: 'shelf must reload first-page thumbnail after returning');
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
    expect(find.text('Page'), findsOneWidget);
    expect(find.text('Cells'), findsOneWidget);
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
        home: EditorShell(
          book: book,
          backend: backend,
          library: lib,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Select is the initial tool; switch to Pen (B) to draw a stroke.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB);
    await tester.pump();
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
    final sel = FakeSelectionBackend();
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
          selectionBackend: sel,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('p1'), findsOneWidget);
    expect(find.text('Page'), findsOneWidget);
    expect(find.text('Cells'), findsOneWidget);
    // undo/redo icons exist but start disabled (no strokes on a fresh page)
    expect(find.byTooltip('Undo'), findsOneWidget);
    expect(find.byTooltip('Redo'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.undo))
          .onPressed,
      isNull,
    );
    // Cells connected popout exposes Add cell, Layout, Grid, Polygon
    await tester.tap(find.text('Cells'));
    await tester.pumpAndSettle();
    expect(find.text('Add cell'), findsOneWidget);
    expect(find.text('Layout'), findsOneWidget);
    expect(find.text('Grid'), findsOneWidget);
    expect(find.text('Polygon'), findsOneWidget);
    await tester.tap(find.text('Add cell'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-cell-confirm')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const Key('page-thumbnail-sidebar')),
        matching: find.text('cell-1'),
      ),
      findsOneWidget,
    );
    // Page connected popout exposes New, Delete, Clear
    await tester.tap(find.text('Page'));
    await tester.pumpAndSettle();
    expect(find.text('New'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Clear'), findsOneWidget);
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Clear'));
    await tester.pumpAndSettle();
    expect(sel.eraseCalls, hasLength(1), reason: 'Clear erases full page');
    await tester.tap(find.text('Page'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New'));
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

  testWidgets('keyboard shortcuts drive tools and help', (tester) async {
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
    // F switches to fill; a canvas tap then floods
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyF);
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    await tester.tapAt(Offset(canvas.left + 60, canvas.top + 60));
    await tester.pumpAndSettle();
    expect(backend.floodCalls, isNotEmpty);
    // Shift+/ opens the shortcuts & settings popup
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.slash);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.slash);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    // the toolbar tooltip shares the dialog title's text
    expect(find.text('Shortcuts & settings'), findsWidgets);
    expect(find.text('Undo stroke'), findsOneWidget);
  });

  testWidgets('ink palette dialog sets the ink', (tester) async {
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
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Color/size live in the floating bottom bar: fill mode shows the ink.
    await tester.tap(find.byTooltip('Fill'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tool-settings-bar')), findsOneWidget);
    await tester.tap(find.byTooltip('Ink: black'));
    await tester.pumpAndSettle();
    expect(find.text('Ink palette'), findsOneWidget);
    await tester.tap(find.byTooltip('Swatch: red'));
    await tester.pumpAndSettle();
    expect(find.text('Ink palette'), findsNothing);
    expect(find.byTooltip('Ink: red'), findsOneWidget);
  });

  testWidgets('tool settings bar sets the stroke size',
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
        home: EditorShell(
          book: book,
          backend: backend,
          library: lib,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB);
    await tester.pump();
    // Draw mode shows the floating settings bar with the size stepper.
    expect(find.byKey(const Key('tool-settings-bar')), findsOneWidget);
    await tester.tap(find.byKey(const Key('tool-size-inc')));
    await tester.pumpAndSettle();
    expect(find.text('9px'), findsOneWidget);
    // The next stroke carries the new size into the Rust config.
    final canvas = tester.getRect(find.byType(RasterPane));
    final start = Offset(canvas.left + 60, canvas.top + 60);
    final gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(start + const Offset(30, 10));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(backend.configs, isNotEmpty);
    expect(backend.configs.last?.size, 9);
  });

  testWidgets('fill tool floods through the raster backend', (tester) async {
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
    await tester.tap(find.byTooltip('Fill'));
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    await tester.tapAt(Offset(canvas.left + 60, canvas.top + 60));
    await tester.pumpAndSettle();
    expect(backend.floodCalls, isNotEmpty);
  });

  testWidgets('selecting a palette tool exits fill mode', (tester) async {
    // user report: fill stayed active after picking another tool, so canvas
    // taps kept flooding instead of drawing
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
              id: 'core.pencil',
              name: 'Pencil',
              baseSize: 6,
              colorR: 16,
              colorG: 16,
              colorB: 20,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    await tester.tap(find.byTooltip('Fill'));
    await tester.pumpAndSettle();
    await tester.tapAt(Offset(canvas.left + 60, canvas.top + 60));
    await tester.pumpAndSettle();
    expect(backend.floodCalls, isNotEmpty);
    await tester.tap(find.byTooltip('Pencil'));
    await tester.pumpAndSettle();
    // UX-TOUCH-01: with touch drawable, the fill tap above arms §6.39
    // double-press (stamp clocks are frozen in tests), so start the stroke
    // beyond the double radius — mouse/stylus/finger all draw now.
    final gesture = await tester.startGesture(
      Offset(canvas.left + 400, canvas.top + 300),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(4, 4));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(backend.floodCalls, hasLength(1), reason: 'no flood after switch');
    expect(backend.begunTools, contains('core.pencil'));
  });

  testWidgets('finger does not pan; pinch zooms without rotation',
      (tester) async {
    // UX-TOUCH-01: pen/finger draw; navigation is the pan tool, pivot-arc
    // two-finger pan (non-exclusive), and pinch zoom that never rotates.
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final vp = CanvasViewport();
    final backend = FakeRasterBackend();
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
          library: FakeLibraryBackend(isConfigured: true),
          selectionBackend: FakeSelectionBackend(),
          viewport: vp,
          toolLoader: () async => const [
            ToolDto(
              id: 'core.pen',
              name: 'Pen',
              baseSize: 6,
              colorR: 16,
              colorG: 16,
              colorB: 20,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Select Pen so drawing is active.
    await tester.tap(find.byTooltip('Pen'));
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final center = canvas.center;
    // A single finger never pans (it draws / box-selects in place).
    final before = Offset(vp.offsetX, vp.offsetY);
    final pan = await tester.startGesture(center);
    await pan.moveBy(const Offset(40, 30));
    await pan.moveBy(const Offset(40, 30));
    await pan.up();
    await tester.pump();
    expect(vp.offsetX - before.dx, closeTo(0, 2),
        reason: 'finger drag must not pan — fingers draw');
    expect(vp.offsetY - before.dy, closeTo(0, 2));
    // two-finger pinch zooms in and must not rotate the page
    final s0 = vp.scale;
    final r0 = vp.rotation;
    final p1 =
        await tester.startGesture(center + const Offset(-60, 0));
    final p2 =
        await tester.startGesture(center + const Offset(60, 0));
    await p1.moveBy(const Offset(-40, 0));
    await p2.moveBy(const Offset(40, 0));
    await p1.up();
    await p2.up();
    await tester.pump();
    expect(vp.scale, greaterThan(s0), reason: 'pinch out zooms in');
    expect(vp.rotation, closeTo(r0, 1e-9),
        reason: 'pinch must never rotate the page');
    // Exclusive pan selector ON (default): still pivot finger + moving
    // second finger does NOT pan.
    final b2 = Offset(vp.offsetX, vp.offsetY);
    final s2 = vp.scale;
    final f1 = await tester.startGesture(center);
    final f2 = await tester.startGesture(center + const Offset(70, 0));
    // Swing along an arc about the pivot so the pinch radius stays neutral.
    for (var deg = 6; deg <= 42; deg += 6) {
      final off = Offset.fromDirection(deg * 0.017453292519943295, 70);
      await f2.moveTo(center + off);
    }
    await f1.up();
    await f2.up();
    await tester.pump();
    expect(vp.scale, closeTo(s2, 0.06),
        reason: 'arc motion keeps pinch radius neutral');
    expect(vp.offsetX - b2.dx, closeTo(0, 2),
        reason: 'exclusive default disables arc pan');
  });

  testWidgets('wheel pans the page; ctrl+wheel zooms at the cursor',
      (tester) async {
    final vp = CanvasViewport();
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
          library: FakeLibraryBackend(isConfigured: true),
          viewport: vp,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final center = canvas.center;
    final beforeY = vp.offsetY;
    final s0 = vp.scale;
    // plain wheel scrolls the page and never zooms
    await tester.sendEventToBinding(PointerScrollEvent(
      position: center,
      scrollDelta: const Offset(0, 50),
    ));
    await tester.pump();
    expect(vp.offsetY - beforeY, closeTo(-50, 0.5),
        reason: 'scroll down moves the page up');
    expect(vp.scale, s0, reason: 'plain wheel never zooms');
    // ctrl+wheel zooms in at the cursor
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendEventToBinding(PointerScrollEvent(
      position: center,
      scrollDelta: const Offset(0, -50),
    ));
    await tester.pump();
    expect(vp.scale, greaterThan(s0), reason: 'ctrl+wheel zooms');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  });

  testWidgets('middle-button drag pans without starting a stroke',
      (tester) async {
    final backend = FakeRasterBackend();
    final vp = CanvasViewport();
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
          library: FakeLibraryBackend(isConfigured: true),
          viewport: vp,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final beforeX = vp.offsetX;
    final g = await tester.startGesture(
      canvas.center,
      kind: PointerDeviceKind.mouse,
      buttons: kMiddleMouseButton,
    );
    await g.moveBy(const Offset(50, 20));
    await g.up();
    await tester.pump();
    expect(vp.offsetX - beforeX, closeTo(50, 2));
    expect(backend.begunTools, isEmpty, reason: 'middle-drag must not stroke');
  });

  testWidgets('trackpad pinch (scale signal) zooms the page', (tester) async {
    // user report: ctrl+two-finger didn't zoom — the web engine delivers
    // pinch / ctrl+wheel as a PointerScaleEvent (scale signal), which the
    // old handler dropped (it only knew PointerScrollEvent).
    final vp = CanvasViewport();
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
          library: FakeLibraryBackend(isConfigured: true),
          viewport: vp,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final s0 = vp.scale;
    await tester.sendEventToBinding(
        PointerScaleEvent(position: canvas.center, scale: 1.25));
    await tester.pump();
    expect(vp.scale, greaterThan(s0), reason: 'pinch-out signal zooms in');
    final s1 = vp.scale;
    await tester.sendEventToBinding(
        PointerScaleEvent(position: canvas.center, scale: 0.8));
    await tester.pump();
    expect(vp.scale, lessThan(s1), reason: 'pinch-in signal zooms out');
  });

  testWidgets('panning cannot slide the page out of the canvas pane',
      (tester) async {
    // user report: the page could be moved until it reached/covered the
    // bars — the viewport now clamps so a keepVisible band always stays.
    final vp = CanvasViewport();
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
          library: FakeLibraryBackend(isConfigured: true),
          viewport: vp,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    // scroll up hard (page moves down): offset stops at view-keep
    for (var i = 0; i < 60; i++) {
      await tester.sendEventToBinding(PointerScrollEvent(
        position: canvas.center,
        scrollDelta: const Offset(0, -50),
      ));
    }
    await tester.pump();
    expect(vp.offsetY,
        lessThanOrEqualTo(canvas.height - CanvasViewport.keepVisible + 0.01));
    expect(vp.offsetY + 2200 * vp.scale,
        greaterThan(canvas.height - CanvasViewport.keepVisible),
        reason: 'the page band stays visible');
    // scroll down hard (page moves up): the top band must stay too
    for (var i = 0; i < 120; i++) {
      await tester.sendEventToBinding(PointerScrollEvent(
        position: canvas.center,
        scrollDelta: const Offset(0, 50),
      ));
    }
    await tester.pump();
    expect(vp.offsetY + 2200 * vp.scale,
        greaterThanOrEqualTo(CanvasViewport.keepVisible - 0.01),
        reason: 'the page cannot leave the pane upwards either');
  });

  testWidgets(
      'canvas pane is wrapped in ClipRect so zoomed page cannot paint over bars',
      (tester) async {
    final vp = CanvasViewport();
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
          library: FakeLibraryBackend(isConfigured: true),
          viewport: vp,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final clipFinder = find.ancestor(
      of: find.byType(RasterPane),
      matching: find.byType(ClipRect),
    );
    expect(clipFinder, findsWidgets,
        reason: 'CustomPaint does not clip; canvas pane needs ClipRect');
    final clipRect = tester.getRect(clipFinder.first);
    final canvasRect = tester.getRect(find.byType(RasterPane));
    expect(clipRect, equals(canvasRect),
        reason: 'ClipRect must tightly bound the canvas pane');
    // Toolbar sits above the clip rect; page list sits to its left.
    final zoomInRect = tester.getRect(find.byTooltip('Zoom in (Ctrl+=)'));
    expect(zoomInRect.bottom, lessThanOrEqualTo(clipRect.top + 0.1));
  });

  testWidgets('native trackpad PanZoom pinch zooms even after a mouse click',
      (tester) async {
    // Regression: on desktop (Linux/macOS/Windows), trackpad pinch delivers
    // PointerPanZoom* without firing onPointerDown. A prior mouse click left
    // _kind == mouse and caused GestureDetector.onScaleUpdate to drop pinch.
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final vp = CanvasViewport();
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
          library: FakeLibraryBackend(isConfigured: true),
          viewport: vp,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    // Simulate a normal mouse click/stroke first so _kind becomes mouse.
    final click = await tester.startGesture(
      canvas.center,
      kind: PointerDeviceKind.mouse,
    );
    await click.up();
    await tester.pump();
    final s0 = vp.scale;
    // Now perform a native desktop trackpad two-finger pinch-out (1.5x).
    await tester.sendEventToBinding(PointerPanZoomStartEvent(
      device: 7,
      position: canvas.center,
    ));
    await tester.sendEventToBinding(PointerPanZoomUpdateEvent(
      device: 7,
      position: canvas.center,
      pan: const Offset(20, -10),
      panDelta: const Offset(20, -10),
      scale: 1.5,
      rotation: 0.0,
    ));
    await tester.sendEventToBinding(PointerPanZoomEndEvent(
      device: 7,
      position: canvas.center,
    ));
    await tester.pump();
    // Exact ~1.5x (neither dropped to 1.0x nor double-applied to 2.25x).
    expect(vp.scale / s0, closeTo(1.5, 0.02),
        reason: 'trackpad PanZoom pinch must zoom once without double-apply');
  });

  testWidgets('toolbar zoom controls and Ctrl+=/Ctrl+-/Ctrl+0 zoom and fit',
      (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final vp = CanvasViewport();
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
          library: FakeLibraryBackend(isConfigured: true),
          viewport: vp,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final fitScale = vp.scale;
    // Toolbar Zoom in button
    await tester.tap(find.byTooltip('Zoom in (Ctrl+=)'));
    await tester.pump();
    expect(vp.scale, closeTo(fitScale * 1.25, 0.01));
    // Toolbar zoom percentage chip stays compact and opens the Fit width /
    // Fit height popout on a single click.
    final zoomPctFinder = find.byTooltip('Zoom fit options (Ctrl+0)');
    expect(tester.getRect(zoomPctFinder).width, lessThan(90),
        reason: 'zoom percent button must stay compact inside Wrap toolbar');
    await tester.tap(zoomPctFinder);
    await tester.pumpAndSettle();
    expect(find.text('Fit width'), findsOneWidget);
    expect(find.text('Fit height'), findsOneWidget);
    await tester.tap(find.text('Fit height'));
    await tester.pumpAndSettle();
    final fitHeightScale = vp.scale;
    expect(fitHeightScale, lessThan(fitScale),
        reason: 'on landscape window, fit-height scale is smaller than fit-width');
    await tester.tap(zoomPctFinder);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fit width'));
    await tester.pumpAndSettle();
    expect(vp.scale, closeTo(fitScale, 0.01));
    // Keyboard Ctrl+= zooms in, Ctrl+- zooms out, Ctrl+0 resets
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.equal);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.equal);
    await tester.pump();
    expect(vp.scale, greaterThan(fitScale));
    final zoomedIn = vp.scale;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.minus);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.minus);
    await tester.pump();
    expect(vp.scale, lessThan(zoomedIn));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.digit0);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.digit0);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(vp.scale, closeTo(fitScale, 0.01));
  });

  testWidgets('shape select drag builds a mask and the bar copies it',
      (tester) async {
    final sel = FakeSelectionBackend();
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
          selectionBackend: sel,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Select — long-press for shapes'));
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final gesture = await tester.startGesture(
      Offset(canvas.left + 60, canvas.top + 60),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(Offset(canvas.left + 140, canvas.top + 120));
    await gesture.up();
    // pump (not settle): the marching-ants timer keeps scheduling frames
    await tester.pump();
    await tester.pump();
    expect(sel.shapeCalls, hasLength(1));
    expect(sel.shapeCalls.single, startsWith('rect:'));
    expect(find.byTooltip('Copy selection'), findsOneWidget);
    // Flip vertical rotates Icons.flip 90° so it is distinct from Flip horizontal.
    expect(
      find.descendant(
        of: find.byTooltip('Flip vertical'),
        matching: find.byType(RotatedBox),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byTooltip('Flip horizontal'),
        matching: find.byType(RotatedBox),
      ),
      findsNothing,
    );
    await tester.tap(find.byTooltip('Copy selection'));
    await tester.pump();
    expect(sel.extractCalls, hasLength(1));
    await tester.tap(find.byTooltip('Paste selection'));
    await tester.pump();
    await tester.pump();
    // Paste creates an interactive floating paste with transform handles.
    expect(find.byKey(const Key('floating-paste-overlay')), findsOneWidget);
    await tester.tap(find.byTooltip('Apply paste'));
    await tester.pump();
    expect(sel.pasteCalls, hasLength(1));
    await tester.pumpAndSettle();
  });

  testWidgets(
      'left sidebar shows page thumbnails, collapsible cells under thumbnail, '
      'and collapses to left edge', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final lib = FakeLibraryBackend(isConfigured: true);
    const book = BookMetaDto(id: 'b1', title: 'T', rtl: false, updatedAt: 'n');
    await tester.pumpWidget(
      MaterialApp(
        home: EditorShell(
          book: book,
          backend: FakeRasterBackend(),
          library: lib,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('page-thumbnail-sidebar')), findsOneWidget);
    expect(find.byKey(const Key('page-thumb-p1')), findsOneWidget);
    // Add a cell via Cells popout: it appears in a collapsible list under the
    // p1 thumbnail, not as an InputChip strip in the drawing area.
    await tester.tap(find.text('Cells'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add cell'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-cell-confirm')));
    await tester.pumpAndSettle();
    expect(find.byType(InputChip), findsNothing);
    final sidebar = find.byKey(const Key('page-thumbnail-sidebar'));
    expect(
      find.descendant(of: sidebar, matching: find.text('cell-1')),
      findsOneWidget,
    );
    // Collapse the cells list under p1 thumbnail
    await tester.tap(find.byKey(const Key('cells-toggle-p1')));
    await tester.pump();
    expect(
      find.descendant(of: sidebar, matching: find.text('cell-1')),
      findsNothing,
    );
    // Re-expand it
    await tester.tap(find.byKey(const Key('cells-toggle-p1')));
    await tester.pump();
    expect(
      find.descendant(of: sidebar, matching: find.text('cell-1')),
      findsOneWidget,
    );
    // Sidebar divider rail starts with left-pointing triangle; clicking hides
    // thumbnails, moves rail to x=0, and flips triangle to point right.
    expect(find.byKey(const Key('sidebar-tri-left')), findsOneWidget);
    final railBefore =
        tester.getRect(find.byKey(const Key('sidebar-collapse-rail')));
    expect(railBefore.left, greaterThan(100));
    await tester.tap(find.byKey(const Key('sidebar-collapse-rail')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('page-thumbnail-sidebar')), findsNothing);
    expect(find.byKey(const Key('sidebar-tri-right')), findsOneWidget);
    final railCollapsed =
        tester.getRect(find.byKey(const Key('sidebar-collapse-rail')));
    expect(railCollapsed.left, closeTo(0, 0.5));
    // Clicking again restores the thumbnail sidebar.
    await tester.tap(find.byKey(const Key('sidebar-collapse-rail')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('page-thumbnail-sidebar')), findsOneWidget);
    expect(find.byKey(const Key('sidebar-tri-left')), findsOneWidget);
  });

  testWidgets(
      'toolbar autohide uses top-right corner handle, dismisses on first '
      'canvas touch without marking, and shrinks drawing area when unpinned',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = FakeRasterBackend();
    const book = BookMetaDto(id: 'b1', title: 'T', rtl: false, updatedAt: 'n');
    await tester.pumpWidget(
      MaterialApp(
        home: EditorShell(
          book: book,
          backend: backend,
          library: FakeLibraryBackend(isConfigured: true),
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final dockedHeight = tester.getRect(find.byType(RasterPane)).height;
    // Enable autohide: toolbar hides, canvas grows, top-right handle appears.
    await tester.tap(find.byKey(const Key('toolbar-autohide-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('toolbar-autohide-handle')), findsOneWidget);
    expect(find.byKey(const Key('toolbar-autohide-toggle')), findsNothing);
    final expandedHeight = tester.getRect(find.byType(RasterPane)).height;
    expect(expandedHeight, greaterThan(dockedHeight));
    // Tap top-right handle: toolbar expands as overlay.
    await tester.tap(find.byKey(const Key('toolbar-autohide-handle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('toolbar-autohide-toggle')), findsOneWidget);
    // Switch to Pen, then touch/drag the drawing area: that initial touch must
    // ONLY hide the toolbar and must NOT draw any mark.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB);
    await tester.pump();
    final canvas = tester.getRect(find.byType(RasterPane));
    final touch = await tester.startGesture(
      canvas.center,
      kind: PointerDeviceKind.mouse,
    );
    await touch.moveBy(const Offset(50, 30));
    await touch.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('toolbar-autohide-handle')), findsOneWidget);
    expect(backend.pushes, isEmpty,
        reason: 'initial touch hiding autohide toolbar must not draw');
    // Re-expand toolbar and deselect autohide while visible: toolbar stays
    // visible and the drawing area shrinks back to docked height.
    await tester.tap(find.byKey(const Key('toolbar-autohide-handle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('toolbar-autohide-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('toolbar-autohide-toggle')), findsOneWidget);
    expect(find.byKey(const Key('toolbar-autohide-handle')), findsNothing);
    expect(tester.getRect(find.byType(RasterPane)).height,
        closeTo(dockedHeight, 1.0));
  });

  testWidgets(
      'select is initial tool with no marks, hover cursor tracks tool tip, '
      'and smart paste places at cursor or scales to a new selection',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = FakeRasterBackend();
    final sel = FakeSelectionBackend();
    final vp = CanvasViewport();
    const book = BookMetaDto(id: 'b1', title: 'T', rtl: false, updatedAt: 'n');
    await tester.pumpWidget(
      MaterialApp(
        home: EditorShell(
          book: book,
          backend: backend,
          library: FakeLibraryBackend(isConfigured: true),
          selectionBackend: sel,
          viewport: vp,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    // Hover over canvas: tool hover cursor renders with top point at pointer.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: canvas.center);
    await tester.pump();
    final hoverPt = Offset(canvas.left + 200, canvas.top + 180);
    await mouse.moveTo(hoverPt);
    await tester.pump();
    final cursorFinder = find.byKey(const Key('tool-hover-cursor'));
    expect(cursorFinder, findsOneWidget);
    final cursorRect = tester.getRect(cursorFinder);
    expect(cursorRect.top, closeTo(hoverPt.dy, 1.0));
    expect(cursorRect.center.dx, closeTo(hoverPt.dx, 1.0));
    // Drag immediately on open (initial tool = Select): selects, NEVER draws.
    sel.nextMask = SelMaskDto(
      ox: 100,
      oy: 100,
      w: 20,
      h: 20,
      data: Uint8List(400),
      edge: Uint32List.fromList([0]),
    );
    final drag1 = await tester.startGesture(
      Offset(canvas.left + 80, canvas.top + 80),
      kind: PointerDeviceKind.mouse,
    );
    await drag1.moveTo(Offset(canvas.left + 160, canvas.top + 140));
    await drag1.up();
    await tester.pump();
    await tester.pump();
    expect(backend.begunTools, isEmpty, reason: 'select must never draw');
    expect(sel.shapeCalls, hasLength(1));
    // Copy, then hover at a target cursor position and Paste -> pastes centered
    // at cursor, then move by dragging the floating object and Apply.
    await tester.tap(find.byTooltip('Copy selection'));
    await tester.pump();
    final pasteCursor = Offset(canvas.left + 320, canvas.top + 240);
    await mouse.moveTo(pasteCursor);
    await tester.pump();
    await tester.tap(find.byTooltip('Paste selection'));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('floating-paste-overlay')), findsOneWidget);
    // Drag the floating pasted object by (+60, +40) screen px to verify handles move it.
    final movePaste = await tester.startGesture(
      pasteCursor,
      kind: PointerDeviceKind.mouse,
    );
    await movePaste.moveBy(const Offset(60, 40));
    await movePaste.up();
    await tester.pump();
    await tester.tap(find.byTooltip('Apply paste'));
    await tester.pump();
    expect(sel.pastedClips, hasLength(1));
    final expectedPage =
        vp.screenToPage((pasteCursor + const Offset(60, 40)) - canvas.topLeft);
    // Clip is 20x20 centered on cursor -> ox = center.dx - 10.
    expect(sel.pastedClips.first.ox.toDouble(),
        closeTo(expectedPage.dx - 10.0, 2.0),
        reason: 'cursor paste + handle drag places the copy where moved');
    // Draw a NEW 80x60 selection area after copying, then Paste + Apply ->
    // scales the copied object to the newly drawn selection size!
    sel.nextMask = SelMaskDto(
      ox: 200,
      oy: 250,
      w: 80,
      h: 60,
      data: Uint8List(80 * 60),
      edge: Uint32List.fromList([0]),
    );
    final drag2 = await tester.startGesture(
      Offset(canvas.left + 100, canvas.top + 100),
      kind: PointerDeviceKind.mouse,
    );
    await drag2.moveTo(Offset(canvas.left + 220, canvas.top + 180));
    await drag2.up();
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byTooltip('Paste selection'));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byTooltip('Apply paste'));
    await tester.pump();
    expect(sel.pastedClips, hasLength(2));
    expect(sel.pastedClips.last.width, 80,
        reason: 'paste after new selection scales width to new selection');
    expect(sel.pastedClips.last.height, 60,
        reason: 'paste after new selection scales height to new selection');
    // Long-press Select button opens shape + Magic select popup.
    await tester.longPress(find.byTooltip('Select — long-press for shapes'));
    await tester.pumpAndSettle();
    expect(find.text('Rectangle'), findsOneWidget);
    expect(find.text('Magic select'), findsOneWidget);
    await tester.tap(find.text('Magic select'));
    await tester.pumpAndSettle();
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
    await tester.tap(find.text('Cells'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Layout'));
    await tester.pumpAndSettle();
    expect(find.text('Page layout'), findsOneWidget);
    expect(find.text('2 panels (stacked)'), findsOneWidget);
    await tester.tap(find.text('2 panels (stacked)'));
    await tester.pumpAndSettle();
    expect(lib.appliedTemplates, ['b1/p1/grid-2']);
  });

  testWidgets('page setup dialog adjusts gutter and border width',
      (tester) async {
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
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Page setup'));
    await tester.pumpAndSettle();
    expect(find.text('Page setup'), findsOneWidget);
    expect(find.text('Gutter: 20'), findsOneWidget);
    expect(find.text('Border: 2.0'), findsOneWidget);
    expect(find.text('Border color: black'), findsOneWidget);
    // drag the border slider (second one) right to raise the width
    await tester.drag(find.byType(Slider).last, const Offset(60, 0));
    await tester.pumpAndSettle();
    expect(find.text('Border: 2.0'), findsNothing);
    // pick red for the page-wide border line color
    await tester.tap(find.byKey(const ValueKey<String>('page-border-color-red')));
    await tester.pumpAndSettle();
    expect(find.text('Border color: red'), findsOneWidget);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(lib.setupCalls, hasLength(1));
    final call = lib.setupCalls.single;
    expect(call.$1, 'b1');
    expect(call.$2, 'p1');
    expect(call.$3, 20, reason: 'gutter untouched');
    expect(call.$4, greaterThan(2), reason: 'border slider moved right');
    expect(call.$5, '#D32F2F', reason: 'border color saved as hex');
  });

  testWidgets(
      'vertex editing exposes all 4 rect corners and drags without select box',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final lib = FakeLibraryBackend(isConfigured: true);
    lib.pagesByBook['b1'] = [const PageRefDto(id: 'p1', docId: 'b1--p1')];
    lib.cellsByPage['b1/p1'] = [
      '{"id":"cell-1","shape":{"kind":"rect","points":[200,200,800,600]}}',
    ];
    final sel = FakeSelectionBackend();
    final vp = CanvasViewport();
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
          selectionBackend: sel,
          viewport: vp,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Select cell-1 in the left sidebar and enter vertex-edit mode while the
    // default Select tool is still active.
    await tester.tap(find.text('cell-1'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('selected-cell-bar')), findsOneWidget);

    await tester.tap(find.byTooltip('Edit vertices of cell-1'));
    await tester.pumpAndSettle();

    // Verify the overlay painter receives all 4 corners of the rect cell.
    final overlayWidget = tester.widget<CustomPaint>(
      find.byKey(const Key('cell-overlay-paint')),
    );
    final dynamic painter = overlayWidget.painter;
    expect((painter.handles as List<Offset>).length, 4,
        reason: 'rect cells must expose handles on all 4 corners');

    // Drag the top-right corner (index 1: page (800, 200)) to the right using
    // a mouse gesture — must drag the vertex instead of drawing a select box.
    final paneBox = tester.getTopLeft(find.byKey(const Key('cell-overlay-paint')));
    final handleScreen = paneBox + vp.pageToScreen(const Offset(800, 200));
    final targetScreen = handleScreen + const Offset(40, 20);
    final gesture = await tester.startGesture(
      handleScreen,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(targetScreen);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(sel.shapeCalls, isEmpty,
        reason: 'dragging a vertex handle must not draw a selection box');
    expect(lib.moveVertexCalls, hasLength(1));
    final mv = lib.moveVertexCalls.single;
    expect(mv.$3, 'cell-1');
    expect(mv.$4, 1, reason: 'index 1 corresponds to the top-right corner');
    expect(mv.$5, greaterThan(800));
  });

  testWidgets(
      'cell style dialog picks a border line style that persists across reopen',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final lib = FakeLibraryBackend(isConfigured: true);
    lib.pagesByBook['b1'] = [const PageRefDto(id: 'p1', docId: 'b1--p1')];
    lib.cellsByPage['b1/p1'] = [
      '{"id":"cell-1","shape":{"kind":"rect","points":[100,100,600,500]}}',
    ];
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
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('cell-1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Cell style'));
    await tester.pumpAndSettle();

    // The line-style picker offers all five styles; pick Dashed + texture.
    expect(find.byKey(const Key('cell-style-picker')), findsOneWidget);
    await tester.tap(find.byKey(const Key('cell-style-dashed')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cell-style-texture-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(lib.cellStyleCalls, hasLength(1));
    final st = lib.cellStyleCalls.single;
    expect(st.borderStyle, 'dashed');
    expect(st.borderTexture, isTrue);
    // The keys land in the persisted cell JSON…
    final cellJson =
        jsonDecode(lib.cellsByPage['b1/p1']!.single) as Map<String, dynamic>;
    expect(cellJson['borderStyle'], 'dashed');
    expect(cellJson['borderTexture'], isTrue);

    // …and the reopened dialog shows them selected (dialog reads the keys).
    await tester.tap(find.byTooltip('Cell style'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ChoiceChip>(find.byKey(const Key('cell-style-dashed'))).selected,
      isTrue,
    );
    expect(
      tester
          .widget<SwitchListTile>(find.byKey(const Key('cell-style-texture-switch')))
          .value,
      isTrue,
    );
    // Dismiss without applying: no second call.
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(lib.cellStyleCalls, hasLength(1));
  });

  testWidgets(
      'cell style dialog sets custom border, disables gutter, and toggles on top/bottom',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final lib = FakeLibraryBackend(isConfigured: true);
    lib.pagesByBook['b1'] = [const PageRefDto(id: 'p1', docId: 'b1--p1')];
    lib.cellsByPage['b1/p1'] = [
      '{"id":"cell-1","shape":{"kind":"rect","points":[100,100,600,500]}}',
    ];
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
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('cell-1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Cell style'));
    await tester.pumpAndSettle();

    expect(find.text('Cell style — cell-1'), findsOneWidget);
    // Enable custom thickness (+0.5 per click) & custom color.
    await tester.tap(find.byKey(const Key('cell-custom-width-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cell-border-width-inc')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cell-border-width-inc')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cell-border-width-dec')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('cell-custom-color-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('cell-border-color-blue')));
    await tester.pumpAndSettle();

    // Stacking control only appears once Gutter is turned off.
    expect(find.byKey(const Key('cell-stacking-segmented')), findsNothing);
    await tester.tap(find.byKey(const Key('cell-gutter-switch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cell-stacking-segmented')), findsOneWidget);

    await tester.tap(find.text('On bottom'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(lib.cellStyleCalls, hasLength(1));
    final st = lib.cellStyleCalls.single;
    expect(st.cellId, 'cell-1');
    expect(st.borderWidth, 2.5);
    expect(st.borderColor, '#1976D2');
    expect(st.gutterEnabled, isFalse);
    expect(st.gutterWidth, isNull);
    expect(st.onTop, isFalse);

    // Re-open Cell style, turn Gutter back ON, enable Custom gutter width,
    // step +1 / +1 / -1 px, and apply.
    await tester.tap(find.byTooltip('Cell style'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cell-gutter-switch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cell-custom-gutter-switch')), findsOneWidget);
    await tester.tap(find.byKey(const Key('cell-custom-gutter-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cell-gutter-width-inc')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cell-gutter-width-inc')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cell-gutter-width-dec')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(lib.cellStyleCalls, hasLength(2));
    expect(lib.cellStyleCalls.last.gutterEnabled, isTrue);
    expect(lib.cellStyleCalls.last.gutterWidth, 21.0);
  });

  testWidgets(
      'add cell dialog creates circle/oval, triangle, and configurable-point trapezoid',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final lib = FakeLibraryBackend(isConfigured: true);
    lib.pagesByBook['b1'] = [const PageRefDto(id: 'p1', docId: 'b1--p1')];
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
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Circle / Oval
    await tester.tap(find.text('Cells'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add cell'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('add-cell-circle')), findsOneWidget);
    expect(find.byKey(const Key('add-cell-rect')), findsOneWidget);
    expect(find.byKey(const Key('add-cell-triangle')), findsOneWidget);
    expect(find.byKey(const Key('add-cell-trapezoid')), findsOneWidget);
    expect(find.byKey(const Key('add-cell-custom')), findsOneWidget);
    expect(find.byKey(const Key('add-cell-freehand')), findsOneWidget);
    await tester.tap(find.byKey(const Key('add-cell-circle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-cell-confirm')));
    await tester.pumpAndSettle();
    expect(lib.addShapeCalls.last.$3, 'ellipse');
    // Newly created circle is selected in cellEdit mode with 8 handles (oval stretching).
    final overlay = tester.widget<CustomPaint>(
      find.byKey(const Key('cell-overlay-paint')),
    );
    final dynamic painter = overlay.painter;
    final gizmo = painter.gizmo as CellTransformGizmo;
    expect(gizmo.resizeHandles.length, 8,
        reason: 'circle/oval must expose cardinal + corner handles to stretch into oval');

    // 2. Triangle (3 points)
    await tester.tap(find.text('Cells'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add cell'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-cell-triangle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-cell-confirm')));
    await tester.pumpAndSettle();
    expect(lib.addShapeCalls.last.$3, 'polygon');
    expect(lib.addShapeCalls.last.$4.length, 6);

    // 3. Trapezoid with configurable point count (drag slider up -> >4 points)
    await tester.tap(find.text('Cells'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add cell'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-cell-trapezoid')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('add-cell-points-slider')), findsOneWidget);
    await tester.drag(
      find.byKey(const Key('add-cell-points-slider')),
      const Offset(80, 0),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-cell-confirm')));
    await tester.pumpAndSettle();
    expect(lib.addShapeCalls.last.$3, 'polygon');
    expect(lib.addShapeCalls.last.$4.length, greaterThan(8),
        reason: 'increasing points slider creates N-point polygon');
  });

  testWidgets(
      'custom polygon closes on clicking start handle; freehand closes on start handle and disables vertex editing',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final lib = FakeLibraryBackend(isConfigured: true);
    lib.pagesByBook['b1'] = [const PageRefDto(id: 'p1', docId: 'b1--p1')];
    final vp = CanvasViewport();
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
          viewport: vp,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Custom polygon: click 3 points, then click back on start handle to close.
    await tester.tap(find.text('Cells'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add cell'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-cell-custom')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-cell-confirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('custom-cell-banner')), findsOneWidget);

    final paneTopLeft =
        tester.getTopLeft(find.byKey(const Key('cell-overlay-paint')));
    final p1 = paneTopLeft + vp.pageToScreen(const Offset(300, 300));
    final p2 = paneTopLeft + vp.pageToScreen(const Offset(700, 300));
    final p3 = paneTopLeft + vp.pageToScreen(const Offset(500, 700));
    for (final pt in [p1, p2, p3, p1]) {
      final g = await tester.startGesture(pt, kind: PointerDeviceKind.mouse);
      await tester.pump();
      await g.up();
      await tester.pumpAndSettle();
    }
    expect(find.byKey(const Key('custom-cell-banner')), findsNothing,
        reason: 'clicking start handle must close and finish custom polygon');
    expect(lib.addShapeCalls, hasLength(1));
    expect(lib.addShapeCalls.last.$3, 'polygon');
    expect(lib.addShapeCalls.last.$4.length, 6);

    // Freehand: draw from start handle around a loop and back to start handle.
    await tester.tap(find.text('Cells'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add cell'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-cell-freehand')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-cell-confirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('freehand-cell-banner')), findsOneWidget);

    final center = paneTopLeft + vp.pageToScreen(const Offset(900, 900));
    const r = 60.0;
    final start = center + const Offset(r, 0);
    final fg = await tester.startGesture(start, kind: PointerDeviceKind.mouse);
    await tester.pump();
    for (var i = 1; i <= 12; i++) {
      final a = (2 * 3.1415926535 * i) / 12;
      final dx = r * (i == 12 ? 1.0 : (a == 0 ? 1.0 : (i == 3 ? 0.0 : (i == 6 ? -1.0 : (i == 9 ? 0.0 : (i < 3 || i > 9 ? 0.7 : -0.7))))));
      final dy = r * (i == 12 ? 0.0 : (i == 3 ? 1.0 : (i == 6 ? 0.0 : (i == 9 ? -1.0 : (i < 6 ? 0.7 : -0.7)))));
      await fg.moveTo(center + Offset(dx, dy));
      await tester.pump();
    }
    await fg.up();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('freehand-cell-banner')), findsNothing,
        reason: 'returning to start handle must complete freehand cell');
    expect(lib.addShapeCalls.last.$3, 'freehand');

    // Freehand cell must NOT expose vertex handles or Edit vertices button,
    // only resize, rotate, flip, and move.
    expect(find.byTooltip('Edit vertices'), findsNothing);
    final overlay = tester.widget<CustomPaint>(
      find.byKey(const Key('cell-overlay-paint')),
    );
    final dynamic painter = overlay.painter;
    final gizmo = painter.gizmo as CellTransformGizmo;
    expect(gizmo.vertexHandles, isEmpty,
        reason: 'freehand cells disallow individual vertex pulling');
    expect(gizmo.resizeHandles.length, 8);

    // Flip horizontal works on the freehand cell.
    await tester.tap(find.byTooltip('Flip cell horizontal'));
    await tester.pumpAndSettle();
    expect(lib.updateShapeCalls, hasLength(1));
    expect(lib.updateShapeCalls.single.$4, 'freehand');
  });

  testWidgets(
      'move cell icon highlights on hover, drags with live reform, and inline bar edits thickness, color, and stacking',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final lib = FakeLibraryBackend(isConfigured: true);
    lib.pagesByBook['b1'] = [const PageRefDto(id: 'p1', docId: 'b1--p1')];
    lib.cellsByPage['b1/p1'] = [
      '{"id":"cell-1","shape":{"kind":"rect","points":[200,200,600,600]}}',
      '{"id":"cell-2","shape":{"kind":"rect","points":[700,200,1100,600]}}',
    ];
    final vp = CanvasViewport();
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
          viewport: vp,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Activate Move / edit cells icon in toolbar.
    await tester.tap(find.byKey(const Key('tool-cell-edit')));
    await tester.pumpAndSettle();

    // Hover over cell-1 -> border highlight activates on cell-1.
    final paneTopLeft =
        tester.getTopLeft(find.byKey(const Key('cell-overlay-paint')));
    final cellCenter = paneTopLeft + vp.pageToScreen(const Offset(400, 400));
    final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await hover.addPointer(location: Offset.zero);
    addTearDown(hover.removePointer);
    await hover.moveTo(cellCenter);
    await tester.pumpAndSettle();
    final dynamic hoverPainter = tester
        .widget<CustomPaint>(find.byKey(const Key('cell-overlay-paint')))
        .painter;
    expect(hoverPainter.hoveredCellId, 'cell-1');

    // Click and drag cell-1 right -> live previewReform fires and updateShape commits.
    final drag =
        await tester.startGesture(cellCenter, kind: PointerDeviceKind.mouse);
    await tester.pump();
    await drag.moveTo(cellCenter + const Offset(50, 0));
    await tester.pumpAndSettle();
    await drag.up();
    await tester.pumpAndSettle();
    expect(lib.previewReformCalls, greaterThan(0),
        reason: 'dragging a cell dynamically previews neighbor reforming');
    expect(lib.updateShapeCalls, hasLength(1));
    expect(lib.updateShapeCalls.single.$3, 'cell-1');

    // Inline cell bar: -/+ steppers change border thickness by 0.5 px and
    // gutter by 1 px, color picker changes color, and stacking toggles.
    expect(find.byKey(const Key('selected-cell-bar')), findsOneWidget);
    await tester.tap(find.byKey(const Key('inline-cell-border-inc')));
    await tester.pumpAndSettle();
    expect(lib.cellStyleCalls, isNotEmpty);
    expect(lib.cellStyleCalls.last.borderWidth, 2.5);
    await tester.tap(find.byKey(const Key('inline-cell-border-dec')));
    await tester.pumpAndSettle();
    expect(lib.cellStyleCalls.last.borderWidth, 2.0);
    await tester.tap(find.byKey(const Key('inline-cell-border-inc')));
    await tester.pumpAndSettle();
    expect(lib.cellStyleCalls.last.borderWidth, 2.5);

    await tester.tap(find.byKey(const Key('inline-cell-border-color')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Swatch: red'));
    await tester.pumpAndSettle();
    expect(lib.cellStyleCalls.last.borderColor, '#D32F2F');

    expect(find.text('In front'), findsOneWidget);
    await tester.tap(find.byKey(const Key('inline-cell-stacking-btn')));
    await tester.pumpAndSettle();
    expect(lib.cellStyleCalls.last.onTop, isFalse);
    expect(find.text('Behind'), findsOneWidget);

    // Inline gutter -/+ stepper adjusts custom gutter width by 1 px per click.
    await tester.tap(find.byKey(const Key('inline-cell-gutter-inc')));
    await tester.pumpAndSettle();
    expect(lib.cellStyleCalls.last.gutterWidth, 21.0);
    await tester.tap(find.byKey(const Key('inline-cell-gutter-dec')));
    await tester.pumpAndSettle();
    expect(lib.cellStyleCalls.last.gutterWidth, 20.0);
    await tester.tap(find.byKey(const Key('inline-cell-gutter-dec')));
    await tester.pumpAndSettle();
    expect(lib.cellStyleCalls.last.gutterWidth, 19.0);
  });

  testWidgets(
      'page clear dialog asks whether to remove cells, and sidebar hover/click highlights blue and activates edit mode',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final lib = FakeLibraryBackend(isConfigured: true);
    lib.pagesByBook['b1'] = [const PageRefDto(id: 'p1', docId: 'b1--p1')];
    lib.cellsByPage['b1/p1'] = [
      '{"id":"cell-1","shape":{"kind":"rect","points":[120,120,520,520]}}',
    ];
    final sel = FakeSelectionBackend();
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
          selectionBackend: sel,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Hover over cell-1 in the left sidebar -> overlay gets sidebarHoveredCellId (blue outline).
    final sidebarCell = find.descendant(
      of: find.byKey(const Key('page-thumbnail-sidebar')),
      matching: find.text('cell-1'),
    );
    final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await hover.addPointer(location: Offset.zero);
    addTearDown(hover.removePointer);
    await hover.moveTo(tester.getCenter(sidebarCell));
    await tester.pumpAndSettle();
    final dynamic pHover = tester
        .widget<CustomPaint>(find.byKey(const Key('cell-overlay-paint')))
        .painter;
    expect(pHover.sidebarHoveredCellId, 'cell-1');

    // Clicking cell-1 in the left sidebar activates cellEdit mode (gizmo + inline bar).
    await tester.tap(sidebarCell);
    await tester.pumpAndSettle();
    final dynamic pEdit = tester
        .widget<CustomPaint>(find.byKey(const Key('cell-overlay-paint')))
        .painter;
    expect(pEdit.gizmo, isNotNull,
        reason: 'clicking a cell in the sidebar must activate edit mode');
    expect(find.byKey(const Key('selected-cell-bar')), findsOneWidget);

    // Page -> Clear asks whether to also remove cells; checking it deletes cell-1.
    await tester.tap(find.text('Page'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('clear-remove-cells-checkbox')), findsOneWidget);
    await tester.tap(find.byKey(const Key('clear-remove-cells-checkbox')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Clear'));
    await tester.pumpAndSettle();
    expect(sel.eraseCalls, hasLength(1));
    expect(lib.cellsByPage['b1/p1'], isEmpty,
        reason: 'checking Also remove cells deletes all cells on the page');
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
      // condition-based wait: the share chain includes real temp-file IO +
      // cleanupTempExport; wait until both share and cleanup finish so the
      // busy LinearProgressIndicator is gone before pumpAndSettle.
      for (var i = 0; i < 80; i++) {
        await tester.pump();
        if (share.shared.isNotEmpty &&
            find.byKey(const Key('remote-activity-indicator')).evaluate().isEmpty) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(share.shared, isNotEmpty);
    expect(exp.calls, ['pdf@92'], reason: 'email path still encodes via export()');
  });

  testWidgets('export dialog: whole-book scope exports CBZ and webtoon via saveBook',
      (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    final exp = FakeExportBackend();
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
          providers: FakeProvidersBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Export'));
    await tester.pumpAndSettle();
    expect(find.text('Export page'), findsOneWidget);
    // Switch to whole-book scope: formats become PDF/CBZ, title follows.
    await tester.tap(find.byKey(const Key('export-scope-book')));
    await tester.pumpAndSettle();
    expect(find.text('Export book'), findsOneWidget);
    expect(find.byKey(const Key('export-format-cbz')), findsOneWidget);
    expect(find.byKey(const Key('export-format-png')), findsNothing);
    // CBZ stores full-size PNGs — the quality slider (a PDF raster scale) hides.
    await tester.tap(find.text('CBZ (comic book archive)'));
    await tester.pumpAndSettle();
    expect(find.text('Quality'), findsNothing);
    await tester.runAsync(() async {
      await tester.tap(find.text('Save export'));
      for (var i = 0; i < 40 && exp.bookSaved.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('Saved to library:'), findsOneWidget);
    expect(exp.bookSaved, ['exports/b1-book.cbz']);
    expect(exp.saved, isEmpty, reason: 'book scope never uses the page save');

    // Webtoon strip: same book flow, rel path carries the .png extension.
    await tester.tap(find.byKey(const Key('export-format-webtoon')));
    await tester.pumpAndSettle();
    expect(find.text('Quality'), findsNothing,
        reason: 'the strip is a fixed 1080px stack — no raster scale');
    await tester.runAsync(() async {
      await tester.tap(find.text('Save export'));
      for (var i = 0; i < 40 && exp.bookSaved.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(exp.bookSaved, ['exports/b1-book.cbz', 'exports/b1-book.png']);

    // Back to page scope: page formats return and book formats reset to pdf.
    await tester.tap(find.byKey(const Key('export-scope-page')));
    await tester.pumpAndSettle();
    expect(find.text('Export page'), findsOneWidget);
    expect(find.byKey(const Key('export-format-png')), findsOneWidget);
    expect(find.text('Quality'), findsOneWidget);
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

  testWidgets(
      'export dialog disables email on unsupported platform with tooltip and message, and activates folder icon after export',
      (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    final exp = FakeExportBackend();
    final share = FakeShareBackend(isSupported: false);
    final prov = FakeProvidersBackend();
    prov.rows[1] = const ProviderRow(
      kind: 'webdav',
      label: 'WebDAV',
      configured: true,
      available: true,
      url: 'https://cloud.example/dav/gutterpen',
    );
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
          providers: prov,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Export'));
    await tester.pumpAndSettle();

    // Email button is disabled/greyed out, wrapped with tooltip, and tapping it
    // shows the manual local-export guidance at the bottom without calling share.
    final emailBtn = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Email'),
    );
    expect(emailBtn.onPressed, isNull,
        reason: 'Email button must be disabled on unsupported platforms');
    expect(find.byTooltip(kEmailUnsupportedMessage), findsOneWidget);

    await tester.tap(find.byKey(const Key('export-email-disabled-tap')));
    await tester.pumpAndSettle();
    expect(find.text(kEmailUnsupportedMessage), findsOneWidget);
    expect(share.shared, isEmpty);

    // Folder icon starts disabled before any export.
    final folderBefore = tester.widget<IconButton>(
      find.byKey(const Key('export-open-location-btn')),
    );
    expect(folderBefore.onPressed, isNull);

    // Save locally -> folder icon activates and opens the enclosing exports/ dir.
    await tester.tap(find.text('Save export'));
    await tester.pumpAndSettle();
    final folderAfterLocal = tester.widget<IconButton>(
      find.byKey(const Key('export-open-location-btn')),
    );
    expect(folderAfterLocal.onPressed, isNotNull);
    await tester.tap(find.byKey(const Key('export-open-location-btn')));
    await tester.pumpAndSettle();
    expect(share.opened, [Uri.directory('/fake/root/exports')]);

    // Switch to WebDAV and export -> folder icon opens the remote WebDAV URL.
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('WebDAV').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save export'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('export-open-location-btn')));
    await tester.pumpAndSettle();
    expect(
      share.opened.last,
      Uri.parse('https://cloud.example/dav/gutterpen/exports/'),
    );
  });

  testWidgets(
      'multiple uniquely-named endpoints work for configure, import, and export',
      (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    final exp = FakeExportBackend();
    final share = FakeShareBackend();
    final prov = FakeProvidersBackend()
      ..nextSync = const SyncSummary(pushed: 1, pulled: 3);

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

    // Open Storage providers and add two uniquely-named WebDAV endpoints.
    await tester.tap(find.byTooltip('Storage providers'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('WebDAV').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('storage-name-field')),
      'Home NAS',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'URL'),
      'dav://192.168.1.203:30035',
    );
    await tester.tap(find.text('Save & activate'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('storage-endpoint-webdav-home-nas')),
        findsOneWidget);
    expect(prov.configs['webdav-home-nas']!['url'], 'http://192.168.1.203:30035');

    // Attempt to create a second endpoint with a duplicate name (case-insensitive) -> rejected.
    await tester.tap(find.byKey(const Key('storage-new-endpoint-btn')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('storage-name-field')),
      'home nas',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'URL'),
      'https://work.example/dav',
    );
    await tester.tap(find.text('Save & activate'));
    await tester.pumpAndSettle();
    expect(find.textContaining('already exists'), findsOneWidget);

    // Change to a unique name -> second WebDAV endpoint succeeds.
    await tester.enterText(
      find.byKey(const Key('storage-name-field')),
      'Work NAS',
    );
    await tester.tap(find.text('Save & activate'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('storage-endpoint-webdav-home-nas')),
        findsOneWidget);
    expect(find.byKey(const Key('storage-endpoint-webdav-work-nas')),
        findsOneWidget);

    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    // Import dialog lets the user pick a specific named endpoint to import from.
    await tester.tap(find.byKey(const Key('shelf-import-btn')));
    await tester.pumpAndSettle();
    expect(find.text('Import from endpoint'), findsOneWidget);
    await tester.tap(find.byKey(const Key('import-endpoint-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Home NAS (WebDAV)').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import-confirm-btn')));
    await tester.pumpAndSettle();
    expect(prov.syncKinds.last, 'webdav-home-nas');
    expect(find.textContaining('Imported from Home NAS (WebDAV): pulled 3'),
        findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    // Export dialog also lets the user pick between both named endpoints and
    // opens that specific endpoint's URL when tapping the folder button.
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
          providers: prov,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Export'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Home NAS (WebDAV)').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save export'));
    await tester.pumpAndSettle();
    expect(prov.syncKinds.last, 'webdav-home-nas');
    expect(prov.syncPrefixes.last, 'exports/b1-p1.png',
        reason: 'remote export uploads only the exported file');
    await tester.tap(find.byKey(const Key('export-open-location-btn')));
    await tester.pumpAndSettle();
    expect(share.opened.last, Uri.parse('http://192.168.1.203:30035/exports/'));
  });

  testWidgets(
      'storage dialog tests connection before saving and shows progress indicator during test, sync, import, and export',
      (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    final prov = FakeProvidersBackend();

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
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('WebDAV').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('storage-name-field')),
      'Home NAS',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'URL'),
      'dav://192.168.1.203:30035',
    );

    // Hold the connection test open so we can verify the live progress indicator.
    final testGate = Completer<ProviderTestResult>();
    prov.pendingTest = testGate;
    await tester.tap(find.text('Save & activate'));
    await tester.pump();
    expect(find.byKey(const Key('remote-activity-indicator')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    // Fail the connection test -> endpoint must NOT be saved and trace is shown.
    testGate.complete(const ProviderTestResult(
      ok: false,
      message: 'Authentication failed (HTTP 401)',
      trace: ['PROPFIND http://192.168.1.203:30035/ -> HTTP 401 (8ms, 0B)'],
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('Connection test failed: Authentication failed'),
        findsOneWidget);
    expect(find.byKey(const Key('remote-trace-box')), findsOneWidget);
    expect(prov.configs, isEmpty,
        reason: 'failed connection test must block saving a broken endpoint');

    // Explicit Test button succeeds when credentials are valid.
    prov.pendingTest = null;
    prov.nextTest = const ProviderTestResult(
      ok: true,
      message: 'Connected (HTTP 207)',
      trace: ['PROPFIND http://192.168.1.203:30035/ -> HTTP 207 (5ms, 240B)'],
    );
    await tester.tap(find.byKey(const Key('storage-test-btn')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Connection OK: Connected (HTTP 207)'),
        findsOneWidget);

    // Save & activate now succeeds.
    await tester.tap(find.text('Save & activate'));
    await tester.pumpAndSettle();
    expect(prov.configs.containsKey('webdav-home-nas'), isTrue);

    // Progress indicator shows while Sync now is running.
    final syncGate = Completer<SyncSummary>();
    prov.pendingSync = syncGate;
    await tester.tap(find.text('Sync now'));
    await tester.pump();
    expect(find.byKey(const Key('remote-activity-indicator')), findsOneWidget);
    syncGate.complete(const SyncSummary(pushed: 2, pulled: 0));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('remote-activity-indicator')), findsNothing);
    expect(find.textContaining('Synced: pushed 2, pulled 0'), findsOneWidget);

    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    // Progress indicator shows while importing from endpoint.
    final importGate = Completer<SyncSummary>();
    prov.pendingSync = importGate;
    await tester.tap(find.byKey(const Key('shelf-import-btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import-confirm-btn')));
    await tester.pump();
    expect(find.byKey(const Key('remote-activity-indicator')), findsOneWidget);
    importGate.complete(const SyncSummary(pushed: 0, pulled: 1));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('remote-activity-indicator')), findsNothing);
  });

  test('exportDestinationUri resolves local, WebDAV, Google Drive, and iCloud URIs',
      () {
    const rows = [
      ProviderRow(
        id: 'webdav-home',
        name: 'Home',
        kind: 'webdav',
        label: 'Home (WebDAV)',
        configured: true,
        available: true,
        url: 'dav://192.168.1.203:30035',
      ),
      ProviderRow(
        id: 'webdav-work',
        name: 'Work',
        kind: 'webdav',
        label: 'Work (WebDAV)',
        configured: true,
        available: true,
        url: 'https://dav.example/files/',
      ),
      ProviderRow(
        kind: 'gdrive',
        label: 'Google Drive',
        configured: true,
        available: true,
        folder: 'folder_123',
      ),
    ];
    expect(
      exportDestinationUri(
        dest: 'local',
        libraryRoot: '/home/user/GutterPen',
        rows: rows,
      ),
      Uri.directory('/home/user/GutterPen/exports'),
    );
    expect(
      exportDestinationUri(
        dest: 'webdav-home',
        libraryRoot: '/home/user/GutterPen',
        rows: rows,
      ),
      Uri.parse('http://192.168.1.203:30035/exports/'),
    );
    expect(
      exportDestinationUri(
        dest: 'webdav-work',
        libraryRoot: '/home/user/GutterPen',
        rows: rows,
      ),
      Uri.parse('https://dav.example/files/exports/'),
    );
    expect(
      exportDestinationUri(
        dest: 'gdrive',
        libraryRoot: '/home/user/GutterPen',
        rows: rows,
      ),
      Uri.parse('https://drive.google.com/drive/folders/folder_123'),
    );
    expect(
      exportDestinationUri(
        dest: 'icloud',
        libraryRoot: '/home/user/GutterPen',
        rows: rows,
      ),
      Uri.parse('https://www.icloud.com/iclouddrive'),
    );
  });

  testWidgets(
      'custom stamps: long-hold manager with fullscreen edit, selection to stamp, single-click thumbnail dropdown, and bottom stamp bar transforms',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final lib = FakeLibraryBackend(isConfigured: true);
    final raster = FakeRasterBackend();
    final sel = FakeSelectionBackend();
    final stamps = FakeStampBackend();
    const tools = [
      ToolDto(
        id: 'core.pen',
        name: 'Pen',
        baseSize: 6.0,
        colorR: 16,
        colorG: 16,
        colorB: 20,
      ),
      ToolDto(
        id: 'core.eraser',
        name: 'Eraser',
        baseSize: 18.0,
        colorR: 255,
        colorG: 255,
        colorB: 255,
      ),
      ToolDto(
        id: 'core.stamp',
        name: 'Stamp',
        baseSize: 14.0,
        colorR: 30,
        colorG: 30,
        colorB: 34,
      ),
    ];
    const book = BookMetaDto(id: 'b1', title: 'T', rtl: false, updatedAt: 'n');
    await tester.pumpWidget(
      MaterialApp(
        home: EditorShell(
          book: book,
          backend: raster,
          library: lib,
          selectionBackend: sel,
          stampBackend: stamps,
          toolLoader: () async => tools,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Long-hold on Stamp tool opens the Custom stamps dialog.
    final stampToolBtn = find.byTooltip(
        'Stamp — click to pick, long-press to create/edit');
    expect(stampToolBtn, findsOneWidget);
    await tester.longPress(stampToolBtn);
    await tester.pumpAndSettle();
    expect(find.text('Custom stamps'), findsOneWidget);

    // Saving without a name is rejected.
    await tester.tap(find.byKey(const Key('stamp-save-btn')));
    await tester.pumpAndSettle();
    expect(find.text('Please enter a name for this stamp.'), findsOneWidget);

    // Enter a name, toggle full screen to edit with normal drawing tools, draw,
    // exit full screen, and save.
    await tester.enterText(
      find.byKey(const Key('stamp-name-field')),
      'Bolt',
    );
    await tester.tap(find.byKey(const Key('stamp-fullscreen-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('stamp-fullscreen-view')), findsOneWidget);
    expect(find.byKey(const Key('stamp-tool-core.pen')), findsOneWidget);
    expect(find.byKey(const Key('stamp-tool-fill')), findsOneWidget);

    final fsCanvas =
        tester.getRect(find.byKey(const Key('stamp-editor-canvas')));
    final g = await tester.startGesture(
      fsCanvas.center,
      kind: PointerDeviceKind.mouse,
    );
    await g.moveBy(const Offset(24, 16));
    await g.up();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('stamp-save-btn')));
    await tester.pumpAndSettle();
    expect(stamps.stamps, hasLength(1));
    expect(stamps.stamps.single.name, 'Bolt');

    // Exit full screen and verify Bolt appears in the saved list with delete.
    await tester.tap(find.byKey(const Key('stamp-fullscreen-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('stamp-list-item-stamp-1')), findsOneWidget);

    // Delete works and removes it from the list, then recreate Bolt for later.
    await tester.tap(find.byKey(const Key('stamp-delete-stamp-1')));
    await tester.pumpAndSettle();
    expect(stamps.deletedIds, ['stamp-1']);
    expect(stamps.stamps, isEmpty);

    await tester.enterText(
      find.byKey(const Key('stamp-name-field')),
      'Bolt',
    );
    await tester.tap(find.byKey(const Key('stamp-save-btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    // 2. Select something on the page and click "Turn into stamp" on the
    // selection context bar -> opens StampManagerDialog with the clip loaded.
    sel.nextMask = SelMaskDto(
      ox: 40,
      oy: 40,
      w: 36,
      h: 24,
      data: Uint8List(36 * 24),
      edge: Uint32List.fromList([0]),
    );
    final canvas = tester.getRect(find.byType(RasterPane));
    final selDrag = await tester.startGesture(
      Offset(canvas.left + 80, canvas.top + 80),
      kind: PointerDeviceKind.mouse,
    );
    await selDrag.moveTo(Offset(canvas.left + 160, canvas.top + 140));
    await selDrag.up();
    await tester.pump();
    await tester.pump();

    expect(find.byTooltip('Turn into stamp'), findsOneWidget);
    await tester.tap(find.byTooltip('Turn into stamp'));
    await tester.pumpAndSettle();
    expect(find.text('Custom stamps'), findsOneWidget);
    expect(stamps.loadedRgba, hasLength(1));
    expect(stamps.loadedRgba.single.$2, 36);
    expect(stamps.loadedRgba.single.$3, 24);

    // Name the selection stamp and click Use stamp -> immediately activates
    // Stamp tool, clears selection, and shows the bottom Stamp Context Bar.
    await tester.enterText(
      find.byKey(const Key('stamp-name-field')),
      'Starburst',
    );
    await tester.tap(find.byKey(const Key('stamp-use-btn')));
    await tester.pumpAndSettle();
    expect(stamps.stamps.map((s) => s.name), containsAll(['Starburst', 'Bolt']));
    expect(find.byKey(const Key('stamp-context-bar')), findsOneWidget);

    // 3. Single click on Stamp tool opens connected dropdown with thumbnails.
    await tester.tap(stampToolBtn);
    await tester.pumpAndSettle();
    expect(find.text('Starburst'), findsWidgets);
    expect(find.text('Bolt'), findsOneWidget);
    expect(find.byType(StampThumbnail), findsWidgets);
    await tester.tap(find.text('Bolt').last);
    await tester.pumpAndSettle();

    // 4. Bottom Stamp Context Bar: size, color tint, flip H/V, rotate 90, opacity.
    expect(find.byKey(const Key('stamp-context-bar')), findsOneWidget);
    await tester.tap(find.byKey(const Key('stamp-size-inc')));
    await tester.tap(find.byKey(const Key('stamp-flip-h')));
    await tester.tap(find.byKey(const Key('stamp-flip-v')));
    await tester.tap(find.byKey(const Key('stamp-rotate-90')));
    await tester.tap(find.byKey(const Key('stamp-opacity-dec')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('stamp-color-btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Swatch: red'));
    await tester.pumpAndSettle();

    // Stamp onto the canvas -> verifies transformed mask options reach backend.
    final stampTap = await tester.startGesture(
      canvas.center,
      kind: PointerDeviceKind.mouse,
    );
    await stampTap.up();
    await tester.pumpAndSettle();
    expect(raster.stampMaskCalls, isNotEmpty);
    final call = raster.stampMaskCalls.last;
    expect(call.flipH, isTrue);
    expect(call.flipV, isTrue);
    expect(call.rotateDeg, 90);
    expect(call.tintRgb, 0xD32F2F);
    expect(call.opacity, closeTo(0.9, 0.001));
  });

  testWidgets(
      'screen rotate button manually toggles portrait/landscape on desktop and locks/unlocks sensor on mobile (home & editor)',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 1. Desktop mode: toggles landscape (0) <-> portrait (1) across Home & Editor.
    final desktopCtrl = AppOrientationController(isMobileOverride: false);
    final lib = FakeLibraryBackend(isConfigured: true);
    lib.books.add(
      const BookMetaDto(id: 'b1', title: 'Book 1', rtl: false, updatedAt: 'n'),
    );
    lib.pagesByBook['b1'] = [const PageRefDto(id: 'p1', docId: 'b1--p1')];

    await tester.pumpWidget(
      SketchistApp(
        orientation: desktopCtrl,
        home: HomeGate(
          library: lib,
          backend: FakeRasterBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('screen-rotate-btn')), findsOneWidget);
    expect(
      tester.widget<RotatedBox>(find.byKey(const Key('app-orientation-box'))).quarterTurns,
      0,
    );

    // Toggle to portrait on Home shelf.
    await tester.tap(find.byKey(const Key('screen-rotate-btn')));
    await tester.pumpAndSettle();
    expect(desktopCtrl.isDesktopPortrait, isTrue);
    expect(
      tester.widget<RotatedBox>(find.byKey(const Key('app-orientation-box'))).quarterTurns,
      1,
    );

    // Open book -> rotation persists on drawing page, and its rotate button toggles back.
    await tester.tap(find.text('Book 1'));
    await tester.pumpAndSettle();
    // UX-TOUCH-01: orientation now lives in the editor's screen-tools menu.
    await tester.tap(find.byKey(const Key('screen-tools-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('screen-rotate-btn')), findsOneWidget);
    expect(desktopCtrl.quarterTurns, 1);

    await tester.tap(find.byKey(const Key('screen-rotate-btn')));
    await tester.pumpAndSettle();
    expect(desktopCtrl.isDesktopPortrait, isFalse);
    expect(desktopCtrl.quarterTurns, 0);

    // 2. Tablet / Phone mode: locks/unlocks device orientation sensor via SystemChrome.
    final appliedPrefs = <List<DeviceOrientation>>[];
    final mobileCtrl = AppOrientationController(
      isMobileOverride: true,
      setPreferredOrientations: (prefs) async => appliedPrefs.add(prefs),
    );
    await tester.pumpWidget(
      SketchistApp(
        orientation: mobileCtrl,
        home: HomeGate(
          library: lib,
          backend: FakeRasterBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Viewport is 1280x800 (landscape): locking locks to landscape orientations.
    await tester.tap(find.byKey(const Key('screen-rotate-btn')));
    await tester.pumpAndSettle();
    expect(mobileCtrl.isMobileLocked, isTrue);
    expect(mobileCtrl.quarterTurns, 0,
        reason: 'mobile uses OS sensor lock instead of RotatedBox');
    expect(appliedPrefs.last, const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    expect(find.byIcon(Icons.screen_lock_rotation), findsOneWidget);

    // Tapping again unlocks sensor rotation (empty preferred orientations list).
    await tester.tap(find.byKey(const Key('screen-rotate-btn')));
    await tester.pumpAndSettle();
    expect(mobileCtrl.isMobileLocked, isFalse);
    expect(appliedPrefs.last, isEmpty);
    expect(find.byIcon(Icons.screen_rotation), findsOneWidget);
  });

  testWidgets(
      'adaptive book title scales down font size then truncates with ellipsis, and click-pen glyph renders for core.pen',
      (tester) async {
    const longTitle =
        'The Extraordinary Adventures of Captain Inkwell and the Midnight Gutter';
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              SizedBox(
                width: 110,
                child: AdaptiveBookTitle(
                  longTitle,
                  key: Key('narrow-title'),
                  maxFontSize: 15,
                  minFontSize: 10,
                  maxLines: 2,
                ),
              ),
              SizedBox(
                width: 600,
                child: AdaptiveBookTitle(
                  longTitle,
                  key: Key('wide-title'),
                  maxFontSize: 17,
                  minFontSize: 12,
                  maxLines: 2,
                ),
              ),
              ToolGlyph('core.pen', key: Key('pen-glyph')),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final narrowText = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const Key('narrow-title')),
        matching: find.byType(Text),
      ),
    );
    final wideText = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const Key('wide-title')),
        matching: find.byType(Text),
      ),
    );
    expect(narrowText.style!.fontSize, 10.0,
        reason: 'long title in narrow sidebar scales down to floor');
    expect(narrowText.overflow, TextOverflow.ellipsis);
    expect(wideText.style!.fontSize, greaterThan(narrowText.style!.fontSize!),
        reason: 'home screen wide layout keeps larger font and shows more');
    expect(
      find.descendant(
        of: find.byKey(const Key('pen-glyph')),
        matching: find.byType(CustomPaint),
      ),
      findsOneWidget,
      reason: 'core.pen renders the custom click-pen vector glyph',
    );
  });

  testWidgets(
      'designate sync location, manage books in BookSyncDialog (push/pull/pull-as/offload), and selectively delete remote copies',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final lib = FakeLibraryBackend(isConfigured: true);
    final b1 = (await lib.createBook('Episode One'))!;
    await lib.addPage(b1.id);
    final prov = FakeProvidersBackend();
    await prov.configure(
      'webdav',
      name: 'Home NAS',
      url: 'dav://192.168.1.203:30035/gutterpen',
      user: 'alice',
      pass: 'pw',
    );
    final epId = prov.activeKind;

    // 1. Designate endpoint as sync location via StorageDialog.
    await tester.pumpWidget(
      MaterialApp(
        home: BookshelfScreen(
          library: lib,
          providers: prov,
          backend: FakeRasterBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Storage providers'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('storage-sync-target-$epId')));
    await tester.pumpAndSettle();
    expect(prov.syncTargetId, epId);
    expect(prov.setSyncTargetCalls.last, (epId, true));
    expect(find.text('Sync location'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    // Seed local + remote-only + multi-copy books for BookSyncDialog.
    prov.bookSyncRows.addAll([
      BookSyncRow(
        bookId: b1.id,
        title: 'Episode One',
        localExists: true,
        localPageCount: 2,
        localSha256: 'aaaa1111aaaa1111',
        remoteExists: true,
        remotePageCount: 2,
        remoteSha256: 'bbbb2222bbbb2222',
        status: 'diverged',
        changedFiles: 2,
        remoteCopies: const [
          RemoteCopyRow(
            copyId: '',
            isPrimary: true,
            label: 'Primary',
            title: 'Episode One',
            pageCount: 2,
            bookSha256: 'bbbb2222bbbb2222',
          ),
          RemoteCopyRow(
            copyId: 'copy-2026-push',
            isPrimary: false,
            label: 'Remote snapshot before push',
            title: 'Episode One',
            pageCount: 1,
            bookSha256: 'cccc3333cccc3333',
          ),
        ],
      ),
      const BookSyncRow(
        bookId: 'remote-offloaded',
        title: 'Offloaded Vol 2',
        localExists: false,
        remoteExists: true,
        remotePageCount: 4,
        remoteSha256: 'dddd4444dddd4444',
        status: 'remoteOnly',
        remoteCopies: [
          RemoteCopyRow(
            copyId: '',
            isPrimary: true,
            label: 'Primary',
            title: 'Offloaded Vol 2',
            pageCount: 4,
            bookSha256: 'dddd4444dddd4444',
          ),
        ],
      ),
    ]);
    prov.remoteCopiesByBook[b1.id] = List.of(prov.bookSyncRows.first.remoteCopies);

    // 2. Open BookSyncDialog from Home Sync button.
    await tester.tap(find.byKey(const Key('shelf-sync-btn')));
    await tester.pumpAndSettle();
    expect(find.text('Book sync'), findsOneWidget);
    expect(find.text('Episode One'), findsWidgets);
    expect(find.text('Offloaded Vol 2'), findsOneWidget);

    // Select Episode One -> Push (force = true because SHAs differ).
    await tester.tap(find.byKey(Key('book-sync-check-${b1.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('book-sync-push-btn')));
    await tester.pumpAndSettle();
    expect(prov.pushBookCalls.last, (b1.id, true));

    // Switch remote copy dropdown to backup copy and Pull as a new local book.
    await tester.tap(find.byKey(Key('book-sync-copy-${b1.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Remote snapshot before push').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('book-sync-pull-as-btn')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('pull-as-title-field')),
      'Episode One Alt',
    );
    await tester.tap(find.byKey(const Key('pull-as-confirm-btn')));
    await tester.pumpAndSettle();
    expect(
      prov.pullBookCalls.last,
      (b1.id, 'copy-2026-push', 'Episode One Alt', false),
    );

    // Offload Episode One (sync + remove local).
    await tester.tap(find.byKey(const Key('book-sync-offload-btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('offload-confirm-btn')));
    await tester.pumpAndSettle();
    expect(prov.offloadBookCalls, [b1.id]);

    // Close BookSyncDialog.
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    // 3. Delete book on Home shelf when remote copies exist: choose 1 of 2 copies.
    await tester.tap(find.byTooltip('Delete Episode One'));
    await tester.pumpAndSettle();
    expect(find.text('Delete book?'), findsOneWidget);
    expect(find.byKey(const Key('delete-remote-copy-primary')), findsOneWidget);
    expect(
      find.byKey(const Key('delete-remote-copy-copy-2026-push')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('delete-remote-copy-copy-2026-push')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('delete-book-confirm-btn')));
    await tester.pumpAndSettle();
    expect(lib.books.any((b) => b.id == b1.id), isFalse);
    expect(prov.deleteRemoteCopyCalls.last.$1, b1.id);
    expect(prov.deleteRemoteCopyCalls.last.$2, ['copy-2026-push']);
  });

  testWidgets(
      'editor Page -> Copy pages copies selected pages to another local book or a new local book',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final lib = FakeLibraryBackend(isConfigured: true);
    final src = (await lib.createBook('Main Comic'))!;
    final other = (await lib.createBook('Anthology'))!;
    await lib.addPage(src.id);
    await lib.addPage(src.id);
    await lib.addPage(other.id);

    await tester.pumpWidget(
      MaterialApp(
        home: EditorShell(
          book: src,
          library: lib,
          backend: FakeRasterBackend(),
          selectionBackend: FakeSelectionBackend(),
          templateLoader: () async => const [],
          cellShapeLoader: (_) async => const [],
          toolLoader: () async => const [],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Copy both pages to the existing local book "Anthology".
    await tester.tap(find.text('Page'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('page-menu-copy')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('copy-pages-confirm-btn')), findsOneWidget);
    await tester.tap(find.byKey(const Key('copy-pages-select-all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('copy-pages-confirm-btn')));
    await tester.pumpAndSettle();

    expect(lib.copyPagesCalls.length, 1);
    expect(lib.copyPagesCalls.first.sourceBookId, src.id);
    expect(lib.copyPagesCalls.first.pageIds, ['p1', 'p2']);
    expect(lib.copyPagesCalls.first.targetBookId, other.id);
    expect(lib.copyPagesCalls.first.newBookTitle, isNull);

    // 2. Copy current page to a brand-new local book.
    await tester.tap(find.text('Page'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('page-menu-copy')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('copy-dest-new')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('copy-new-book-title')),
      'Bonus Issue',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(lib.copyPagesCalls.length, 2);
    expect(lib.copyPagesCalls.last.pageIds, ['p1']);
    expect(lib.copyPagesCalls.last.targetBookId, isNull);
    expect(lib.copyPagesCalls.last.newBookTitle, 'Bonus Issue');
  });

  test('formatUpdatedAt renders human dates', () {
    expect(formatUpdatedAt('1776624000000'), startsWith('Updated '));
    expect(formatUpdatedAt('nope'), 'Updated nope');
  });

  test('colorName maps known inks', () {
    expect(colorName(const Color(0xFF101014)), 'black');
    expect(colorName(const Color(0xFFFF0000)), '#ff0000');
  });

  test('bundledRustLibraryPath resolves relocatable bundle lib per OS', () {
    expect(
      bundledRustLibraryPath(
        '/opt/gutterpen/gutterpen',
        isLinux: true,
        isMacOS: false,
        isWindows: false,
        fileExists: (p) => p == '/opt/gutterpen/lib/libsketchist_ffi.so',
      ),
      '/opt/gutterpen/lib/libsketchist_ffi.so',
    );
    expect(
      bundledRustLibraryPath(
        '/Applications/GutterPen.app/Contents/MacOS/gutterpen',
        isLinux: false,
        isMacOS: true,
        isWindows: false,
        fileExists: (p) =>
            p == '/Applications/GutterPen.app/Contents/MacOS/../Frameworks/libsketchist_ffi.dylib',
      ),
      '/Applications/GutterPen.app/Contents/MacOS/../Frameworks/libsketchist_ffi.dylib',
    );
    expect(
      bundledRustLibraryPath(
        '/var/containers/Bundle/Application/UUID/Runner.app/Runner',
        isLinux: false,
        isMacOS: false,
        isWindows: false,
        isIOS: true,
        fileExists: (p) => p ==
            '/var/containers/Bundle/Application/UUID/Runner.app/Frameworks/libsketchist_ffi.dylib',
      ),
      '/var/containers/Bundle/Application/UUID/Runner.app/Frameworks/libsketchist_ffi.dylib',
    );
    expect(
      bundledRustLibraryPath(
        r'C:\Apps\GutterPen\gutterpen.exe',
        isLinux: false,
        isMacOS: false,
        isWindows: true,
        fileExists: (p) => p == r'C:\Apps\GutterPen\sketchist_ffi.dll',
      ),
      r'C:\Apps\GutterPen\sketchist_ffi.dll',
    );
    expect(
      bundledRustLibraryPath(
        '/private/var/containers/Bundle/Application/UUID/Runner.app/Runner',
        isLinux: false,
        isMacOS: false,
        isWindows: false,
        isIOS: true,
        fileExists: (p) =>
            p ==
            '/private/var/containers/Bundle/Application/UUID/Runner.app/Frameworks/sketchist_ffi.framework/sketchist_ffi',
      ),
      '/private/var/containers/Bundle/Application/UUID/Runner.app/Frameworks/sketchist_ffi.framework/sketchist_ffi',
    );
    // Dev/test run without a bundled library falls back to null.
    expect(
      bundledRustLibraryPath(
        '/home/dev/flutter/build/linux/gutterpen',
        isLinux: true,
        isMacOS: false,
        isWindows: false,
        isIOS: false,
        fileExists: (_) => false,
      ),
      isNull,
    );
  });

  testWidgets('HomeGate surfaces library errors and recovers on Retry',
      (tester) async {
    final lib = _FailingOnceLibraryBackend();
    await tester.pumpWidget(
      SketchistApp(
        home: HomeGate(
          library: lib,
          providers: FakeProvidersBackend(),
          backend: FakeRasterBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('home-gate-error')), findsOneWidget);
    expect(find.textContaining('native lib missing'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('home-gate-error')), findsNothing);
    // UX-TOUCH-01: recovery provisions the default root silently, so the
    // retry lands on the shelf instead of the welcome editor.
    expect(find.text('Your books'), findsOneWidget);
  });

  testWidgets('BookshelfScreen shows a SnackBar when createBook fails',
      (tester) async {
    final lib = _FailingCreateBookLibraryBackend();
    await tester.pumpWidget(
      SketchistApp(
        home: BookshelfScreen(
          library: lib,
          providers: FakeProvidersBackend(),
          backend: FakeRasterBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('New book'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Issue 1');
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Could not create book'),
      findsOneWidget,
    );
  });

  testWidgets('dismissing the balloon type list still arms the speech bubble',
      (tester) async {
    final lettering = FakeLetteringBackend();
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
          lettering: lettering,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Open the balloon toolbar menu, then dismiss it WITHOUT choosing.
    await tester.tap(find.byKey(const Key('balloon-button')));
    await tester.pumpAndSettle();
    expect(find.text('Speech bubble'), findsOneWidget);
    await tester.tapAt(const Offset(5, 400));
    await tester.pumpAndSettle();
    expect(find.text('Speech bubble'), findsNothing, reason: 'menu closed');

    // The balloon tool is armed with the normal (speech) type: a canvas
    // click places a speech balloon + its child lettering.
    final canvas = tester.getRect(find.byType(RasterPane));
    final gesture = await tester.startGesture(
      Offset(canvas.left + 300, canvas.top + 250),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(lettering.added, hasLength(2),
        reason: 'speech balloon + child text field are placed');
    expect(lettering.added.first, contains('"balloonType":"speech"'),
        reason: 'dismissal without a choice falls back to the speech bubble');
  });

  testWidgets('speech-bubble toolbar adds a balloon top object (letter mode)',
      (tester) async {
    final lettering = FakeLetteringBackend();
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
          lettering: lettering,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The speech-bubble tool lives in the toolbar and opens a type dropdown.
    final bubbleBtn = find.byKey(const Key('balloon-button'));
    expect(bubbleBtn, findsOneWidget,
        reason: 'speech-bubble tool must be on the toolbar');
    await tester.tap(bubbleBtn);
    await tester.pumpAndSettle();

    // Dropdown offers speech + thought balloon types.
    expect(find.text('Speech bubble'), findsOneWidget);
    expect(find.text('Thought bubble'), findsOneWidget);

    // Selecting a type arms placement; nothing is placed yet.
    await tester.tap(find.text('Speech bubble'));
    await tester.pumpAndSettle();
    expect(lettering.added, isEmpty,
        reason: 'selecting a type must not auto-place a balloon');

    // A canvas click places it (stamp-style), like the stamp tool.
    final canvas = tester.getRect(find.byType(RasterPane));
    var gesture = await tester.startGesture(
      Offset(canvas.left + 200, canvas.top + 200),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    // A balloon arrives with its auto-added borderless child text field.
    expect(lettering.added, hasLength(2),
        reason: 'clicking the canvas places the armed balloon + its child');
    expect(find.byKey(const Key('balloons-paint')), findsOneWidget,
        reason: 'the balloon renders in the top-object layer');

    // Thought type: arm + click places the second top object.
    await tester.tap(bubbleBtn);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Thought bubble'));
    await tester.pumpAndSettle();
    gesture = await tester.startGesture(
      Offset(canvas.left + 500, canvas.top + 300),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(lettering.added, hasLength(4)); // two balloons + their auto children
  });

  testWidgets('balloon bar tail-width stepper persists', (tester) async {
    final lettering = FakeLetteringBackend();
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
          lettering: lettering,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Create a speech bubble: arm the type, then click the canvas.
    await tester.tap(find.byKey(const Key('balloon-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speech bubble'));
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final gesture = await tester.startGesture(
      Offset(canvas.left + 250, canvas.top + 220),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('balloon-bar')), findsOneWidget,
        reason: 'selected balloon shows its settings bar');

    await tester.tap(find.byKey(const Key('balloon-tailwidth-inc')));
    await tester.pumpAndSettle();
    expect(lettering.updated, hasLength(1),
        reason: 'tail-width change persists');
    expect(lettering.updated.single, contains('"tailWidth":46'));
  });

  testWidgets('text tool places a text field with the bottom bar',
      (tester) async {
    final lettering = FakeLetteringBackend();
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
          lettering: lettering,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Text tool on the toolbar; tap empty canvas places a free text field.
    await tester.tap(find.byKey(const Key('text-button')));
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final gesture = await tester.startGesture(
      Offset(canvas.left + 80, canvas.top + 80),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(lettering.added, hasLength(1),
        reason: 'tapping the canvas with the text tool adds a field');
    expect(lettering.added.single, contains('"kind":"text"'));
    expect(find.byKey(const Key('text-bar')), findsOneWidget,
        reason: 'the selected field shows its settings bar');

    // Font-size stepper persists into the stored object.
    await tester.tap(find.byKey(const Key('text-size-inc')));
    await tester.pumpAndSettle();
    expect(lettering.updated, hasLength(1));
    expect(lettering.updated.single, contains('"fontSize":34'));
  });

  testWidgets('top objects list in the sidebar with a style dialog',
      (tester) async {
    // The sidebar only renders at desktop widths (like other sidebar tests).
    tester.view.physicalSize = const Size(1600, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    final lettering = FakeLetteringBackend();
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
          lettering: lettering,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Create a balloon (arm type + canvas click); it is listed in the
    // sidebar like a cell.
    await tester.tap(find.byKey(const Key('balloon-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speech bubble'));
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final gesture = await tester.startGesture(
      canvas.center,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('Balloon'), findsOneWidget,
        reason: 'balloons appear in the page cell list');

    // Balloon creation now auto-adds its borderless child text field —
    // the balloon is the first persisted object.
    expect(lettering.added, hasLength(2),
        reason: 'a balloon arrives with its child text field');
    final id = RegExp('"id":"([^"]*)"')
        .firstMatch(lettering.added.first)!
        .group(1)!;
    // The row sits inside a lazy ListView; scroll it into the viewport
    // before tapping its (small) action buttons.
    await tester.ensureVisible(find.byKey(ValueKey('top-style-$id')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('top-style-$id')));
    await tester.pumpAndSettle();
    expect(find.text('Balloon style'), findsOneWidget);
    await tester.tap(find.byKey(const Key('top-style-border-inc')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('top-style-apply')));
    await tester.pumpAndSettle();
    expect(lettering.updated, isNotEmpty,
        reason: 'style dialog persists the border change');
    expect(lettering.updated.last, contains('"borderWidth":4.5'));
  });

  testWidgets('sidebar auto-hides with the toolbar auto-hide option',
      (tester) async {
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
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Docked by default; the rail button hides/shows it.
    expect(find.byKey(const Key('page-thumbnail-sidebar')), findsOneWidget);
    await tester.tap(find.byKey(const Key('sidebar-collapse-rail')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('page-thumbnail-sidebar')), findsNothing);
    await tester.tap(find.byKey(const Key('sidebar-collapse-rail')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('page-thumbnail-sidebar')), findsOneWidget);

    // Toolbar auto-hide on: the sidebar hides and offers an edge handle.
    await tester.tap(find.byKey(const Key('toolbar-autohide-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('page-thumbnail-sidebar')), findsNothing,
        reason: 'sidebar auto-hides with the toolbar option');
    expect(find.byKey(const Key('sidebar-autohide-handle')), findsOneWidget);

    // The edge handle temporarily shows it as an overlay.
    await tester.tap(find.byKey(const Key('sidebar-autohide-handle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('page-thumbnail-sidebar')), findsOneWidget);

    // A canvas touch hides it again (and is swallowed, like the toolbar).
    final canvas = tester.getRect(find.byType(RasterPane));
    final gesture = await tester.startGesture(
      Offset(canvas.center.dx, canvas.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('page-thumbnail-sidebar')), findsNothing,
        reason: 'canvas touch dismisses the temporary sidebar');
  });

  testWidgets('thought bubble trail count stepper persists', (tester) async {
    final lettering = FakeLetteringBackend();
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
          lettering: lettering,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('balloon-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Thought bubble'));
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final gesture = await tester.startGesture(
      Offset(canvas.left + 300, canvas.top + 250),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('balloon-trail-inc')), findsOneWidget,
        reason: 'thought bubbles expose the trail-circle stepper');
    await tester.tap(find.byKey(const Key('balloon-trail-inc')));
    await tester.pumpAndSettle();
    expect(lettering.updated.last, contains('"trailCount":4'));
  });

  testWidgets('text field drags to move and tap edits content',
      (tester) async {
    final lettering = FakeLetteringBackend();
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
          lettering: lettering,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('text-button')));
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final at = Offset(canvas.left + 200, canvas.top + 200);
    var gesture =
        await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(lettering.added, hasLength(1));

    // Drag the field: it moves and persists.
    gesture = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await gesture.moveTo(at + const Offset(60, 40));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(lettering.updated, isNotEmpty, reason: 'dragging moves the field');

    // Tap (no drag) on the field edits its content in place — no popup.
    gesture = await tester.startGesture(
      at + const Offset(60, 40),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('Edit text'), findsNothing,
        reason: 'the dialog popup is gone');
    final inline = find.byKey(const Key('inline-text-editor'));
    expect(inline, findsOneWidget);
    await tester.enterText(inline, 'Hello inline');
    await tester.pumpAndSettle();

    // A click inside the editing field keeps it open (caret placement).
    gesture = await tester.startGesture(
      at + const Offset(60, 40),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('inline-text-editor')), findsOneWidget);

    // Clicking outside commits the edit and persists it.
    gesture = await tester.startGesture(
      at + const Offset(-150, -150),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('inline-text-editor')), findsNothing);
    expect(lettering.added, hasLength(1),
        reason: 'the committing click did not place a new field');
    expect(
        lettering.updated.any((u) => u.contains('Hello inline')), isTrue,
        reason: 'the inline edit persists on commit');
  });

  testWidgets('mid-typing overflow shrinks the font and pops the full prompt',
      (tester) async {
    final lettering = FakeLetteringBackend();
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
          lettering: lettering,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('text-button')));
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final at = Offset(canvas.left + 200, canvas.top + 200);
    var gesture =
        await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(lettering.added, hasLength(1));

    // Tap to open the inline editor, then type far more than the field can
    // hold at any font size: live fit-to-content must pop the "full" prompt.
    gesture = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await gesture.up();
    await tester.pumpAndSettle();
    final inline = find.byKey(const Key('inline-text-editor'));
    expect(inline, findsOneWidget);
    await tester.enterText(inline, List.filled(500, 'overflow ').join());
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('text-field-full-dialog')), findsOneWidget,
        reason: 'the full prompt appears while typing');
    expect(find.textContaining('remove some text or resize the field'),
        findsOneWidget);

    // Dismissing the prompt leaves the edit committed with the pinned
    // minimum font size persisted.
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(lettering.updated.any((u) => u.contains('overflow overflow')),
        isTrue, reason: 'the typed content persists');
    expect(lettering.updated.last, contains('"fontSize":8'),
        reason: 'the font is pinned at the minimum size when full');
  });

  testWidgets('text bar border controls and font samples', (tester) async {
    final lettering = FakeLetteringBackend();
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
          lettering: lettering,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('text-button')));
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final gesture = await tester.startGesture(
      canvas.center,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pumpAndSettle();

    // Border thickness stepper persists (2 -> 2.5).
    await tester.tap(find.byKey(const Key('text-border-inc')));
    await tester.pumpAndSettle();
    expect(lettering.updated.last, contains('"borderWidth":2.5'));

    // The hide-border toggle sets 0 (no visible border) and persists.
    await tester.tap(find.byKey(const Key('text-border-toggle')));
    await tester.pumpAndSettle();
    expect(lettering.updated.last, contains('"borderWidth":0'));

    // The font dropdown lists names rendered in their own face.
    await tester.tap(find.byKey(const Key('text-font-dropdown')));
    await tester.pumpAndSettle();
    final bangers = find.text('Bangers');
    expect(bangers, findsWidgets);
    final item = tester.widget<Text>(bangers.first);
    expect(item.style?.fontFamily, 'Bangers',
        reason: 'font names render as a visual sample');
  });

  testWidgets(
      '§6.39 select boxes over inactive objects; double press activates',
      (tester) async {
    final backend = FakeRasterBackend();
    final lettering = FakeLetteringBackend();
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
          lettering: lettering,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Place a balloon, then switch to the select tool.
    await tester.tap(find.byKey(const Key('balloon-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speech bubble'));
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final at = canvas.center;
    var gesture =
        await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(lettering.added, hasLength(2)); // the balloon + its auto child
    await tester.tap(find.byTooltip('Select — long-press for shapes'));
    await tester.pumpAndSettle();

    // Placement leaves the new balloon ACTIVE (active objects take
    // single-press drags). Deactivate with a zero-travel click on empty
    // canvas (§6.39 companion deselect).
    final farPoint = canvas.topLeft + const Offset(60, 60);
    var idle =
        await tester.startGesture(farPoint, kind: PointerDeviceKind.mouse);
    await idle.up();
    await tester.pumpAndSettle();

    // §6.39 contract flip: a single drag over an INACTIVE balloon no longer
    // grabs it — it drags a selection box instead. The balloon must not move.
    // Settle past any deferred placement updates AND past the 300 ms
    // double-press window so this drag cannot chain onto the placement tap.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    final updatesBeforeBox = lettering.updated.length;
    gesture = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await gesture.moveTo(at + const Offset(60, 40));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(lettering.updated.length, updatesBeforeBox,
        reason: 'single drag boxes; inactive objects are never grabbed (§6.39)');
    expect(backend.begunTools, isEmpty, reason: 'select must never draw');

    // Double press activates — two-stage: the balloon's auto-created child
    // text field activates first (req 3). Explicit gestures: tester.tap on
    // RasterPane hit-tests outside the canvas Listener.
    var dg = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await dg.up();
    await tester.pump(const Duration(milliseconds: 60));
    dg = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await dg.up();
    await tester.pumpAndSettle();
    // Commit the auto-opened child-text editor: its field is hit-test-opaque
    // over the canvas and would swallow everything until then (§6.39).
    dg = await tester.startGesture(at - const Offset(140, 0),
        kind: PointerDeviceKind.mouse);
    await dg.up();
    await tester.pumpAndSettle();
    // Another double press promotes to the balloon itself, handing over to
    // letter mode where body drags move it.
    dg = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await dg.up();
    await tester.pump(const Duration(milliseconds: 60));
    dg = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await dg.up();
    await tester.pumpAndSettle();

    // Now active: dragging the body moves the balloon. Explicit timestamps:
    // harness events are all t=0, which chains every later press into a
    // phantom double (§6.39 window can never expire a t=0 candidate).
    await timedBodyDrag(tester, at, at + const Offset(60, 40));
    expect(lettering.updated, isNotEmpty,
        reason: 'activated balloon drags after §6.39 double-press activation');

    // Moving the balloon carries its tail along UNCHANGED (the pointer keeps
    // pointing at the speaker); only the tail handle stretches it.
    final balloonBefore = jsonDecode(lettering.added.first) as Map;
    final movedBalloonJson = lettering.updated.lastWhere(
        (u) => u.contains('"kind":"balloon"'));
    final balloonAfter = jsonDecode(movedBalloonJson) as Map;
    double tailOffset(Map m, String kx, String ky) =>
        (m[ky] as num).toDouble() - (m[kx] as num).toDouble();
    expect(
        tailOffset(balloonAfter, 'x', 'tailX') -
            tailOffset(balloonBefore, 'x', 'tailX'),
        closeTo(0, 0.01),
        reason: 'body drag translates the tail with the balloon');
    expect(
        tailOffset(balloonAfter, 'y', 'tailY') -
            tailOffset(balloonBefore, 'y', 'tailY'),
        closeTo(0, 0.01));
  });

  testWidgets('cursor active-point dot uses the current tool colour',
      (tester) async {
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
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final hover = Offset(canvas.left + 120, canvas.top + 120);

    Color dotColor() => (tester
            .widget<Container>(find.byKey(const Key('tool-hover-dot')))
            .decoration as BoxDecoration)
        .color!;

    // Draw mode: the dot is the current ink.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB);
    await tester.pump();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: hover);
    await tester.pump();
    await mouse.moveTo(hover + const Offset(10, 10));
    await tester.pump();
    expect(dotColor(), const Color(0xFF101014),
        reason: 'draw-mode dot uses the ink colour');

    // Select mode: the dot switches to the tool accent.
    await tester.tap(find.byTooltip('Select — long-press for shapes'));
    await tester.pumpAndSettle();
    await mouse.moveTo(hover + const Offset(20, 20));
    await tester.pump();
    expect(dotColor(), isNot(const Color(0xFF101014)),
        reason: 'select-mode dot uses the tool accent colour');
  });

  testWidgets('text field corner resize via pointer', (tester) async {
    final lettering = FakeLetteringBackend();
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
          lettering: lettering,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('text-button')));
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final at = canvas.center;
    var g = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await g.up();
    await tester.pumpAndSettle();
    final json = lettering.added.single;
    final id = RegExp('"id":"([^"]*)"').firstMatch(json)!.group(1)!;
    double num(String k) =>
        double.parse(RegExp('"$k":([-0-9.]+)').firstMatch(json)!.group(1)!);

    // Press exactly on the drawn top-left corner handle and drag out.
    // pageToScreen is pane-local; gestures are global, so add the pane
    // origin (RasterPane fills the listener's stack).
    final state = tester.state<PageEditorState>(find.byType(PageEditor));
    final cornerScreen = canvas.topLeft +
        state.vp.pageToScreen(Offset(num('x'), num('y')));
    g = await tester.startGesture(cornerScreen, kind: PointerDeviceKind.mouse);
    await g.moveTo(cornerScreen + const Offset(-80, -60));
    await tester.pump();
    await g.up();
    await tester.pumpAndSettle();

    final updated =
        lettering.updated.where((u) => u.contains('"id":"$id"')).toList();
    expect(updated, isNotEmpty, reason: 'corner drag resizes and persists');
    final nw = double.parse(
        RegExp('"w":([-0-9.]+)').firstMatch(updated.last)!.group(1)!);
    expect(nw, greaterThan(num('w')), reason: 'width grew after corner drag');
  });

  testWidgets('ctrl+delete removes selected balloon; undo/redo restores',
      (tester) async {
    final lettering = FakeLetteringBackend();
    final backend = _TrackedFakeRasterBackend();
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
          lettering: lettering,
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    int objCount() =>
        lettering.byPage.values.expand((v) => v).length;

    Future<void> chord(List<LogicalKeyboardKey> keys) async {
      for (final k in keys) {
        await tester.sendKeyDownEvent(k);
      }
      await tester.pump();
      for (final k in keys.reversed) {
        await tester.sendKeyUpEvent(k);
      }
    }

    // Place + select a balloon.
    await tester.tap(find.byKey(const Key('balloon-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speech bubble'));
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(RasterPane));
    final at = canvas.center;
    var g = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await g.up();
    await tester.pumpAndSettle();
    g = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await g.up();
    await tester.pumpAndSettle();
    expect(objCount(), 2); // the balloon + its auto child text field

    // Ctrl+Delete removes the selected balloon (undoable).
    await chord([LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.delete]);
    await tester.pumpAndSettle();
    expect(objCount(), 0, reason: 'ctrl+delete removes the selection');

    // Draw after the deletion. The newest operation is raster, so the first
    // undo must remove that stroke rather than restore the older deletion.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB);
    await tester.pumpAndSettle();
    final drawCanvas = tester.getRect(find.byType(RasterPane));
    final stroke = await tester.startGesture(
      drawCanvas.center + const Offset(80, 60),
      kind: PointerDeviceKind.mouse,
    );
    await stroke.moveTo(drawCanvas.center + const Offset(130, 100));
    await stroke.up();
    await tester.pumpAndSettle();
    expect(backend.begunTools, contains('core.pen'));

    await chord([LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyZ]);
    await tester.pumpAndSettle();
    expect(backend.undoCalls, hasLength(1));
    expect(objCount(), 0,
        reason: 'the raster stroke is undone before the older deletion');

    // A second undo reaches the vector deletion and restores balloon + child.
    await chord([LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyZ]);
    await tester.pumpAndSettle();
    expect(objCount(), 2,
        reason: 'the second undo restores the deleted balloon + its child lettering');
    await chord([
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.shiftLeft,
      LogicalKeyboardKey.keyZ,
    ]);
    await tester.pumpAndSettle();
    expect(objCount(), 0, reason: 'redo re-deletes it');
  });

  testWidgets(
      'ctrl+delete with nothing selected deletes the page without asking',
      (tester) async {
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
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.delete);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.delete);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    // In-book deletes are confirmation-free by design (undo is the recovery
    // path) — the last page goes immediately, leaving the book empty.
    expect(find.text('Delete page?'), findsNothing,
        reason: 'no confirmation dialog in the editor anymore');
    expect(lib.pagesByBook['b1'], isEmpty,
        reason: 'the current page was deleted outright');
  });

  testWidgets('every page thumbnail offers delete, including the first',
      (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    await lib.addPage('b1'); // two pre-existing pages; boot keeps them
    await lib.addPage('b1');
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
          selectionBackend: FakeSelectionBackend(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(lib.pagesByBook['b1'], hasLength(2));

    // The X must be present on EVERY page card, first included.
    for (final pid in ['p1', 'p2']) {
      expect(find.byTooltip('Delete $pid'), findsOneWidget,
          reason: 'each page thumbnail carries its own delete button');
    }

    // Deleting the CURRENT (first) page no longer asks and lands on another
    // page rather than leaving a dead editor.
    await tester.tap(find.byTooltip('Delete p1'));
    await tester.pumpAndSettle();
    expect(find.text('Delete page?'), findsNothing);
    expect(lib.pagesByBook['b1']!.map((p) => p.id), ['p2']);

    // ...and deleting down to the LAST page empties the book without a word.
    await tester.tap(find.byTooltip('Delete p2'));
    await tester.pumpAndSettle();
    expect(lib.pagesByBook['b1'], isEmpty,
        reason: 'deleting all pages is allowed (zero-page book)');
  });

  testWidgets('sidebar lists each balloon before its own child text',
      (tester) async {
    final card = PageThumbnailCard(
      pageId: 'p1',
      selected: true,
      canDelete: true,
      pageW: 1600,
      pageH: 2200,
      tileSize: 256,
      borders: const [],
      cellIds: const [],
      cellsExpanded: false,
      selectedCellId: null,
      vertexEdit: false,
      onSelectPage: () {},
      onDeletePage: () {},
      onToggleCells: () {},
      onSelectCell: (id) {},
      onToggleVertexEdit: () {},
      onDeleteCell: (id) {},
      balloonIds: const ['b1', 'b2'],
      textIds: const ['t1', 't2', 't3'],
      childTextIds: const {'t1', 't2'},
      textParentOf: const {'t1': 'b1', 't2': 'b2'},
      onSelectTop: (kind, id) {},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          // Scrollable: the card's column is taller than a test window.
          body: SingleChildScrollView(child: card),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final ys = <String, double>{};
    for (var i = 0; i < 2; i++) {
      ys['balloon$i'] = tester
          .getTopLeft(find.text('Balloon').at(i))
          .dy;
    }
    for (var i = 0; i < 3; i++) {
      ys['text$i'] = tester.getTopLeft(find.text('Text').at(i)).dy;
    }
    // Required order: b1, t1(child), b2, t2(child), t3(free).
    expect(ys['balloon0']!, lessThan(ys['text0']!),
        reason: 'child of balloon 1 follows it');
    expect(ys['text0']!, lessThan(ys['balloon1']!),
        reason: 'balloon 2 comes after balloon 1\'s children');
    expect(ys['balloon1']!, lessThan(ys['text1']!));
    expect(ys['text1']!, lessThan(ys['text2']!),
        reason: 'free-standing field trails the balloon-owned ones');
  });

  testWidgets('rotate tool turns the page; undo restores it', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = FakeLibraryBackend(isConfigured: true);
    const book = BookMetaDto(
      id: 'b1',
      title: 'T',
      rtl: false,
      updatedAt: 'n',
    );
    final vp = CanvasViewport();
    await tester.pumpWidget(
      MaterialApp(
        home: EditorShell(
          book: book,
          backend: FakeRasterBackend(),
          library: lib,
          lettering: FakeLetteringBackend(),
          selectionBackend: FakeSelectionBackend(),
          viewport: vp,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(vp.rotation, 0.0);
    await tester.tap(find.byKey(const Key('rotate-tool-btn')));
    await tester.pumpAndSettle();

    // Arc around the assumed page centre. The handler measures against the
    // TRUE on-screen page centre, so assert the behaviour (a turn happened,
    // undo reverts it, redo replays it) rather than an exact angle.
    final c = tester.getRect(find.byType(RasterPane)).center;
    final g = await tester.startGesture(c + const Offset(260, -40),
        kind: PointerDeviceKind.mouse);
    await g.moveTo(c + const Offset(200, 160));
    await g.moveTo(c + const Offset(40, 260));
    await g.up();
    await tester.pumpAndSettle();
    expect(vp.rotation.abs(), greaterThan(0.05),
        reason: 'rotate-tool drag turns the page');
    expect(vp.rotation.abs(), lessThan(3.14159));

    await tester.tap(find.byTooltip('Undo'));
    await tester.pumpAndSettle();
    expect(vp.rotation.abs(), lessThan(0.01),
        reason: 'rotations are recorded in the undo list');

    await tester.tap(find.byTooltip('Redo'));
    await tester.pumpAndSettle();
    expect(vp.rotation.abs(), greaterThan(0.05),
        reason: '...and in the redo list');
  });


  Future<void> pumpFakedEditor(WidgetTester tester,
      FakeLibraryBackend lib) async {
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
          lettering: FakeLetteringBackend(),
          selectionBackend: FakeSelectionBackend(),
          toolLoader: () async => const [
            ToolDto(
              id: 'core.pencil',
              name: 'Pencil',
              baseSize: 6,
              colorR: 16,
              colorG: 16,
              colorB: 20,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> drawInkStroke(WidgetTester tester) async {
    // Initial tool is Select (never draws — §6.39): arm the pen first.
    await tester.tap(find.byTooltip('Pencil'));
    await tester.pumpAndSettle();
    final c = tester.getRect(find.byType(RasterPane)).center;
    final g = await tester.startGesture(c, kind: PointerDeviceKind.mouse);
    await g.moveTo(c + const Offset(40, 24));
    await g.up();
    await tester.pumpAndSettle();
  }

  testWidgets('auto-save flushes ink to disk without leaving the editor',
      (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    await pumpFakedEditor(tester, lib);

    await drawInkStroke(tester);
    expect(lib.savedSurfaces, 0,
        reason: 'no save may fire inside the debounce window');

    // The debounce elapses -> the page hits disk WITHOUT going Home.
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(lib.savedSurfaces, greaterThan(0),
        reason: 'ink must auto-save in the background (live-report data loss)');
  });

  testWidgets('backgrounding the app flushes ink immediately',
      (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    await pumpFakedEditor(tester, lib);

    await drawInkStroke(tester);
    expect(lib.savedSurfaces, 0);

    // Lifecycle pause (well before the debounce) flushes straight away.
    tester.binding
        .handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(lib.savedSurfaces, greaterThan(0),
        reason: 'paused/detached must flush pending ink (§ reliability)');
    tester.binding
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
  });

  testWidgets('live-report regression: staged balloon promotion',
      (tester) async {
    final lettering = FakeLetteringBackend();
    final lib = FakeLibraryBackend(isConfigured: true);
    const book = BookMetaDto(
      id: 'b1',
      title: 'T',
      rtl: false,
      updatedAt: 'n',
    );
    final vp = CanvasViewport();
    await tester.pumpWidget(
      MaterialApp(
        home: EditorShell(
          book: book,
          backend: FakeRasterBackend(),
          library: lib,
          lettering: lettering,
          selectionBackend: FakeSelectionBackend(),
          viewport: vp,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Place one balloon (+ auto child). Placement leaves the balloon
    // SELECTED but not active — old code treated that as activation and
    // double presses did nothing (live report).
    await tester.tap(find.byKey(const Key('balloon-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speech bubble'));
    await tester.pumpAndSettle();
    // A canvas tap drops the armed balloon (+ auto child text).
    final place = tester.getRect(find.byType(RasterPane)).center;
    var pg = await tester.startGesture(place, kind: PointerDeviceKind.mouse);
    await pg.up();
    await tester.pumpAndSettle();
    expect(lettering.added, hasLength(2));
    await tester.tap(find.byTooltip('Select — long-press for shapes'));
    await tester.pumpAndSettle();

    final at = tester.getRect(find.byType(RasterPane)).center;
    Future<void> pair() async {
      var g = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
      await g.up();
      await tester.pump(const Duration(milliseconds: 60));
      g = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
      await g.up();
      await tester.pumpAndSettle();
    }

    // A plain click far from the balloon commits the auto-opened child-text
    // editor (whose field would otherwise swallow every later press from
    // BOTH canvas listeners). Zero travel, so staging survives (§6.39).
    Future<void> farCommit() async {
      final g = await tester.startGesture(place - const Offset(140, 0),
          kind: PointerDeviceKind.mouse);
      await g.up();
      await tester.pumpAndSettle();
    }

    await pair(); // -> child text staged
    await farCommit();
    await pair(); // -> the balloon itself (letter mode)
    await farCommit();

    // Balloon truly active in letter mode: a body drag moves it. Stamped
    // events: at zero timestamps this drag would chain as a phantom third
    // double press (§6.39 window arithmetic can never expire a t=0 candi-
    // date), which is an artifact of the fake clock, not real behaviour.
    final updatesBefore = lettering.updated.length;
    await timedBodyDrag(tester, at, at + const Offset(50, 30));
    expect(lettering.updated.length, greaterThan(updatesBefore),
        reason: 'balloon activated by staged double presses (§6.39)');
  });


  testWidgets('double-press activating an object removes the first-tap mark',
      (tester) async {
    // live report: pen/stamp selected, double-click over a CELL left the
    // dot. Activation setState-rewrites _mode before the draw/fill check,
    // so the attribution baseline was dropped and cleanup never ran.
    final backend = _TrackedFakeRasterBackend();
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
          lettering: FakeLetteringBackend(),
          selectionBackend: FakeSelectionBackend(),
          toolLoader: () async => const [
            ToolDto(
              id: 'core.pencil',
              name: 'Pencil',
              baseSize: 6,
              colorR: 16,
              colorG: 16,
              colorB: 20,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // An object under the pointer: default cell covers the page centre.
    await tester.tap(find.text('Cells'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add cell'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-cell-confirm')));
    await tester.pumpAndSettle();

    // Pen mode (stamps share this pipeline), then ONE double press: the
    // first tap leaves a dot, the second activates the cell.
    await tester.tap(find.byTooltip('Pencil'));
    await tester.pumpAndSettle();
    final at = tester.getRect(find.byType(RasterPane)).center;
    var g = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await g.up();
    await tester.pump(const Duration(milliseconds: 60));
    g = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await g.up();
    // Fake time must actually advance for the attributed-cleanup retry loop.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(backend.undoCalls, isNotEmpty,
        reason: 'D2 cleanup must undo the attributed first-tap dot (§6.39)');
  });

  testWidgets('consecutive double presses EACH remove their first-tap mark',
      (tester) async {
    // Live report: only the FIRST double press of a fresh run cleaned up;
    // every later one left the dot. Root cause: consume() left the second
    // press armed, its noteUp re-registered a candidate tap, and the stuck
    // armedTap flag poisoned the `!armedTap` baseline-capture gate forever.
    final backend = _TrackedFakeRasterBackend();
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
          lettering: FakeLetteringBackend(),
          selectionBackend: FakeSelectionBackend(),
          toolLoader: () async => const [
            ToolDto(
              id: 'core.pencil',
              name: 'Pencil',
              baseSize: 6,
              colorR: 16,
              colorG: 16,
              colorB: 20,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final at = tester.getRect(find.byType(RasterPane)).center -
        const Offset(0, 120); // well clear of any default object
    Future<void> pair() async {
      var g = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
      await g.up();
      await tester.pump(const Duration(milliseconds: 60));
      g = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
      await g.up();
      // Let the attributed-cleanup retry loop actually advance fake time.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
    }

    // Double press #1 (fresh tracker): cleans up — this always worked.
    await tester.tap(find.byTooltip('Pencil'));
    await tester.pumpAndSettle();
    await pair();
    expect(backend.undoCalls.length, 1,
        reason: 'first D2 removes its attributed dot');

    // The cleanup returns to Select; pick the pen again like a real user.
    await tester.tap(find.byTooltip('Pencil'));
    await tester.pumpAndSettle();
    await pair();
    expect(backend.undoCalls.length, 2,
        reason:
            'SECOND consecutive D2 must clean up too — the consumed press '
            'left a stale armed candidate that killed every later baseline');
  });
}

/// Raster fake with a stroke-depth journal so mark attribution can be
/// exercised: every closed stroke grows the undo stack, undo shrinks it.
class _TrackedFakeRasterBackend extends FakeRasterBackend {
  int depth = 0;
  final List<int> undoCalls = [];

  @override
  Future<bool> endStroke(int session) async {
    depth++;
    return true;
  }

  @override
  Future<List<DirtyTile>> undo(int surface) async {
    undoCalls.add(surface);
    if (depth > 0) depth--;
    return const [];
  }

  @override
  Future<HistoryDto> history(int surface) async =>
      HistoryDto(undo: depth, redo: 0);
}

/// A body drag with explicit event timestamps. Harness gestures always
/// carry timeStamp=0, which chains every later press into a phantom double
/// (§6.39 window arithmetic can never expire a t=0 candidate) — an artifact
/// of the fake clock, not real behaviour. Real input is always stamped.
Future<void> timedBodyDrag(
    WidgetTester tester, Offset from, Offset to) async {
  const pid = 1;
  const t0 = Duration(seconds: 5);
  await tester.sendEventToBinding(PointerDownEvent(
      pointer: pid,
      position: from,
      timeStamp: t0,
      kind: PointerDeviceKind.mouse));
  await tester.pump(const Duration(milliseconds: 40));
  for (var i = 1; i <= 3; i++) {
    await tester.sendEventToBinding(PointerMoveEvent(
        pointer: pid,
        position: Offset.lerp(from, to, i / 3)!,
        timeStamp: t0 + Duration(milliseconds: 40 * i)));
    await tester.pump(const Duration(milliseconds: 40));
  }
  await tester.sendEventToBinding(PointerUpEvent(
      pointer: pid,
      position: to,
      timeStamp: t0 + const Duration(milliseconds: 200)));
  await tester.pumpAndSettle();
}

class _FailingOnceLibraryBackend extends FakeLibraryBackend {
  bool _failed = false;

  @override
  Future<bool> configured() async {
    if (!_failed) {
      _failed = true;
      throw StateError('native lib missing');
    }
    return super.configured();
  }
}

class _FailingCreateBookLibraryBackend extends FakeLibraryBackend {
  _FailingCreateBookLibraryBackend() : super(isConfigured: true);

  @override
  Future<BookMetaDto?> createBook(String title) async => null;
}
