import 'dart:convert';

import 'package:flutter/services.dart' show LogicalKeyboardKey;

/// One keyboard binding: logical key id + label + modifiers. `ctrl` matches
/// Ctrl on desktop and Cmd on macOS at dispatch time.
class ShortcutBinding {
  const ShortcutBinding(this.keyId, this.label, this.ctrl, this.shift);

  final int keyId;
  final String label;
  final bool ctrl;
  final bool shift;

  String get display =>
      '${ctrl ? 'Ctrl+' : ''}${shift ? 'Shift+' : ''}$label';
}

class ShortcutDef {
  const ShortcutDef(this.action, this.label, this.def);

  final String action;
  final String label;
  final ShortcutBinding def;
}

/// Standard defaults (GIMP-ish letter keys + Ctrl/Cmd chords).
final List<ShortcutDef> kShortcuts = <ShortcutDef>[
  ShortcutDef('undo', 'Undo stroke',
      ShortcutBinding(LogicalKeyboardKey.keyZ.keyId, 'Z', true, false)),
  ShortcutDef('redo', 'Redo stroke',
      ShortcutBinding(LogicalKeyboardKey.keyZ.keyId, 'Z', true, true)),
  ShortcutDef('pen', 'Pen tool',
      ShortcutBinding(LogicalKeyboardKey.keyB.keyId, 'B', false, false)),
  ShortcutDef('eraser', 'Eraser tool',
      ShortcutBinding(LogicalKeyboardKey.keyE.keyId, 'E', false, false)),
  ShortcutDef('fill', 'Fill tool',
      ShortcutBinding(LogicalKeyboardKey.keyF.keyId, 'F', false, false)),
  ShortcutDef('select', 'Select tool',
      ShortcutBinding(LogicalKeyboardKey.keyS.keyId, 'S', false, false)),
  ShortcutDef('eyedropper', 'Color picker',
      ShortcutBinding(LogicalKeyboardKey.keyI.keyId, 'I', false, false)),
  ShortcutDef('copy', 'Copy selection',
      ShortcutBinding(LogicalKeyboardKey.keyC.keyId, 'C', true, false)),
  ShortcutDef('paste', 'Paste selection',
      ShortcutBinding(LogicalKeyboardKey.keyV.keyId, 'V', true, false)),
  ShortcutDef('eraseSel', 'Erase selection',
      ShortcutBinding(LogicalKeyboardKey.delete.keyId, 'Del', false, false)),
  ShortcutDef('deselect', 'Deselect',
      ShortcutBinding(LogicalKeyboardKey.escape.keyId, 'Esc', false, false)),
  ShortcutDef('sizeDown', 'Decrease size',
      ShortcutBinding(LogicalKeyboardKey.bracketLeft.keyId, '[', false, false)),
  ShortcutDef('sizeUp', 'Increase size',
      ShortcutBinding(LogicalKeyboardKey.bracketRight.keyId, ']', false, false)),
  ShortcutDef('flipH', 'Flip horizontal',
      ShortcutBinding(LogicalKeyboardKey.keyH.keyId, 'H', false, false)),
  ShortcutDef('flipV', 'Flip vertical',
      ShortcutBinding(LogicalKeyboardKey.keyV.keyId, 'V', false, false)),
  ShortcutDef('rotate', 'Rotate 90',
      ShortcutBinding(LogicalKeyboardKey.keyR.keyId, 'R', false, false)),
  ShortcutDef('zoomIn', 'Zoom in',
      ShortcutBinding(LogicalKeyboardKey.equal.keyId, '=', true, false)),
  ShortcutDef('zoomOut', 'Zoom out',
      ShortcutBinding(LogicalKeyboardKey.minus.keyId, '-', true, false)),
  ShortcutDef('zoomReset', 'Fit page width',
      ShortcutBinding(LogicalKeyboardKey.digit0.keyId, '0', true, false)),
  ShortcutDef('help', 'Shortcuts & settings',
      ShortcutBinding(LogicalKeyboardKey.slash.keyId, '?', false, true)),
];

Map<String, ShortcutBinding> defaultShortcuts() => {
      for (final d in kShortcuts) d.action: d.def,
    };

/// Persisted override map: `action -> [keyId, label, ctrl, shift]`.
String shortcutsEncode(Map<String, ShortcutBinding> map) => jsonEncode({
      for (final e in map.entries)
        e.key: [e.value.keyId, e.value.label, e.value.ctrl, e.value.shift],
    });

/// Decode a persisted override map; malformed entries are skipped.
Map<String, ShortcutBinding> shortcutsDecode(String raw) {
  try {
    final v = jsonDecode(raw);
    if (v is! Map) return {};
    final out = <String, ShortcutBinding>{};
    v.forEach((k, val) {
      if (val is! List || val.length != 4) return;
      final keyId = (val[0] as num?)?.toInt();
      final label = val[1] as String?;
      final ctrl = val[2] as bool?;
      final shift = val[3] as bool?;
      if (keyId == null || label == null || ctrl == null || shift == null) {
        return;
      }
      out[k as String] = ShortcutBinding(keyId, label, ctrl, shift);
    });
    return out;
  } catch (_) {
    return {};
  }
}