import 'dart:convert';

import 'bridge/providers.dart' as ffi;

/// One storage endpoint row for the picker.
class ProviderRow {
  const ProviderRow({
    String? id,
    this.name = '',
    required this.kind,
    required this.label,
    required this.configured,
    required this.available,
    this.url = '',
    this.user = '',
    this.folder = '',
    this.isSyncTarget = false,
  }) : id = id ?? kind;

  /// Unique endpoint identifier (`'local'`, `'webdav-home-nas'`, etc.).
  final String id;
  /// User-chosen unique display name (empty on unconfigured kind placeholders).
  final String name;
  final String kind;
  final String label;
  final bool configured;
  final bool available;
  /// Non-secret fields for prefilling the form (UX-R3-02).
  final String url;
  final String user;
  final String folder;
  /// True when this endpoint is designated as the `.books/` sync location.
  final bool isSyncTarget;
}

/// One remote copy (primary or backup) of a book in `.books/<bookId>/`.
class RemoteCopyRow {
  const RemoteCopyRow({
    required this.copyId,
    required this.isPrimary,
    required this.label,
    required this.title,
    required this.pageCount,
    this.updatedAt = '',
    this.modifiedMs = 0,
    this.bookSha256 = '',
  });

  /// Empty string for the primary copy; non-empty id for backup copies.
  final String copyId;
  final bool isPrimary;
  final String label;
  final String title;
  final int pageCount;
  final String updatedAt;
  final int modifiedMs;
  final String bookSha256;
}

/// One book's local vs remote sync status in the Book Sync dialog.
class BookSyncRow {
  const BookSyncRow({
    required this.bookId,
    required this.title,
    required this.localExists,
    this.localPageCount = 0,
    this.localUpdatedAt = '',
    this.localModifiedMs = 0,
    this.localSha256 = '',
    required this.remoteExists,
    this.remotePageCount = 0,
    this.remoteUpdatedAt = '',
    this.remoteModifiedMs = 0,
    this.remoteSha256 = '',
    required this.status,
    this.changedFiles = 0,
    this.remoteCopies = const [],
  });

  final String bookId;
  final String title;
  final bool localExists;
  final int localPageCount;
  final String localUpdatedAt;
  final int localModifiedMs;
  final String localSha256;
  final bool remoteExists;
  final int remotePageCount;
  final String remoteUpdatedAt;
  final int remoteModifiedMs;
  final String remoteSha256;
  /// One of `'inSync'`, `'localOnly'`, `'remoteOnly'`, `'localNewer'`,
  /// `'remoteNewer'`, `'diverged'`.
  final String status;
  final int changedFiles;
  final List<RemoteCopyRow> remoteCopies;
}

/// Result of listing local + remote books against the designated sync host.
class BookSyncListResult {
  const BookSyncListResult({
    required this.ok,
    this.targetId = '',
    this.targetLabel = '',
    this.books = const [],
    this.error = '',
    this.trace = const [],
  });

  final bool ok;
  final String targetId;
  final String targetLabel;
  final List<BookSyncRow> books;
  final String error;
  final List<String> trace;
}

/// Result of pushing, pulling, offloading, or deleting remote copies.
class BookSyncActionResult {
  const BookSyncActionResult({
    required this.ok,
    required this.bookId,
    this.createdBookId,
    this.savedRemoteCopyId,
    this.filesTransferred = 0,
    this.message = '',
    this.errors = const [],
    this.trace = const [],
  });

  final bool ok;
  final String bookId;
  final String? createdBookId;
  final String? savedRemoteCopyId;
  final int filesTransferred;
  final String message;
  final List<String> errors;
  final List<String> trace;
}

/// Result of looking up remote copies of one book (used during book deletion).
class RemoteCopiesResult {
  const RemoteCopiesResult({
    required this.hasSyncTarget,
    this.targetLabel = '',
    this.copies = const [],
    this.error = '',
    this.trace = const [],
  });

