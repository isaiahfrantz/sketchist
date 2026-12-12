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
}

/// One sync run's outcome (mirror of the Rust SyncReportDto).
class SyncSummary {
  const SyncSummary({
    this.pushed = 0,
    this.pulled = 0,
    this.conflicts = const [],
    this.errors = const [],
  });

  final int pushed;
  final int pulled;
  final List<String> conflicts;
  final List<String> errors;
}

/// Injectable storage-provider surface (Ffi in prod, fake in widget tests).
abstract class ProvidersBackend {
  Future<List<ProviderRow>> list();
  Future<String> active();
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
            ))
        .toList();
  }

  @override
  Future<String> active() => ffi.providersActive();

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
  Future<SyncSummary> sync({String? bookPrefix, String? kind}) async {
    final r = await ffi.providersSync(bookPrefix: bookPrefix, kind: kind);
    return SyncSummary(
      pushed: r.pushed.toInt(),
      pulled: r.pulled.toInt(),
      conflicts: r.conflicts,
      errors: r.errors,
    );
  }
}