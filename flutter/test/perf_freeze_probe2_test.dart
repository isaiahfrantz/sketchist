import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:sketchist/bridge/cells.dart';
import 'package:sketchist/bridge/frb_generated.dart';
import 'package:sketchist/bridge/library.dart';
import 'package:sketchist/bridge/stroke.dart';
import 'package:sketchist/raster.dart';

/// Freeze probe #2 (GNOME ANR hunt): the real library/cells/document FFI
/// paths on a REAL book with ink + a cell template — the ops probe #1 could
/// not reach: `cellsClipPage` after strokes, `docPageSave` (PNG-encodes
/// every inked tile), and the page-reopen bulk load (`surfaceTiles`).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('probe: clip + page save + reopen on an inked, cell-gridded page',
      () async {
    await RustLib.init();
    const backend = FfiRasterBackend();

    final root =
        Directory.systemTemp.createTempSync('sketchist-probe2-').path;
    expect(await libraryConfigureStorage(root: root), isTrue);
    final bookOpt = await libraryCreateBook(title: 'probe');
    final book = bookOpt!;
    expect(book, isNotNull);
    for (var i = 0; i < 3; i++) {
      await libraryAddPage(bookId: book.id);
    }
    final pages = await libraryPages(bookId: book.id);
    final pageId = pages.first.id;

    // A stock panel template lays out a grid of cells on the page.
    final templates = await cellTemplates();
    expect(templates, isNotEmpty);
    // Pick a template that actually lays out cells (skip 'blank').
    String? tplId;
    var nCells = 0;
    for (final t in templates) {
      final before = (await libraryCells(bookId: book.id, pageId: pageId)).length;
      await cellsApplyTemplate(
          bookId: book.id, pageId: pageId, templateId: t.id);
      final added =
          (await libraryCells(bookId: book.id, pageId: pageId)).length - before;
      debugPrint('[probe]   template ${t.id}: +$added cells');
      if (added > nCells) {
        tplId = t.id;
        nCells = added;
      }
    }
    expect(nCells, greaterThan(0), reason: 'a non-blank template must exist');
    debugPrint('[probe] cellsApplyTemplate($tplId): $nCells cells laid out');

    final surface = await docPageOpen(bookId: book.id, pageId: pageId);
    expect(surface, greaterThan(0));

    // Dense ink across the gridded page (same workload as probe #1).
    final c = StrokeController(backend: backend, surface: surface);
    for (var stroke = 0; stroke < 24; stroke++) {
      await c.begin('core.pen');
      final baseY = 150.0 + (stroke % 6) * 330;
      for (var i = 0; i < 40; i++) {
        await c.feed([
          SampleDto(
            x: 100.0 + i * 34,
            y: baseY + (i.isEven ? 40.0 : -40.0),
            t: i * 8,
            pressure: 1.0,
            pointerKind: PointerKindDto.pen,
            buttons: 1,
            tiltX: 0,
            tiltY: 0,
          ),
        ]);
      }
      await c.end();
    }

    // The gutter clip runs after strokes/cell changes in the editor.
    final tClip = Stopwatch()..start();
    final clipDirty = await cellsClipPage(
        bookId: book.id, pageId: pageId, surface: surface);
    debugPrint('[probe] cellsClipPage: ${tClip.elapsedMilliseconds}ms '
        '(${clipDirty.length} dirty tiles)');

    // Saving serializes every inked tile to PNG on disk.
    final tSave = Stopwatch()..start();
    await docPageSave(surface: surface, bookId: book.id, pageId: pageId);
    debugPrint('[probe] docPageSave: ${tSave.elapsedMilliseconds}ms');

    // Reopening the page reloads every allocated tile.
    await backend.closeSurface(surface);
    final tOpen = Stopwatch()..start();
    final surface2 = await docPageOpen(bookId: book.id, pageId: pageId);
    final tiles = await backend.surfaceTiles(surface2);
    debugPrint('[probe] page reopen + surfaceTiles: ${tOpen.elapsedMilliseconds}ms '
        '(${tiles.length} tiles)');
    await backend.closeSurface(surface2);

    await libraryDeleteBook(id: book.id);
    Directory(root).deleteSync(recursive: true);
  });
}