  final bool hasSyncTarget;
  final String targetLabel;
  final List<RemoteCopyRow> copies;
  final String error;
  final List<String> trace;
}

/// One sync run's outcome (mirror of the Rust SyncReportDto).
class SyncSummary {
  const SyncSummary({
    this.pushed = 0,
    this.pulled = 0,
    this.conflicts = const [],
    this.errors = const [],
    this.trace = const [],
  });

  final int pushed;
  final int pulled;
  final List<String> conflicts;
  final List<String> errors;
  final List<String> trace;
}

/// Outcome of testing an endpoint's reachability and credentials.
class ProviderTestResult {
  const ProviderTestResult({
    required this.ok,
    required this.message,
    this.trace = const [],
  });

  final bool ok;
  final String message;
  final List<String> trace;
}

/// Injectable storage-provider surface (Ffi in prod, fake in widget tests).
abstract class ProvidersBackend {
  Future<List<ProviderRow>> list();
  Future<String> active();
  Future<ProviderTestResult> testConnection(
    String kind, {
    String id = '',
    String name = '',
    String url = '',
    String user = '',
    String pass = '',
    String token = '',
    String folder = '',
  });
  Future<void> configure(
    String kind, {
    String id = '',
    String name = '',
    String url = '',
    String user = '',
    String pass = '',
    String token = '',
    String folder = '',
  });
  Future<void> deleteEndpoint(String id);
  Future<void> setActive(String kind);
  Future<String?> syncTarget();
  Future<ProviderTestResult> setSyncTarget(
    String? id, {
    bool createBooksDir = true,
  });
  Future<BookSyncListResult> listBookSync();
  Future<BookSyncActionResult> pushBook(String bookId, {bool force = false});
  Future<BookSyncActionResult> pullBook(
    String bookId, {
    String? copyId,
    String? pullAsTitle,
    bool force = false,
  });
  Future<BookSyncActionResult> offloadBook(String bookId);
  Future<RemoteCopiesResult> remoteCopies(String bookId);
  Future<BookSyncActionResult> deleteRemoteCopies(
    String bookId,
    List<String> copyIds,
  );
  Future<SyncSummary> sync({String? bookPrefix, String? kind});
}

class FfiProvidersBackend implements ProvidersBackend {
  const FfiProvidersBackend();

  @override
  Future<List<ProviderRow>> list() async {
    final rows = await ffi.providersList();
    return rows
        .map((r) => ProviderRow(
              id: r.id,
              name: r.name,
              kind: r.kind,
              label: r.label,
              configured: r.configured,
              available: r.available,
              url: r.url,
              user: r.user,
              folder: r.folder,
              isSyncTarget: r.isSyncTarget,
            ))
        .toList();
  }

