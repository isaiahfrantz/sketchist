import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;

/// Candidate paths for a bundled `sketchist_ffi` native library next to the
/// compiled application executable (making release bundles fully relocatable).
/// Returns the first existing path, or `null` in dev/test runs where the
/// default `../rust/target/release/` bridge path should be used instead.
String? bundledRustLibraryPath(
  String executablePath, {
  bool? isLinux,
  bool? isMacOS,
  bool? isWindows,
  bool? isIOS,
  bool Function(String path)? fileExists,
}) {
  if (executablePath.isEmpty) return null;
  final linux = isLinux ?? Platform.isLinux;
  final mac = isMacOS ?? Platform.isMacOS;
  final win = isWindows ?? Platform.isWindows;
  final ios = isIOS ?? Platform.isIOS;
  final exists = fileExists ?? (String p) => File(p).existsSync();

  final sep = win ? '\\' : '/';
  final lastSlash = executablePath.lastIndexOf(RegExp(r'[/\\]'));
  if (lastSlash < 0) return null;
  final exeDir = executablePath.substring(0, lastSlash);

  final candidates = <String>[
    if (linux) ...[
      '$exeDir/lib/libsketchist_ffi.so',
      '$exeDir/libsketchist_ffi.so',
    ],
    if (mac) ...[
      '$exeDir/../Frameworks/libsketchist_ffi.dylib',
      '$exeDir/libsketchist_ffi.dylib',
    ],
    // On iOS the executable sits directly inside the .app bundle.
    if (ios) ...[
      '$exeDir/Frameworks/libsketchist_ffi.dylib',
      '$exeDir/Frameworks/sketchist_ffi.framework/sketchist_ffi',
    ],
    if (win) ...[
      '$exeDir${sep}sketchist_ffi.dll',
      '$exeDir${sep}lib${sep}sketchist_ffi.dll',
    ],
  ];
  for (final c in candidates) {
    if (exists(c)) return c;
  }
  return null;
}

/// Resolve a bundled `sketchist_ffi` [ExternalLibrary] next to the executable so
/// packaged desktop bundles work from any working directory and any install
/// location. Returns `null` on web or in dev/test runs so [RustLib.init]
/// falls back to its default loader configuration.
ExternalLibrary? resolveBundledRustLibrary() {
  if (kIsWeb) return null;
  final path = bundledRustLibraryPath(Platform.resolvedExecutable);
  if (path == null) return null;
  return ExternalLibrary.open(path);
}
