import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';

import 'bridge/selection.dart' show ClipDto;
import 'bridge/stamps.dart' as ffi;
import 'bridge/stroke.dart';
import 'editor_widgets.dart' show ToolGlyph;
import 'raster.dart';
import 'raster_pane.dart';
import 'viewport.dart';

/// One saved custom stamp (metadata + PNG bytes).
class StampItem {
  const StampItem({
    required this.id,
    required this.name,
    required this.width,
    required this.height,
    required this.png,
    this.createdAt = '',
  });

  final String id;
  final String name;
  final int width;
  final int height;
  final Uint8List png;
  final String createdAt;
}

/// Injectable custom-stamp backend (FFI in prod, fake in widget tests).
abstract class StampBackend {
  Future<List<StampItem>> list();
  Future<StampItem> saveSurface(int surface, {String? id, required String name});
  Future<List<DirtyTile>> loadSurface(int surface, Uint8List png);
  Future<List<DirtyTile>> loadRgbaSurface(
    int surface,
    Uint8List rgba,
    int width,
    int height,
  );
  Future<List<DirtyTile>> clearSurface(int surface);
  Future<bool> delete(String id);
}

class FfiStampBackend implements StampBackend {
  const FfiStampBackend();

  static StampItem _fromDto(ffi.StampDto d) => StampItem(
        id: d.id,
        name: d.name,
        width: d.width,
        height: d.height,
        png: d.png,
        createdAt: d.createdAt,
      );

  @override
  Future<List<StampItem>> list() async {
    try {
      final rows = await ffi.stampsList();
      return rows.map(_fromDto).toList();
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<StampItem> saveSurface(
    int surface, {
    String? id,
    required String name,
  }) async {
    final dto = await ffi.stampsSaveSurface(
      surface: surface,
      id: id,
      name: name,
    );
    return _fromDto(dto);
  }

  @override
  Future<List<DirtyTile>> loadSurface(int surface, Uint8List png) =>
      ffi.stampsLoadSurface(surface: surface, png: png);

  @override
  Future<List<DirtyTile>> loadRgbaSurface(
    int surface,
    Uint8List rgba,
    int width,
    int height,
  ) =>
      ffi.stampsLoadRgbaSurface(
        surface: surface,
        rgba: rgba,
        width: width,
        height: height,
      );

  @override
  Future<List<DirtyTile>> clearSurface(int surface) =>
      ffi.stampsClearSurface(surface: surface);

  @override
  Future<bool> delete(String id) => ffi.stampsDelete(id: id);
}

/// Thumbnail preview of a stamp's PNG bytes over a subtle checkerboard backdrop.
class StampThumbnail extends StatelessWidget {
  const StampThumbnail({
    super.key,
    required this.png,
    this.size = 32,
  });

  final Uint8List png;
  final double size;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          border: Border.all(color: cs.outlineVariant),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            const CustomPaint(painter: _CheckerPainter(cell: 6)),
            if (png.length >= 8)
              Padding(
                padding: const EdgeInsets.all(2),
                child: Image.memory(
                  png,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) =>
                      Icon(Icons.approval, size: size * 0.6),
                ),
              )
            else
              Icon(Icons.approval, size: size * 0.6),
          ],
        ),
      ),
    );
  }
}

class _CheckerPainter extends CustomPainter {
  const _CheckerPainter({this.cell = 10});

  final double cell;

