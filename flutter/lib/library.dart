import 'bridge/cells.dart';
import 'bridge/library.dart';
import 'raster.dart';

/// Launch-flow storage surface behind an injectable interface (same pattern as
/// `RasterBackend` / `SelectionBackend`) so widget tests never touch the real
/// config dir or filesystem.
abstract class LibraryBackend {
  /// True once storage has been configured (welcome-screen gate).
  Future<bool> configured();
  Future<String> defaultRoot();
  Future<String> root();
  Future<bool> configureStorage(String root);
  Future<List<BookMetaDto>> list();
  Future<BookMetaDto?> createBook(String title);
  Future<BookMetaDto?> renameBook(String id, String title);
  Future<bool> deleteBook(String id);

  /// Pages of a book, in order.
  Future<List<PageRefDto>> pages(String bookId);
  Future<PageRefDto?> addPage(String bookId);
  Future<bool> deletePage(String bookId, String pageId);

  /// Copy one or more pages from `sourceBookId` into an existing local book
  /// (`targetBookId`) or a brand-new local book (`newBookTitle`).
  Future<BookMetaDto> copyPages(
    String sourceBookId,
    List<String> pageIds, {
    String? targetBookId,
    String? newBookTitle,
  });

  /// Cells on a page as JSON strings (geometry for rendering + ids).
  Future<List<String>> cells(String bookId, String pageId);
  Future<String?> addCell(String bookId, String pageId);
  Future<bool> deleteCell(String bookId, String pageId, String cellId);
  /// Restore a cell snapshot captured by the native delete operation.
  /// Test doubles and older sessions can retain the JSON fallback.
  Future<bool> restoreDeletedCell(String bookId, String pageId, String cellId) =>
      Future.value(false);

  /// Apply a stock panel-grid template (gpen-core cells templates); returns
  /// the ids of the cells it created.
  Future<List<String>> applyTemplate(String bookId, String pageId, String templateId);

  /// Uniform rows×cols panel grid inside the content box with one consistent
  /// gutter; returns the ids of the cells it created.
  Future<List<String>> addGrid(String bookId, String pageId, int rows, int cols, double gutter);

  /// Place one cell from a kind + flat page-space points (polygon tool/import).
  Future<String?> addShape(String bookId, String pageId, String kind, List<double> points);

  /// Drag-edit: move one vertex of a cell shape (clamped to the page by core).
  Future<bool> moveVertex(String bookId, String pageId, String cellId, int index, double x, double y);

  /// Replace a cell's full shape (move, resize, rotate, flip) and reform
  /// overlapped `gutterEnabled` neighbors.
  Future<bool> updateShape(
    String bookId,
    String pageId,
    String cellId,
    String kind,
    List<double> points,
  );

  /// Pure in-memory preview of how neighbor cells reform around `activeId`
  /// during an interactive drag (no disk writes).
  Future<List<String>> previewReform(
    List<String> cellsJson,
    String activeId,
    String kind,
    List<double> points,
    double gutter,
  );

  /// Per-page layout setup (gutter + border thickness + border color). Named
  /// fetch/apply to avoid colliding with the generated bridge functions.
  Future<PageSetupDto?> fetchPageSetup(String bookId, String pageId);

  Future<bool> applyPageSetup(
    String bookId,
    String pageId,
    double gutter,
    double borderWidth,
    String borderColor,
  );

  /// Update per-cell border style and gutter/overlap behavior.
  /// Per-cell border width/color/gutter/stacking overrides plus the border
  /// line style (`borderStyle`: solid|calligraphy|jagged|dashed|none,
  /// `borderNibAngle` radians for calligraphy, `borderTexture` rough stroke).
  /// `null` style/nib/texture keeps the cell's existing values.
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
  });

  /// Open a page's raster doc into a surface; persist it back.
  Future<int> pageOpen(String bookId, String pageId);
  Future<bool> pageSave(int surface, String bookId, String pageId);
}

class FfiLibraryBackend implements LibraryBackend {
  const FfiLibraryBackend();

  @override
  Future<bool> configured() => libraryConfigured();

  @override
  Future<String> defaultRoot() => libraryDefaultRoot();

  @override
  Future<String> root() => libraryRoot();

  @override
  Future<bool> configureStorage(String root) =>
      libraryConfigureStorage(root: root);

