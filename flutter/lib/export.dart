import 'dart:io';

import 'package:share_plus/share_plus.dart';

import 'bridge/export.dart' as ffi;

/// One encoded export artifact.
class ExportFile {
  const ExportFile({
    required this.filename,
    required this.mime,
    required this.bytes,
  });

  final String filename;
  final String mime;
  final List<int> bytes;
}

/// Injectable export surface (Ffi in prod, fake in widget tests).
abstract class ExportBackend {
  Future<ExportFile> export(
      String bookId, String pageId, String format, int quality,
      {bool paper = false, bool bleed = false});

  /// Encode + store the export inside the library at `relPath`.
  Future<String> save(
      String bookId, String pageId, String format, int quality, String relPath,
      {bool paper = false, bool bleed = false});
}

class FfiExportBackend implements ExportBackend {
  const FfiExportBackend();

  @override
  Future<ExportFile> export(
    String bookId,
    String pageId,
    String format,
    int quality, {
    bool paper = false,
    bool bleed = false,
  }) async {
    final r = await ffi.exportPage(
      bookId: bookId,
      pageId: pageId,
      format: format,
      quality: quality,
      paper: paper,
      bleed: bleed,
    );
    return ExportFile(filename: r.filename, mime: r.mime, bytes: r.bytes);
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
  }) =>
      ffi.exportSave(
        bookId: bookId,
        pageId: pageId,
        format: format,
        quality: quality,
        relPath: relPath,
        paper: paper,
        bleed: bleed,
      );
}

/// OS share sheet (mail apps among the targets).
abstract class ShareBackend {
  Future<void> share(String path, String mime, String subject);
}

class PlatformShareBackend implements ShareBackend {
  const PlatformShareBackend();

  @override
  Future<void> share(String path, String mime, String subject) =>
      SharePlus.instance
          .share(ShareParams(files: [XFile(path)], subject: subject));
}

/// Write export bytes to a temp file; returns its path for the share sheet.
Future<String> writeTempExport(ExportFile f) async {
  // SEC-R3-02: the filename derives from Rust-built ids; strip any directory
  // component and reject traversal names before touching the filesystem.
  final safe = f.filename.split(RegExp(r'[/\\]')).last;
  if (safe.isEmpty || safe == '.' || safe == '..') {
    throw StateError('unsafe export filename');
  }
  final dir = Directory.systemTemp.createTempSync('gpen-export');
  final file = File('${dir.path}/$safe');
  await file.writeAsBytes(f.bytes);
  return file.path;
}

/// SEC-R3-02: best-effort cleanup of a temp export directory after sharing.
Future<void> cleanupTempExport(String path) async {
  try {
    await File(path).parent.delete(recursive: true);
  } catch (_) {
    // best effort only; the OS reclaims temp space eventually
  }
}