  @override
  void paint(Canvas canvas, Size size) {
    final light = Paint()..color = const Color(0xFFE6E6EA);
    final dark = Paint()..color = const Color(0xFFCBCBD2);
    canvas.drawRect(Offset.zero & size, light);
    for (double y = 0; y < size.height; y += cell) {
      final row = (y / cell).floor();
      for (double x = 0; x < size.width; x += cell) {
        final col = (x / cell).floor();
        if ((row + col).isOdd) {
          canvas.drawRect(Rect.fromLTWH(x, y, cell, cell), dark);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_CheckerPainter old) => old.cell != cell;
}

/// Result returned when closing [StampManagerDialog].
class StampManagerResult {
  const StampManagerResult({
    required this.stamps,
    this.selectedStamp,
  });

  final List<StampItem> stamps;
  final StampItem? selectedStamp;
}

/// Custom stamp manager + drawing editor dialog:
/// - Opened via long-hold on the Stamp tool or "Turn into stamp" on a selection.
/// - Lists saved custom stamps (create, select, edit, delete).
/// - Requires a name when saving a stamp.
/// - Embeds a live 256×256 drawing canvas using the normal Rust drawing tools
///   (Pen, Pencil, Brush, Pastel, Chalk, Flat Brush, Airbrush, Smudge, Eraser,
///   Fill, Color picker, Size, Undo/Redo, Clear), which can be toggled to
///   full screen and back without losing strokes.
class StampManagerDialog extends StatefulWidget {
  const StampManagerDialog({
    super.key,
    required this.stampBackend,
    required this.rasterBackend,
    required this.tools,
    required this.initialColor,
    required this.pickColor,
    this.initialSelectedId,
    this.initialClip,
  });

  final StampBackend stampBackend;
  final RasterBackend rasterBackend;
  final List<ToolDto> tools;
  final Color initialColor;
  final Future<Color?> Function(BuildContext context, Color current) pickColor;
  final String? initialSelectedId;

  /// Optional selection clip (e.g. from "Turn into stamp") loaded into the
  /// canvas for creating a brand-new named stamp.
  final ClipDto? initialClip;

  @override
  State<StampManagerDialog> createState() => _StampManagerDialogState();
}

class _StampManagerDialogState extends State<StampManagerDialog> {
  static const int _canvasDim = 256;

  final TextEditingController _name = TextEditingController();
  final FfiTileImages _tiles = FfiTileImages();
  final CanvasViewport _vp = CanvasViewport();
  final Stopwatch _clock = Stopwatch();

  List<StampItem> _stamps = const [];
  String? _editingId;
  int? _surface;
  StrokeController? _ctrl;
  Future<void> _feedQ = Future<void>.value();

  late List<ToolDto> _drawTools;
  String _toolId = 'core.pen';
  String _mode = 'draw'; // 'draw' | 'fill'
  late Color _color = widget.initialColor;
  double _size = 8.0;
  int _histUndo = 0;
  int _histRedo = 0;
  bool _fullscreen = false;
  bool _dirtyCanvas = false;
  bool _busy = false;
  String _error = '';
  String _status = '';

  @override
  void initState() {
    super.initState();
    _drawTools = widget.tools.where((t) => t.id != 'core.stamp').toList();
    if (_drawTools.isEmpty) {
      _drawTools = const [
        ToolDto(
          id: 'core.pen',
          name: 'Pen',
          baseSize: 6.0,
          colorR: 16,
          colorG: 16,
          colorB: 20,
        ),
        ToolDto(
          id: 'core.eraser',
          name: 'Eraser',
          baseSize: 18.0,
          colorR: 255,
          colorG: 255,
          colorB: 255,
        ),
      ];
    }
    _toolId = _drawTools.first.id;
    _size = _drawTools.first.baseSize.clamp(1.0, 48.0);
    _init();
  }

  Future<void> _init() async {
    final surf = await widget.rasterBackend.openSurface(_canvasDim, _canvasDim);
    final list = await widget.stampBackend.list();
    if (!mounted) {
      if (surf > 0) await widget.rasterBackend.closeSurface(surf);
      return;
    }
    _surface = surf > 0 ? surf : null;
    if (_surface != null) {
      _tiles.bind(_surface!);
      _ctrl = StrokeController(
        backend: widget.rasterBackend,
        surface: _surface!,
        images: _tiles,
      );
    }
    setState(() => _stamps = list);

    final clip = widget.initialClip;
    if (clip != null && _surface != null) {
      _editingId = null;
      _name.clear();
      final dirty = await widget.stampBackend.loadRgbaSurface(
        _surface!,
        clip.data,
        clip.width,
        clip.height,
      );
      if (dirty.isNotEmpty) {
        await _tiles.uploadDirty(dirty, _canvasDim);
      }
      if (mounted) {
        setState(() {
          _dirtyCanvas = true;
          _status = 'Selection loaded — enter a name and save.';
        });
      }
      return;
    }

    // Otherwise load the initially selected stamp if present.
    final selId = widget.initialSelectedId;
    if (selId != null) {
      final hit = list.where((s) => s.id == selId).firstOrNull;
      if (hit != null) {
        await _loadStamp(hit);
      }
    }
  }

  @override
  void dispose() {
    final surf = _surface;
    final c = _ctrl;
    _surface = null;
    _ctrl = null;
    _feedQ = _feedQ.then((_) async {
      if (c != null) await c.end();
      if (surf != null) await widget.rasterBackend.closeSurface(surf);
    });
    _tiles.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _loadStamp(StampItem stamp) async {
    final surf = _surface;
    setState(() {
      _editingId = stamp.id;
      _name.text = stamp.name;
      _error = '';
      _status = '';
      _dirtyCanvas = false;
    });
    if (surf == null) return;
    final dirty = await widget.stampBackend.loadSurface(surf, stamp.png);
    if (dirty.isNotEmpty) {
      await _tiles.uploadDirty(dirty, _canvasDim);
    }
    await _refreshHistory();
  }

  Future<void> _startNew() async {
    final surf = _surface;
    setState(() {
      _editingId = null;
      _name.clear();
      _error = '';
      _status = '';
      _dirtyCanvas = false;
    });
    if (surf == null) return;
    final dirty = await widget.stampBackend.clearSurface(surf);
    if (dirty.isNotEmpty) {
      await _tiles.uploadDirty(dirty, _canvasDim);
    }
    await _refreshHistory();
  }

  Future<void> _clearCanvas() async {
    final surf = _surface;
    if (surf == null) return;
    final dirty = await widget.stampBackend.clearSurface(surf);
    if (dirty.isNotEmpty) {
      await _tiles.uploadDirty(dirty, _canvasDim);
    }
    if (mounted) {
      setState(() {
        _dirtyCanvas = true;
        _error = '';
      });
    }
    await _refreshHistory();
  }

  Future<void> _refreshHistory() async {
    final surf = _surface;
    if (surf == null) return;
    final h = await widget.rasterBackend.history(surf);
    if (!mounted) return;
    setState(() {
      _histUndo = h.undo;
      _histRedo = h.redo;
    });
  }

  Future<void> _undo() async {
    final surf = _surface;
    if (surf == null) return;
    final dirty = await widget.rasterBackend.undo(surf);
    if (dirty.isNotEmpty) await _tiles.uploadDirty(dirty, _canvasDim);
    await _refreshHistory();
  }

  Future<void> _redo() async {
    final surf = _surface;
    if (surf == null) return;
    final dirty = await widget.rasterBackend.redo(surf);
    if (dirty.isNotEmpty) await _tiles.uploadDirty(dirty, _canvasDim);
    await _refreshHistory();
  }

  Future<StampItem?> _saveCurrent() async {
    final trimmed = _name.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _error = 'Please enter a name for this stamp.');
      return null;
    }
    final surf = _surface;
    if (surf == null) return null;
    setState(() {
      _busy = true;
      _error = '';
      _status = '';
    });
    try {
      await _feedQ;
      final saved = await widget.stampBackend.saveSurface(
        surf,
        id: _editingId,
        name: trimmed,
      );
      final updated = await widget.stampBackend.list();
      if (!mounted) return saved;
      setState(() {
        _stamps = updated;
        _editingId = saved.id;
        _name.text = saved.name;
        _dirtyCanvas = false;
        _status = 'Saved "${saved.name}" (${saved.width}×${saved.height})';
      });
      return saved;
    } catch (e) {
      if (!mounted) return null;
      setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteStamp(StampItem stamp) async {
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await widget.stampBackend.delete(stamp.id);
      final updated = await widget.stampBackend.list();
      if (!mounted) return;
      final wasEditing = _editingId == stamp.id;
      setState(() {
        _stamps = updated;
        if (wasEditing) {
          _editingId = null;
          _name.clear();
          _dirtyCanvas = false;
        }
        _status = 'Deleted "${stamp.name}"';
      });
      if (wasEditing && _surface != null) {
        final dirty = await widget.stampBackend.clearSurface(_surface!);
        if (dirty.isNotEmpty) await _tiles.uploadDirty(dirty, _canvasDim);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Delete failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _useCurrent() async {
    StampItem? chosen;
    if (_dirtyCanvas || _editingId == null) {
      chosen = await _saveCurrent();
      if (chosen == null) return;
    } else {
      final existing = _stamps.where((s) => s.id == _editingId).firstOrNull;
      if (existing != null && existing.name != _name.text.trim()) {
        chosen = await _saveCurrent();
        if (chosen == null) return;
      } else {
        chosen = existing;
      }
    }
    if (!mounted) return;
    Navigator.of(context).pop(
      StampManagerResult(stamps: _stamps, selectedStamp: chosen),
    );
  }

  void _onCanvasDown(PointerDownEvent e, double displaySize) {
    final surf = _surface;
    final ctrl = _ctrl;
    if (surf == null || ctrl == null) return;
    final scale = displaySize / _canvasDim;
    if (scale <= 0) return;
    final px = (e.localPosition.dx / scale).clamp(0.0, _canvasDim - 1.0);
    final py = (e.localPosition.dy / scale).clamp(0.0, _canvasDim - 1.0);
    if (_mode == 'fill') {
      _feedQ = _feedQ.then((_) async {
        final dirty = await widget.rasterBackend.floodFill(
          FloodFillDto(
            surface: surf,
            x: px,
            y: py,
            r: (_color.r * 255).round(),
            g: (_color.g * 255).round(),
            b: (_color.b * 255).round(),
            tolerance: 32,
            contiguous: true,
          ),
        );
        if (dirty.isNotEmpty) await _tiles.uploadDirty(dirty, _canvasDim);
        if (mounted) setState(() => _dirtyCanvas = true);
        await _refreshHistory();
      });
      return;
    }
    if (!_clock.isRunning) _clock.start();
    final tool = e.kind == PointerDeviceKind.invertedStylus
        ? 'core.eraser'
        : _toolId;
    final cfg = ToolConfigDto(
      size: _size,
      colorR: (_color.r * 255).round(),
      colorG: (_color.g * 255).round(),
      colorB: (_color.b * 255).round(),
    );
    final sample = SampleDto(
      x: px,
      y: py,
      t: _clock.elapsedMicroseconds / 1000.0,
      pressure: e.pressureMax > e.pressureMin && e.pressure > 0
          ? e.pressure
          : 0.5,
      pointerKind: switch (e.kind) {
        PointerDeviceKind.stylus => PointerKindDto.pen,
        PointerDeviceKind.invertedStylus => PointerKindDto.invertedStylus,
        PointerDeviceKind.touch => PointerKindDto.touch,
        _ => PointerKindDto.mouse,
      },
      buttons: e.buttons,
      tiltX: 0.0,
      tiltY: 0.0,
    );
    setState(() => _dirtyCanvas = true);
    _feedQ = _feedQ.then((_) async {
      await ctrl.begin(tool, tileSize: _canvasDim, config: cfg);
      await ctrl.feed([sample]);
    });
  }

  void _onCanvasMove(PointerMoveEvent e, double displaySize) {
    final ctrl = _ctrl;
    if (ctrl == null || _mode != 'draw') return;
    final scale = displaySize / _canvasDim;
    if (scale <= 0) return;
    final px = (e.localPosition.dx / scale).clamp(0.0, _canvasDim - 1.0);
    final py = (e.localPosition.dy / scale).clamp(0.0, _canvasDim - 1.0);
    final sample = SampleDto(
      x: px,
      y: py,
      t: _clock.elapsedMicroseconds / 1000.0,
      pressure: e.pressureMax > e.pressureMin && e.pressure > 0
          ? e.pressure
          : 0.5,
      pointerKind: switch (e.kind) {
        PointerDeviceKind.stylus => PointerKindDto.pen,
        PointerDeviceKind.invertedStylus => PointerKindDto.invertedStylus,
        PointerDeviceKind.touch => PointerKindDto.touch,
        _ => PointerKindDto.mouse,
      },
      buttons: e.buttons,
      tiltX: 0.0,
      tiltY: 0.0,
    );
    _feedQ = _feedQ.then((_) => ctrl.feed([sample]));
  }

  void _onCanvasUp() {
    final ctrl = _ctrl;
    if (ctrl == null || _mode != 'draw') return;
    _feedQ = _feedQ.then((_) async {
      await ctrl.end();
      await _refreshHistory();
    });
  }

  Widget _drawingToolbar({required bool compact}) {
    final cs = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 2,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final t in _drawTools)
          Tooltip(
            message: t.name,
            child: InkWell(
              key: Key('stamp-tool-${t.id}'),
              borderRadius: BorderRadius.circular(6),
              onTap: () => setState(() {
                _mode = 'draw';
                _toolId = t.id;
                _size = t.baseSize.clamp(1.0, 48.0);
              }),
              child: Container(
                width: compact ? 32 : 40,
                height: compact ? 32 : 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _mode == 'draw' && _toolId == t.id
                      ? cs.primaryContainer
                      : null,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: ToolGlyph(
                  t.id,
                  size: compact ? 18 : 20,
                  color: _mode == 'draw' && _toolId == t.id
                      ? cs.primary
                      : null,
                ),
              ),
            ),
          ),
        Tooltip(
          message: 'Fill',
          child: InkWell(
            key: const Key('stamp-tool-fill'),
            borderRadius: BorderRadius.circular(6),
            onTap: () => setState(() => _mode = 'fill'),
            child: Container(
              width: compact ? 32 : 40,
              height: compact ? 32 : 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _mode == 'fill' ? cs.primaryContainer : null,
                borderRadius: BorderRadius.circular(6),
              ),
              child: ToolGlyph(
                'fill',
                size: compact ? 18 : 20,
                color: _mode == 'fill' ? cs.primary : null,
              ),
            ),
          ),
        ),
        Tooltip(
          message: 'Ink color',
          child: InkWell(
            key: const Key('stamp-ink-color'),
            borderRadius: BorderRadius.circular(14),
            onTap: () async {
              final picked = await widget.pickColor(context, _color);
              if (picked != null && mounted) setState(() => _color = picked);
            },
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: _color,
                  shape: BoxShape.circle,
                  border: Border.all(color: cs.outline, width: 1.5),
                ),
              ),
            ),
          ),
        ),
        SizedBox(
          width: compact ? 92 : 130,
          child: Slider(
            key: const Key('stamp-brush-size'),
            min: 1,
            max: 48,
            value: _size.clamp(1.0, 48.0),
            label: _size.round().toString(),
            onChanged: (v) => setState(() => _size = v),
          ),
        ),
        IconButton(
          icon: const Icon(Icons.undo, size: 18),
          tooltip: 'Undo',
          visualDensity: VisualDensity.compact,
          onPressed: _histUndo > 0 ? _undo : null,
        ),
        IconButton(
          icon: const Icon(Icons.redo, size: 18),
          tooltip: 'Redo',
          visualDensity: VisualDensity.compact,
          onPressed: _histRedo > 0 ? _redo : null,
        ),
        IconButton(
          key: const Key('stamp-clear-btn'),
          icon: const Icon(Icons.layers_clear, size: 18),
          tooltip: 'Clear stamp canvas',
          visualDensity: VisualDensity.compact,
          onPressed: _clearCanvas,
        ),
        IconButton(
          key: const Key('stamp-fullscreen-btn'),
          icon: Icon(
            _fullscreen ? Icons.close_fullscreen : Icons.open_in_full,
            size: 18,
          ),
          tooltip: _fullscreen ? 'Exit full screen' : 'Edit full screen',
          visualDensity: VisualDensity.compact,
          onPressed: () => setState(() => _fullscreen = !_fullscreen),
        ),
      ],
    );
  }

  Widget _stampCanvas(double displaySize) {
    final scale = displaySize / _canvasDim;
    _vp
      ..scale = scale
      ..offsetX = 0
      ..offsetY = 0
      ..rotation = 0;
    return Container(
      key: const Key('stamp-editor-canvas'),
      width: displaySize,
      height: displaySize,
      decoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).colorScheme.outline),
        borderRadius: BorderRadius.circular(6),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(5),
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) => _onCanvasDown(e, displaySize),
          onPointerMove: (e) => _onCanvasMove(e, displaySize),
          onPointerUp: (_) => _onCanvasUp(),
          onPointerCancel: (_) => _onCanvasUp(),
          child: Stack(
            fit: StackFit.expand,
            children: [
              const CustomPaint(painter: _CheckerPainter(cell: 12)),
              RasterPane(
                tiles: _tiles,
                tileSize: _canvasDim,
                viewport: _vp,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFullscreen(BuildContext context) {
    return Dialog.fullscreen(
      key: const Key('stamp-fullscreen-view'),
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.close_fullscreen),
            tooltip: 'Exit full screen',
            onPressed: () => setState(() => _fullscreen = false),
          ),
          title: SizedBox(
            width: 280,
            child: TextField(
              key: const Key('stamp-name-field'),
              controller: _name,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) {
                if (!_busy) _saveCurrent();
              },
              decoration: const InputDecoration(
                hintText: 'Stamp name (required)',
                isDense: true,
                border: UnderlineInputBorder(),
              ),
            ),
          ),
          actions: [
            if (_error.isNotEmpty)
              Center(
                child: Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Text(
                    _error,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                ),
              ),
            OutlinedButton(
              key: const Key('stamp-save-btn'),
              onPressed: _busy ? null : _saveCurrent,
              child: const Text('Save stamp'),
            ),
            const SizedBox(width: 8),
            FilledButton(
              key: const Key('stamp-use-btn'),
              onPressed: _busy ? null : _useCurrent,
              child: const Text('Use stamp'),
            ),
            const SizedBox(width: 12),
          ],
        ),
        body: Column(
          children: [
            Material(
              color: Theme.of(context).colorScheme.surfaceContainer,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: _drawingToolbar(compact: false),
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final side =
                      (constraints.maxWidth < constraints.maxHeight
                              ? constraints.maxWidth
                              : constraints.maxHeight) -
                          32;
                  return Center(
                    child: _stampCanvas(side.clamp(220.0, 900.0)),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_fullscreen) {
      return _buildFullscreen(context);
    }
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('Custom stamps'),
      content: SizedBox(
        width: 680,
        height: 460,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Left: saved stamps list (select / edit / delete)
            SizedBox(
              width: 220,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Saved (${_stamps.length})',
                          style: theme.textTheme.labelLarge,
                        ),
                      ),
                      TextButton.icon(
                        key: const Key('stamp-new-btn'),
                        onPressed: _busy ? null : _startNew,
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('New'),
                      ),
                    ],
                  ),
                  const Divider(height: 8),
                  Expanded(
                    child: _stamps.isEmpty
                        ? Center(
                            child: Text(
                              'No stamps yet.\nDraw one on the right and give it a name.',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall,
                            ),
                          )
                        : ListView.separated(
                            itemCount: _stamps.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 4),
                            itemBuilder: (context, i) {
                              final s = _stamps[i];
                              final active = _editingId == s.id;
                              return InkWell(
                                key: Key('stamp-list-item-${s.id}'),
                                borderRadius: BorderRadius.circular(8),
                                onTap: () => _loadStamp(s),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 6),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: active
                                          ? theme.colorScheme.primary
                                          : theme.dividerColor,
                                      width: active ? 1.5 : 1,
                                    ),
                                    color: active
                                        ? theme.colorScheme.primaryContainer
                                            .withValues(alpha: 0.3)
                                        : null,
                                  ),
                                  child: Row(
                                    children: [
                                      StampThumbnail(png: s.png, size: 34),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              s.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style:
                                                  theme.textTheme.bodyMedium,
                                            ),
                                            Text(
                                              '${s.width}×${s.height}',
                                              style: theme.textTheme.bodySmall,
                                            ),
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        key: Key('stamp-delete-${s.id}'),
                                        icon: const Icon(
                                          Icons.delete_outline,
                                          size: 18,
                                        ),
                                        tooltip: 'Delete ${s.name}',
                                        visualDensity: VisualDensity.compact,
                                        onPressed: _busy
                                            ? null
                                            : () => _deleteStamp(s),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            const VerticalDivider(width: 20),
            // Right: name input, compact drawing tools, small live canvas + fullscreen button
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      key: const Key('stamp-name-field'),
                      controller: _name,
                      autofocus: widget.initialClip != null,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) {
                        if (!_busy) _saveCurrent();
                      },
                      decoration: const InputDecoration(
                        labelText: 'Stamp name (required)',
                        hintText: 'e.g. Starburst, Speed Lines, Flower',
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    _drawingToolbar(compact: true),
                    const SizedBox(height: 8),
                    Center(child: _stampCanvas(236)),
                    if (_error.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          _error,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ),
                    if (_status.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          _status,
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy
              ? null
              : () => Navigator.of(context).pop(
                    StampManagerResult(stamps: _stamps),
                  ),
          child: const Text('Close'),
        ),
        OutlinedButton(
          key: const Key('stamp-save-btn'),
          onPressed: _busy ? null : _saveCurrent,
          child: const Text('Save stamp'),
        ),
        FilledButton(
          key: const Key('stamp-use-btn'),
          onPressed: _busy ? null : _useCurrent,
          child: const Text('Use stamp'),
        ),
      ],
    );
  }
}
