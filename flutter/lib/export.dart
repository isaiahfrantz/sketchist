import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:share_plus/share_plus.dart';

import 'bridge/export.dart' as ffi;
import 'providers.dart';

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

  /// Whole-book export bytes (`format`: `pdf` | `cbz` — the comic-archive
  /// standard, DESIGN §5.2: `page-NNN.png` entries in reading order).
  Future<ExportFile> exportBook(
      String bookId, String format, int quality,
      {bool paper = true, bool bleed = false});

  /// Encode + store the whole book inside the library at `relPath`.
  Future<String> saveBook(
      String bookId, String format, int quality, String relPath,
      {bool paper = true, bool bleed = false});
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

  @override
  Future<ExportFile> exportBook(
    String bookId,
    String format,
    int quality, {
    bool paper = true,
    bool bleed = false,
  }) async {
    final r = await ffi.exportBookBytes(
      bookId: bookId,
      format: format,
      quality: quality,
      paper: paper,
      bleed: bleed,
    );
    return ExportFile(filename: r.filename, mime: r.mime, bytes: r.bytes);
  }

  @override
  Future<String> saveBook(
    String bookId,
    String format,
    int quality,
    String relPath, {
    bool paper = true,
    bool bleed = false,
  }) =>
      ffi.exportBookSave(
        bookId: bookId,
        format: format,
        quality: quality,
        relPath: relPath,
        paper: paper,
        bleed: bleed,
      );
}

/// Message shown when OS file sharing / email is unavailable (e.g. Linux).
const String kEmailUnsupportedMessage =
    'Email sharing is not supported on this platform. '
    'Export to a local file and email it manually.';

/// OS share sheet (mail apps among the targets) + opening an exported folder or
/// remote destination URL.
abstract class ShareBackend {
  /// False on platforms where native file sharing is unimplemented (e.g. Linux).
  bool get isSupported => true;

  Future<void> share(String path, String mime, String subject);

  /// Open a `file://` directory URI or `http(s)://` remote destination URL in
  /// the OS file manager or browser. Returns false if unsupported.
  Future<bool> openLocation(Uri uri);
}

class PlatformShareBackend implements ShareBackend {
  const PlatformShareBackend();

  @override
  bool get isSupported =>
      !kIsWeb &&
      (Platform.isAndroid ||
          Platform.isIOS ||
          Platform.isMacOS ||
          Platform.isWindows);

  @override
  Future<void> share(String path, String mime, String subject) =>
      SharePlus.instance
          .share(ShareParams(files: [XFile(path)], subject: subject));

  @override
  Future<bool> openLocation(Uri uri) => openExportUri(uri);
}

/// Resolve the URI/URL to open after exporting to [dest] (`'local'`, a unique
/// endpoint id like `'webdav-home-nas'`, or a legacy kind key like `'webdav'`,
/// `'gdrive'`, `'icloud'`). For local exports, returns the enclosing `exports/`
/// directory `file://` URI.
Uri? exportDestinationUri({
  required String dest,
  required String libraryRoot,
  required List<ProviderRow> rows,
}) {
  if (dest == 'local') {
    final trimmed = libraryRoot.trim();
    if (trimmed.isEmpty) return null;
    final sep = trimmed.endsWith('/') || trimmed.endsWith('\\') ? '' : '/';
    return Uri.directory('$trimmed${sep}exports');
  }
  ProviderRow? row;
  for (final r in rows) {
    if (r.id == dest) {
      row = r;
      break;
    }
  }
  if (row == null) {
    for (final r in rows) {
      if (r.kind == dest) {
        row = r;
        break;
      }
    }
  }
  final kind = row?.kind ?? dest;
  switch (kind) {
    case 'webdav':
      final raw = row?.url.trim() ?? '';
      if (raw.isEmpty) return null;
      final normalized = raw
          .replaceFirst(RegExp(r'^davs://', caseSensitive: false), 'https://')
          .replaceFirst(RegExp(r'^dav://', caseSensitive: false), 'http://');
      final base = normalized.replaceFirst(RegExp(r'/+$'), '');
      final parsed = Uri.tryParse('$base/exports/');
      if (parsed != null &&
          (parsed.scheme == 'http' || parsed.scheme == 'https')) {
        return parsed.replace(userInfo: '');
      }
      return null;
    case 'gdrive':
    case 'googleDrive':
      final folder = row?.folder.trim() ?? '';
      return folder.isEmpty
          ? Uri.parse('https://drive.google.com/drive/my-drive')
          : Uri.parse(
              'https://drive.google.com/drive/folders/${Uri.encodeComponent(folder)}',
            );
    case 'icloud':
    case 'iCloud':
      return Uri.parse('https://www.icloud.com/iclouddrive');
    default:
      return null;
  }
}

/// Safely launch a local `file://` folder or `http(s)://` URL in the OS file
/// manager / browser without invoking a shell.
Future<bool> openExportUri(Uri uri) async {
  if (kIsWeb) return false;
  if (uri.scheme != 'file' && uri.scheme != 'http' && uri.scheme != 'https') {
    return false;
  }
  final target = uri.scheme == 'file' ? uri.toFilePath() : uri.toString();
  try {
    if (Platform.isLinux) {
      await Process.start('xdg-open', [target], mode: ProcessStartMode.detached);
      return true;
    }
    if (Platform.isMacOS) {
      await Process.start('open', [target], mode: ProcessStartMode.detached);
      return true;
    }
    if (Platform.isWindows) {
      if (uri.scheme == 'file') {
        await Process.start(
            'explorer', [target], mode: ProcessStartMode.detached);
      } else {
        await Process.start(
          'rundll32',
          ['url.dll,FileProtocolHandler', target],
          mode: ProcessStartMode.detached,
        );
      }
      return true;
    }
  } catch (_) {
    return false;
  }
  return false;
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