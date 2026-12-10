import 'bridge/library.dart';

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
  Future<bool> deleteBook(String id);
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
  Future<bool> deleteBook(String id) => libraryDeleteBook(id: id);
}