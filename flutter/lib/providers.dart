import 'dart:convert';

import 'bridge/providers.dart' as ffi;

/// One storage backend row for the picker.
class ProviderRow {
  const ProviderRow({
    required this.kind,
    required this.label,
    required this.configured,
    required this.available,
    this.url = '',
    this.user = '',
    this.folder = '',
  });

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
    String url = '',
    String user = '',
    String pass = '',
    String token = '',
    String folder = '',
  });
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
    String url = '',
    String user = '',
    String pass = '',
    String token = '',
    String folder = '',
  }) =>
      ffi.providersConfigure(
        configJson: jsonEncode(<String, String>{
          'kind': kind,
          'url': url,
          'user': user,
          'pass': pass,
          'token': token,
          'folder': folder,
        }),
      );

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