  @override
  Future<List<BookMetaDto>> list() => libraryList();

  @override
  Future<BookMetaDto?> createBook(String title) =>
      libraryCreateBook(title: title);

  @override
  Future<BookMetaDto?> renameBook(String id, String title) =>
      libraryRenameBook(id: id, title: title);

  @override
  Future<bool> deleteBook(String id) => libraryDeleteBook(id: id);

  @override
  Future<List<PageRefDto>> pages(String bookId) =>
      libraryPages(bookId: bookId);

  @override
  Future<PageRefDto?> addPage(String bookId) => libraryAddPage(bookId: bookId);

  @override
  Future<bool> deletePage(String bookId, String pageId) =>
      libraryDeletePage(bookId: bookId, pageId: pageId);

  @override
  Future<BookMetaDto> copyPages(
    String sourceBookId,
    List<String> pageIds, {
    String? targetBookId,
    String? newBookTitle,
  }) =>
      libraryCopyPages(
        sourceBookId: sourceBookId,
        pageIds: pageIds,
        targetBookId: targetBookId,
        newBookTitle: newBookTitle,
      );

  @override
  Future<List<String>> cells(String bookId, String pageId) =>
      libraryCells(bookId: bookId, pageId: pageId);

  @override
  Future<String?> addCell(String bookId, String pageId) =>
      libraryAddCell(bookId: bookId, pageId: pageId);

  @override
  Future<bool> deleteCell(String bookId, String pageId, String cellId) =>
      libraryDeleteCell(bookId: bookId, pageId: pageId, cellId: cellId);

  @override
  Future<bool> restoreDeletedCell(String bookId, String pageId, String cellId) =>
      libraryRestoreDeletedCell(
          bookId: bookId, pageId: pageId, cellId: cellId);

  @override
  Future<List<String>> applyTemplate(
          String bookId, String pageId, String templateId) async =>
      await cellsApplyTemplate(
          bookId: bookId, pageId: pageId, templateId: templateId) ??
      [];

  @override
  Future<List<String>> addGrid(
    String bookId,
    String pageId,
    int rows,
    int cols,
    double gutter,
  ) async =>
      await cellsAddGrid(
          bookId: bookId, pageId: pageId, rows: rows, cols: cols, gutter: gutter) ??
      [];

  @override
  Future<String?> addShape(
    String bookId,
    String pageId,
    String kind,
    List<double> points,
  ) =>
      cellsAddShape(bookId: bookId, pageId: pageId, kind: kind, points: points);

  @override
  Future<bool> moveVertex(
    String bookId,
    String pageId,
    String cellId,
    int index,
    double x,
    double y,
  ) =>
      cellsMoveVertex(
          bookId: bookId, pageId: pageId, cellId: cellId, index: index, x: x, y: y);

  @override
  Future<bool> updateShape(
    String bookId,
    String pageId,
    String cellId,
    String kind,
    List<double> points,
  ) =>
      cellsUpdateShape(
        bookId: bookId,
        pageId: pageId,
        cellId: cellId,
        kind: kind,
        points: points,
      );

  @override
  Future<List<String>> previewReform(
    List<String> cellsJson,
    String activeId,
    String kind,
    List<double> points,
    double gutter,
  ) =>
      cellsPreviewReform(
        cellsJson: cellsJson,
        activeId: activeId,
        kind: kind,
        points: points,
        gutter: gutter,
      );

  @override
  Future<PageSetupDto?> fetchPageSetup(String bookId, String pageId) =>
      pageSetup(bookId: bookId, pageId: pageId);

  @override
  Future<bool> applyPageSetup(
    String bookId,
    String pageId,
    double gutter,
    double borderWidth,
    String borderColor,
  ) =>
      pageSetSetup(
        bookId: bookId,
        pageId: pageId,
        gutter: gutter,
        borderWidth: borderWidth,
        borderColor: borderColor,
      );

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
  }) =>
      cellsSetStyle(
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
      );

  @override
  Future<int> pageOpen(String bookId, String pageId) =>
      docPageOpen(bookId: bookId, pageId: pageId);

  @override
  Future<bool> pageSave(int surface, String bookId, String pageId) =>
      traceFfi('docPageSave',
          () => docPageSave(surface: surface, bookId: bookId, pageId: pageId));
}