  @override
  Future<String> active() => ffi.providersActive();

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
    final r = await ffi.providersTest(
      configJson: jsonEncode(<String, String>{
        'id': id,
        'name': name,
        'kind': kind,
        'url': url,
        'user': user,
        'pass': pass,
        'token': token,
        'folder': folder,
      }),
    );
    return ProviderTestResult(
      ok: r.ok,
      message: r.message,
      trace: r.trace,
    );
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
  }) =>
      ffi.providersConfigure(
        configJson: jsonEncode(<String, String>{
          'id': id,
          'name': name,
          'kind': kind,
          'url': url,
          'user': user,
          'pass': pass,
          'token': token,
          'folder': folder,
        }),
      );

  @override
  Future<void> deleteEndpoint(String id) => ffi.providersDelete(id: id);

  @override
  Future<void> setActive(String kind) => ffi.providersSetActive(kind: kind);

  @override
  Future<String?> syncTarget() => ffi.providersSyncTarget();

  @override
  Future<ProviderTestResult> setSyncTarget(
    String? id, {
    bool createBooksDir = true,
  }) async {
    final r = await ffi.providersSetSyncTarget(
      id: id,
      createBooksDir: createBooksDir,
    );
    return ProviderTestResult(ok: r.ok, message: r.message, trace: r.trace);
  }

  static RemoteCopyRow _mapCopy(ffi.RemoteCopyDto c) => RemoteCopyRow(
        copyId: c.copyId,
        isPrimary: c.isPrimary,
        label: c.label,
        title: c.title,
        pageCount: c.pageCount,
        updatedAt: c.updatedAt,
        modifiedMs: c.modifiedMs.toInt(),
        bookSha256: c.bookSha256,
      );

  static BookSyncActionResult _mapAction(ffi.BookSyncActionDto r) =>
      BookSyncActionResult(
        ok: r.ok,
        bookId: r.bookId,
        createdBookId: r.createdBookId,
        savedRemoteCopyId: r.savedRemoteCopyId,
        filesTransferred: r.filesTransferred,
        message: r.message,
        errors: r.errors,
        trace: r.trace,
      );

  @override
  Future<BookSyncListResult> listBookSync() async {
    final r = await ffi.bookSyncList();
    return BookSyncListResult(
      ok: r.ok,
      targetId: r.targetId,
      targetLabel: r.targetLabel,
      books: r.books
          .map((b) => BookSyncRow(
                bookId: b.bookId,
                title: b.title,
                localExists: b.localExists,
                localPageCount: b.localPageCount,
                localUpdatedAt: b.localUpdatedAt,
                localModifiedMs: b.localModifiedMs.toInt(),
                localSha256: b.localSha256,
                remoteExists: b.remoteExists,
                remotePageCount: b.remotePageCount,
                remoteUpdatedAt: b.remoteUpdatedAt,
                remoteModifiedMs: b.remoteModifiedMs.toInt(),
                remoteSha256: b.remoteSha256,
                status: b.status,
                changedFiles: b.changedFiles,
                remoteCopies: b.remoteCopies.map(_mapCopy).toList(),
              ))
          .toList(),
      error: r.error,
      trace: r.trace,
    );
  }

  @override
  Future<BookSyncActionResult> pushBook(
    String bookId, {
    bool force = false,
  }) async =>
      _mapAction(await ffi.bookSyncPush(bookId: bookId, force: force));

  @override
  Future<BookSyncActionResult> pullBook(
    String bookId, {
    String? copyId,
    String? pullAsTitle,
    bool force = false,
  }) async =>
      _mapAction(await ffi.bookSyncPull(
        bookId: bookId,
        copyId: copyId,
        pullAsTitle: pullAsTitle,
        force: force,
      ));

  @override
  Future<BookSyncActionResult> offloadBook(String bookId) async =>
      _mapAction(await ffi.bookSyncOffload(bookId: bookId));

  @override
  Future<RemoteCopiesResult> remoteCopies(String bookId) async {
    final r = await ffi.bookSyncRemoteCopies(bookId: bookId);
    return RemoteCopiesResult(
      hasSyncTarget: r.hasSyncTarget,
      targetLabel: r.targetLabel,
      copies: r.copies.map(_mapCopy).toList(),
      error: r.error,
      trace: r.trace,
    );
  }

  @override
  Future<BookSyncActionResult> deleteRemoteCopies(
    String bookId,
    List<String> copyIds,
  ) async =>
      _mapAction(await ffi.bookSyncDeleteRemoteCopies(
        bookId: bookId,
        copyIds: copyIds,
      ));

  @override
  Future<SyncSummary> sync({String? bookPrefix, String? kind}) async {
    final r = await ffi.providersSync(bookPrefix: bookPrefix, kind: kind);
    return SyncSummary(
      pushed: r.pushed.toInt(),
      pulled: r.pulled.toInt(),
      conflicts: r.conflicts,
      errors: r.errors,
      trace: r.trace,
    );
  }
}