import 'package:flutter/material.dart';

import 'bridge/library.dart';
import 'providers.dart';

String shortSha(String sha) {
  if (sha.isEmpty) return '—';
  return sha.length <= 8 ? sha : sha.substring(0, 8);
}

String formatSyncTimestamp(int ms, String fallback) {
  final raw = ms > 0 ? ms : int.tryParse(fallback);
  if (raw == null || raw <= 0) return fallback.isEmpty ? '—' : fallback;
  final dt = DateTime.fromMillisecondsSinceEpoch(raw).toLocal();
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  return '${months[dt.month - 1]} ${dt.day}, ${dt.year} $hh:$mm';
}

({String label, Color color, IconData icon}) statusMeta(
  String status,
  ColorScheme cs,
) =>
    switch (status) {
      'inSync' => (
          label: 'In sync',
          color: Colors.green.shade700,
          icon: Icons.check_circle_outline,
        ),
      'localOnly' => (
          label: 'Local only',
          color: cs.primary,
          icon: Icons.laptop_outlined,
        ),
      'remoteOnly' => (
          label: 'Offloaded (remote only)',
          color: Colors.teal.shade700,
          icon: Icons.cloud_outlined,
        ),
      'localNewer' => (
          label: 'Local modified',
          color: Colors.orange.shade800,
          icon: Icons.upload_outlined,
        ),
      'remoteNewer' => (
          label: 'Remote modified',
          color: Colors.blue.shade700,
          icon: Icons.download_outlined,
        ),
      'diverged' => (
          label: 'Differs (both sides)',
          color: cs.error,
          icon: Icons.compare_arrows,
        ),
      _ => (label: status, color: cs.onSurfaceVariant, icon: Icons.sync),
    };

/// Home-page Book Sync dialog: lists all known local and remote books on the
/// designated sync host (`.books/`), lets the user select one or more books,
/// and supports Push, Pull (including selecting from multiple remote copies),
/// Pull as (create a new local copy), Offload (push + remove local), and
/// selective Delete.
class BookSyncDialog extends StatefulWidget {
  const BookSyncDialog({
    super.key,
    required this.providers,
    required this.onOpenStorageSettings,
    this.onDeleteLocalBook,
  });

  final ProvidersBackend providers;
  final Future<void> Function(BuildContext context) onOpenStorageSettings;
  final Future<void> Function(String bookId)? onDeleteLocalBook;

  @override
  State<BookSyncDialog> createState() => _BookSyncDialogState();
}

class _BookSyncDialogState extends State<BookSyncDialog> {
  bool _loading = true;
  bool _busy = false;
  String _busyLabel = '';
  String _targetLabel = '';
  List<BookSyncRow> _books = const [];
  final Set<String> _selected = {};
  final Map<String, String> _selectedCopyByBook = {};
  String _report = '';
  bool _hasError = false;
  List<String> _trace = const [];

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh({bool keepReport = false}) async {
    setState(() {
      _loading = true;
      _busyLabel = 'Checking books & SHA-256 manifests…';
      if (!keepReport) {
        _report = '';
        _hasError = false;
      }
    });
    try {
      final res = await widget.providers.listBookSync();
      if (!mounted) return;
      final validIds = {for (final b in res.books) b.bookId};
      _selected.removeWhere((id) => !validIds.contains(id));
      for (final b in res.books) {
        if (b.remoteCopies.isNotEmpty) {
          final current = _selectedCopyByBook[b.bookId];
          final stillValid = current != null &&
              b.remoteCopies.any((c) => c.copyId == current);
          if (!stillValid) {
            _selectedCopyByBook[b.bookId] = b.remoteCopies.first.copyId;
          }
        } else {
          _selectedCopyByBook.remove(b.bookId);
        }
      }
      setState(() {
        _loading = false;
        _targetLabel = res.targetLabel;
        _books = res.books;
        if (!res.ok && res.error.isNotEmpty) {
          _report = res.error;
          _hasError = true;
        }
        if (res.trace.isNotEmpty) {
          _trace = res.trace;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _report = 'Failed to list books: $e';
        _hasError = true;
      });
    }
  }

  List<BookSyncRow> get _selectedRows =>
      _books.where((b) => _selected.contains(b.bookId)).toList();

  bool get _canPush =>
      !_busy && !_loading && _selectedRows.any((b) => b.localExists);

  bool get _canPull =>
      !_busy && !_loading && _selectedRows.any((b) => b.remoteExists);

  bool get _canOffload =>
      !_busy && !_loading && _selectedRows.any((b) => b.localExists);

  /// "Pull as..." is enabled when a single remote book is selected that either
  /// has multiple remote copies OR differs from the local SHA-256 (or when
  /// pulling any remote copy into a separate local book).
  BookSyncRow? get _pullAsCandidate {
    if (_busy || _loading) return null;
    final rows = _selectedRows;
    if (rows.length != 1) return null;
    final b = rows.first;
    if (!b.remoteExists) return null;
    final selectedCopyId = _selectedCopyByBook[b.bookId] ?? '';
    final chosenCopy = b.remoteCopies
        .where((c) => c.copyId == selectedCopyId)
        .firstOrNull;
    final remoteSha = chosenCopy?.bookSha256 ?? b.remoteSha256;
    final hasMultipleCopies = b.remoteCopies.length > 1;
    final shaDiffers = !b.localExists || b.localSha256 != remoteSha;
    return (hasMultipleCopies || shaDiffers) ? b : null;
  }

  Future<void> _runPush() async {
    final targets = _selectedRows.where((b) => b.localExists).toList();
    if (targets.isEmpty) return;
    setState(() {
      _busy = true;
      _busyLabel = 'Pushing ${targets.length} book(s)…';
      _report = '';
      _hasError = false;
      _trace = const [];
    });
    final messages = <String>[];
    final errors = <String>[];
    final trace = <String>[];
    try {
      for (final b in targets) {
        final force = b.remoteExists && b.localSha256 != b.remoteSha256;
        final res = await widget.providers.pushBook(b.bookId, force: force);
        trace.addAll(res.trace);
        if (res.ok) {
          messages.add(res.message.isNotEmpty ? res.message : 'Pushed ${b.title}');
        } else {
          errors.addAll(res.errors.isEmpty ? ['Push failed for ${b.title}'] : res.errors);
        }
      }
    } catch (e) {
      errors.add('Push failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _hasError = errors.isNotEmpty;
          _report = errors.isNotEmpty
              ? 'Errors: ${errors.join("; ")}'
              : messages.join(' · ');
          _trace = trace;
        });
      }
    }
    if (!mounted) return;
    await _refresh(keepReport: true);
  }

  Future<void> _runPull() async {
    final targets = _selectedRows.where((b) => b.remoteExists).toList();
    if (targets.isEmpty) return;
    setState(() {
      _busy = true;
      _busyLabel = 'Pulling ${targets.length} book(s)…';
      _report = '';
      _hasError = false;
      _trace = const [];
    });
    final messages = <String>[];
    final errors = <String>[];
    final trace = <String>[];
    try {
      for (final b in targets) {
        final cid = _selectedCopyByBook[b.bookId];
        final force = b.localExists &&
            (b.status == 'localNewer' ||
                b.status == 'diverged' ||
                (cid != null && cid.isNotEmpty));
        final res = await widget.providers.pullBook(
          b.bookId,
          copyId: (cid == null || cid.isEmpty) ? null : cid,
          force: force,
        );
        trace.addAll(res.trace);
        if (res.ok) {
          messages.add(res.message.isNotEmpty ? res.message : 'Pulled ${b.title}');
        } else {
          errors.addAll(res.errors.isEmpty ? ['Pull failed for ${b.title}'] : res.errors);
        }
      }
    } catch (e) {
      errors.add('Pull failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _hasError = errors.isNotEmpty;
          _report = errors.isNotEmpty
              ? 'Errors: ${errors.join("; ")}'
              : messages.join(' · ');
          _trace = trace;
        });
      }
    }
    if (!mounted) return;
    await _refresh(keepReport: true);
  }

  Future<void> _runPullAs() async {
    final b = _pullAsCandidate;
    if (b == null) return;
    final cid = _selectedCopyByBook[b.bookId] ?? '';
    final chosenCopy = b.remoteCopies
        .where((c) => c.copyId == cid)
        .firstOrNull;
    final defaultTitle = chosenCopy != null && !chosenCopy.isPrimary
        ? '${b.title} (${chosenCopy.label})'
        : '${b.title} (copy)';
    final newTitle = await showDialog<String>(
      context: context,
      builder: (_) => _PullAsTitleDialog(
        defaultTitle: defaultTitle,
        copyLabel: chosenCopy?.label ?? 'Primary',
        shortHash: shortSha(chosenCopy?.bookSha256 ?? b.remoteSha256),
      ),
    );
    if (newTitle == null || newTitle.trim().isEmpty || !mounted) return;
    setState(() {
      _busy = true;
      _busyLabel = 'Pulling copy as "$newTitle"…';
      _report = '';
      _hasError = false;
      _trace = const [];
    });
    try {
      final res = await widget.providers.pullBook(
        b.bookId,
        copyId: cid.isEmpty ? null : cid,
        pullAsTitle: newTitle.trim(),
      );
      if (!mounted) return;
      setState(() {
        _hasError = !res.ok;
        _report = res.ok
            ? res.message
            : (res.errors.isNotEmpty ? res.errors.join('; ') : 'Pull as failed');
        _trace = res.trace;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _hasError = true;
          _report = 'Pull as failed: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    await _refresh(keepReport: true);
  }

  Future<void> _runOffload() async {
    final targets = _selectedRows.where((b) => b.localExists).toList();
    if (targets.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Offload selected books?'),
        content: Text(
          '${targets.length == 1 ? '"${targets.first.title}"' : '${targets.length} books'} '
          'will be synced to $_targetLabel (preserving any differing remote copy) '
          'and removed from local storage. You can pull them back anytime.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('offload-confirm-btn'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Offload'),
          ),
        ],
      ),
    );
    if (!(confirmed ?? false) || !mounted) return;
    setState(() {
      _busy = true;
      _busyLabel = 'Offloading ${targets.length} book(s)…';
      _report = '';
      _hasError = false;
      _trace = const [];
    });
    final messages = <String>[];
    final errors = <String>[];
    final trace = <String>[];
    try {
      for (final b in targets) {
        final res = await widget.providers.offloadBook(b.bookId);
        trace.addAll(res.trace);
        if (res.ok) {
          messages.add(res.message.isNotEmpty ? res.message : 'Offloaded ${b.title}');
        } else {
          errors.addAll(res.errors.isEmpty ? ['Offload failed for ${b.title}'] : res.errors);
        }
      }
    } catch (e) {
      errors.add('Offload failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _hasError = errors.isNotEmpty;
          _report = errors.isNotEmpty
              ? 'Errors: ${errors.join("; ")}'
              : messages.join(' · ');
          _trace = trace;
        });
      }
    }
    if (!mounted) return;
    await _refresh(keepReport: true);
  }

  Future<void> _deleteBookRow(BookSyncRow b) async {
    final res = await showDialog<DeleteBookChoice>(
      context: context,
      builder: (_) => DeleteBookWithRemoteDialog(
        bookId: b.bookId,
        bookTitle: b.title,
        localExists: b.localExists,
        providers: widget.providers,
        preloadedCopies: b.remoteCopies,
        preloadedTargetLabel: _targetLabel,
      ),
    );
    if (res == null || !mounted) return;
    setState(() {
      _busy = true;
      _busyLabel = 'Deleting "${b.title}"…';
      _report = '';
      _hasError = false;
    });
    final msgs = <String>[];
    final errs = <String>[];
    try {
      if (res.deleteLocal && b.localExists && widget.onDeleteLocalBook != null) {
        await widget.onDeleteLocalBook!(b.bookId);
        msgs.add('Removed local "${b.title}"');
      }
      if (res.remoteCopyIds.isNotEmpty) {
        final del = await widget.providers.deleteRemoteCopies(
          b.bookId,
          res.remoteCopyIds,
        );
        if (del.ok) {
          msgs.add(del.message);
        } else {
          errs.addAll(del.errors);
        }
        _trace = del.trace;
      }
    } catch (e) {
      errs.add('Delete failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _hasError = errs.isNotEmpty;
          _report = errs.isNotEmpty ? errs.join('; ') : msgs.join(' · ');
        });
      }
    }
    if (!mounted) return;
    await _refresh(keepReport: true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final pullAsRow = _pullAsCandidate;
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.sync, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Book sync'),
                if (_targetLabel.isNotEmpty)
                  Text(
                    'Sync host: $_targetLabel (.books/)',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: _busy || _loading ? null : () => _refresh(),
            icon: const Icon(Icons.refresh, size: 20),
          ),
          IconButton(
            key: const Key('book-sync-settings-btn'),
            tooltip: 'Storage providers',
            onPressed: _busy
                ? null
                : () async {
                    await widget.onOpenStorageSettings(context);
                    if (mounted) await _refresh();
                  },
            icon: const Icon(Icons.settings, size: 20),
          ),
        ],
      ),
      content: SizedBox(
        width: 620,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_books.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Text(
                      '${_books.length} book${_books.length == 1 ? '' : 's'} · ${_selected.length} selected',
                      style: theme.textTheme.labelMedium,
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                                _selected
                                  ..clear()
                                  ..addAll(_books.map((b) => b.bookId));
                              }),
                      child: const Text('Select all'),
                    ),
                    TextButton(
                      onPressed: _busy || _selected.isEmpty
                          ? null
                          : () => setState(() => _selected.clear()),
                      child: const Text('Clear'),
                    ),
                  ],
                ),
              ),
            if (_loading)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Column(
                  children: [
                    const LinearProgressIndicator(),
                    const SizedBox(height: 8),
                    Text(_busyLabel, style: theme.textTheme.bodySmall),
                  ],
                ),
              )
            else if (_books.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Text(
                  _hasError
                      ? 'Configure and designate a remote sync location in Storage providers to sync books.'
                      : 'No local or remote books found yet.',
                  style: theme.textTheme.bodyMedium,
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 340),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: _books.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (ctx, i) {
                    final b = _books[i];
                    final checked = _selected.contains(b.bookId);
                    final st = statusMeta(b.status, cs);
                    final selCopy = _selectedCopyByBook[b.bookId] ??
                        (b.remoteCopies.isNotEmpty
                            ? b.remoteCopies.first.copyId
                            : '');
                    return Padding(
                      key: Key('book-sync-row-${b.bookId}'),
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Checkbox(
                            key: Key('book-sync-check-${b.bookId}'),
                            value: checked,
                            onChanged: _busy
                                ? null
                                : (v) => setState(() {
                                      if (v ?? false) {
                                        _selected.add(b.bookId);
                                      } else {
                                        _selected.remove(b.bookId);
                                      }
                                    }),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        b.title,
                                        style: theme.textTheme.titleSmall,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: st.color.withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(st.icon, size: 13, color: st.color),
                                          const SizedBox(width: 4),
                                          Text(
                                            st.label,
                                            style: theme.textTheme.labelSmall
                                                ?.copyWith(color: st.color),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Local: ${b.localExists ? '${b.localPageCount}p · ${shortSha(b.localSha256)} · ${formatSyncTimestamp(b.localModifiedMs, b.localUpdatedAt)}' : 'Not on device'}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                                Text(
                                  'Remote: ${b.remoteExists ? '${b.remotePageCount}p · ${shortSha(b.remoteSha256)} · ${formatSyncTimestamp(b.remoteModifiedMs, b.remoteUpdatedAt)}' : 'Not on sync host'}'
                                  '${b.changedFiles > 0 && b.localExists && b.remoteExists ? ' · ${b.changedFiles} file(s) differ' : ''}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                                if (b.remoteCopies.length > 1) ...[
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Text(
                                        'Remote copy: ',
                                        style: theme.textTheme.labelSmall,
                                      ),
                                      Expanded(
                                        child: DropdownButton<String>(
                                          key: Key('book-sync-copy-${b.bookId}'),
                                          isDense: true,
                                          isExpanded: true,
                                          value: b.remoteCopies.any(
                                                  (c) => c.copyId == selCopy)
                                              ? selCopy
                                              : b.remoteCopies.first.copyId,
                                          items: [
                                            for (final c in b.remoteCopies)
                                              DropdownMenuItem<String>(
                                                value: c.copyId,
                                                child: Text(
                                                  '${c.label} · ${shortSha(c.bookSha256)} · ${formatSyncTimestamp(c.modifiedMs, c.updatedAt)}',
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: theme
                                                      .textTheme.bodySmall,
                                                ),
                                              ),
                                          ],
                                          onChanged: _busy
                                              ? null
                                              : (v) {
                                                  if (v != null) {
                                                    setState(() =>
                                                        _selectedCopyByBook[
                                                            b.bookId] = v);
                                                  }
                                                },
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                          IconButton(
                            key: Key('book-sync-delete-${b.bookId}'),
                            icon: const Icon(Icons.delete_outline, size: 18),
                            tooltip: 'Delete ${b.title}',
                            onPressed: _busy ? null : () => _deleteBookRow(b),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            if (_busy) ...[
              const SizedBox(height: 8),
              const LinearProgressIndicator(),
              const SizedBox(height: 4),
              Text(_busyLabel, style: theme.textTheme.bodySmall),
            ],
            if (_report.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _report,
                  style: _hasError
                      ? TextStyle(color: cs.error)
                      : theme.textTheme.bodySmall,
                ),
              ),
            if (_trace.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  dense: true,
                  initiallyExpanded: _hasError,
                  title: Text(
                    'Activity trace (${_trace.length})',
                    style: theme.textTheme.labelMedium,
                  ),
                  children: [
                    Container(
                      width: double.infinity,
                      constraints: const BoxConstraints(maxHeight: 120),
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: SingleChildScrollView(
                        child: SelectableText(
                          _trace.join('\n'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontFamily: 'monospace',
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
        OutlinedButton.icon(
          key: const Key('book-sync-offload-btn'),
          onPressed: _canOffload ? _runOffload : null,
          icon: const Icon(Icons.cloud_upload_outlined, size: 16),
          label: const Text('Offload'),
        ),
        OutlinedButton.icon(
          key: const Key('book-sync-pull-as-btn'),
          onPressed: pullAsRow != null ? _runPullAs : null,
          icon: const Icon(Icons.file_copy_outlined, size: 16),
          label: const Text('Pull as…'),
        ),
        OutlinedButton.icon(
          key: const Key('book-sync-pull-btn'),
          onPressed: _canPull ? _runPull : null,
          icon: const Icon(Icons.download_outlined, size: 16),
          label: const Text('Pull'),
        ),
        FilledButton.icon(
          key: const Key('book-sync-push-btn'),
          onPressed: _canPush ? _runPush : null,
          icon: const Icon(Icons.upload_outlined, size: 16),
          label: const Text('Push'),
        ),
      ],
    );
  }
}

/// User's choices from [DeleteBookWithRemoteDialog].
class DeleteBookChoice {
  const DeleteBookChoice({
    required this.deleteLocal,
    required this.remoteCopyIds,
  });

  final bool deleteLocal;
  final List<String> remoteCopyIds;
}

/// Book deletion confirmation dialog that probes the designated sync host for
/// any remote copies (primary + backup copies) and lets the user choose zero,
/// some, or all remote copies to also delete.
class DeleteBookWithRemoteDialog extends StatefulWidget {
  const DeleteBookWithRemoteDialog({
    super.key,
    required this.bookId,
    required this.bookTitle,
    required this.localExists,
    required this.providers,
    this.preloadedCopies,
    this.preloadedTargetLabel,
  });

  final String bookId;
  final String bookTitle;
  final bool localExists;
  final ProvidersBackend providers;
  final List<RemoteCopyRow>? preloadedCopies;
  final String? preloadedTargetLabel;

  @override
  State<DeleteBookWithRemoteDialog> createState() =>
      _DeleteBookWithRemoteDialogState();
}

class _DeleteBookWithRemoteDialogState
    extends State<DeleteBookWithRemoteDialog> {
  bool _checking = false;
  bool _deleteLocal = true;
  String _targetLabel = '';
  List<RemoteCopyRow> _copies = const [];
  final Set<String> _selectedRemote = {};
  String _remoteError = '';

  @override
  void initState() {
    super.initState();
    _deleteLocal = widget.localExists;
    if (widget.preloadedCopies != null) {
      _copies = widget.preloadedCopies!;
      _targetLabel = widget.preloadedTargetLabel ?? '';
    } else {
      _probeRemote();
    }
  }

  Future<void> _probeRemote() async {
    setState(() => _checking = true);
    try {
      final res = await widget.providers.remoteCopies(widget.bookId);
      if (!mounted) return;
      setState(() {
        _checking = false;
        _targetLabel = res.targetLabel;
        _copies = res.copies;
        _remoteError = res.error;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _remoteError = 'Could not check remote copies: $e';
      });
    }
  }

  String _keyForCopy(RemoteCopyRow c) => c.isPrimary ? 'primary' : c.copyId;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canConfirm =
        (widget.localExists && _deleteLocal) || _selectedRemote.isNotEmpty;
    return AlertDialog(
      title: const Text('Delete book?'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.localExists)
                CheckboxListTile(
                  key: const Key('delete-local-checkbox'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _deleteLocal,
                  onChanged: _copies.isEmpty
                      ? null
                      : (v) => setState(() => _deleteLocal = v ?? true),
                  title: Text('Delete local copy of "${widget.bookTitle}"'),
                  subtitle: const Text(
                    'All local pages and artwork will be deleted permanently.',
                  ),
                )
              else
                Text(
                  '"${widget.bookTitle}" has no local copy on this device.',
                  style: theme.textTheme.bodyMedium,
                ),
              if (_checking) ...[
                const SizedBox(height: 10),
                const LinearProgressIndicator(),
                const SizedBox(height: 4),
                Text(
                  'Checking designated sync host for remote copies…',
                  style: theme.textTheme.bodySmall,
                ),
              ],
              if (_remoteError.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _remoteError,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
              if (_copies.isNotEmpty) ...[
                const Divider(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Remote copies${_targetLabel.isNotEmpty ? ' on $_targetLabel' : ''}',
                        style: theme.textTheme.labelLarge,
                      ),
                    ),
                    TextButton(
                      key: const Key('delete-remote-select-all'),
                      onPressed: () => setState(() {
                        _selectedRemote
                          ..clear()
                          ..addAll(_copies.map(_keyForCopy));
                      }),
                      child: const Text('Select all'),
                    ),
                    TextButton(
                      key: const Key('delete-remote-select-none'),
                      onPressed: () => setState(() => _selectedRemote.clear()),
                      child: const Text('None'),
                    ),
                  ],
                ),
                Text(
                  'Select zero or more remote copies to also delete:',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 4),
                for (final c in _copies)
                  CheckboxListTile(
                    key: Key('delete-remote-copy-${_keyForCopy(c)}'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _selectedRemote.contains(_keyForCopy(c)),
                    onChanged: (v) => setState(() {
                      final k = _keyForCopy(c);
                      if (v ?? false) {
                        _selectedRemote.add(k);
                      } else {
                        _selectedRemote.remove(k);
                      }
                    }),
                    title: Text(c.label),
                    subtitle: Text(
                      '${c.pageCount}p · ${shortSha(c.bookSha256)} · '
                      '${formatSyncTimestamp(c.modifiedMs, c.updatedAt)}',
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('delete-book-confirm-btn'),
          onPressed: canConfirm
              ? () => Navigator.of(context).pop(
                    DeleteBookChoice(
                      deleteLocal: widget.localExists && _deleteLocal,
                      remoteCopyIds: _selectedRemote.toList(),
                    ),
                  )
              : null,
          child: const Text('Delete'),
        ),
      ],
    );
  }
}

/// Selection returned by [CopyPagesDialog].
class CopyPagesSelection {
  const CopyPagesSelection({
    required this.pageIds,
    this.targetBookId,
    this.newBookTitle,
  });

  final List<String> pageIds;
  final String? targetBookId;
  final String? newBookTitle;
}

/// Editor dialog for copying one or more pages from the current book to any
/// other existing LOCAL book or to a brand-new local book.
class CopyPagesDialog extends StatefulWidget {
  const CopyPagesDialog({
    super.key,
    required this.sourceBookTitle,
    required this.pages,
    required this.initialPageId,
    required this.otherLocalBooks,
  });

  final String sourceBookTitle;
  final List<PageRefDto> pages;
  final String? initialPageId;
  final List<BookMetaDto> otherLocalBooks;

  @override
  State<CopyPagesDialog> createState() => _CopyPagesDialogState();
}

class _CopyPagesDialogState extends State<CopyPagesDialog> {
  final Set<String> _selectedPages = {};
  bool _createNewBook = false;
  String? _targetBookId;
  final TextEditingController _newTitle = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.initialPageId != null &&
        widget.pages.any((p) => p.id == widget.initialPageId)) {
      _selectedPages.add(widget.initialPageId!);
    } else if (widget.pages.isNotEmpty) {
      _selectedPages.add(widget.pages.first.id);
    }
    if (widget.otherLocalBooks.isNotEmpty) {
      _targetBookId = widget.otherLocalBooks.first.id;
      _createNewBook = false;
    } else {
      _createNewBook = true;
    }
  }

  @override
  void dispose() {
    _newTitle.dispose();
    super.dispose();
  }

  bool get _canSubmit {
    if (_selectedPages.isEmpty) return false;
    if (_createNewBook) return _newTitle.text.trim().isNotEmpty;
    return _targetBookId != null && _targetBookId!.isNotEmpty;
  }

  void _submit() {
    if (!_canSubmit) return;
    final ordered = [
      for (final p in widget.pages)
        if (_selectedPages.contains(p.id)) p.id,
    ];
    Navigator.of(context).pop(
      CopyPagesSelection(
        pageIds: ordered,
        targetBookId: _createNewBook ? null : _targetBookId,
        newBookTitle: _createNewBook ? _newTitle.text.trim() : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasOtherLocal = widget.otherLocalBooks.isNotEmpty;
    return AlertDialog(
      title: const Text('Copy pages'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Select pages from "${widget.sourceBookTitle}"',
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                  TextButton(
                    key: const Key('copy-pages-select-all'),
                    onPressed: () => setState(() {
                      _selectedPages
                        ..clear()
                        ..addAll(widget.pages.map((p) => p.id));
                    }),
                    child: const Text('All'),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _selectedPages.clear()),
                    child: const Text('None'),
                  ),
                ],
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 160),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (var i = 0; i < widget.pages.length; i++)
                      CheckboxListTile(
                        key: Key('copy-page-check-${widget.pages[i].id}'),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: _selectedPages.contains(widget.pages[i].id),
                        onChanged: (v) => setState(() {
                          if (v ?? false) {
                            _selectedPages.add(widget.pages[i].id);
                          } else {
                            _selectedPages.remove(widget.pages[i].id);
                          }
                        }),
                        title: Text(
                          'Page ${i + 1} (${widget.pages[i].id})'
                          '${widget.pages[i].id == widget.initialPageId ? ' · current' : ''}',
                        ),
                      ),
                  ],
                ),
              ),
              const Divider(height: 16),
              Text('Destination (local books only)',
                  style: theme.textTheme.labelLarge),
              RadioListTile<bool>(
                key: const Key('copy-dest-existing'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: false,
                groupValue: _createNewBook,
                onChanged: hasOtherLocal
                    ? (v) => setState(() => _createNewBook = v ?? false)
                    : null,
                title: const Text('Existing local book'),
                subtitle: hasOtherLocal
                    ? null
                    : const Text('No other local books available'),
              ),
              if (!_createNewBook && hasOtherLocal)
                Padding(
                  padding: const EdgeInsets.only(left: 16, bottom: 8),
                  child: DropdownButtonFormField<String>(
                    key: const Key('copy-target-book-dropdown'),
                    value: _targetBookId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Target local book',
                      isDense: true,
                    ),
                    items: [
                      for (final b in widget.otherLocalBooks)
                        DropdownMenuItem<String>(
                          value: b.id,
                          child: Text(b.title, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) => setState(() => _targetBookId = v),
                  ),
                ),
              RadioListTile<bool>(
                key: const Key('copy-dest-new'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: true,
                groupValue: _createNewBook,
                onChanged: (v) => setState(() => _createNewBook = v ?? true),
                title: const Text('New local book'),
              ),
              if (_createNewBook)
                Padding(
                  padding: const EdgeInsets.only(left: 16, top: 4),
                  child: TextField(
                    key: const Key('copy-new-book-title'),
                    controller: _newTitle,
                    autofocus: true,
                    textInputAction: TextInputAction.done,
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _submit(),
                    decoration: const InputDecoration(
                      labelText: 'New book title',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('copy-pages-confirm-btn'),
          onPressed: _canSubmit ? _submit : null,
          child: const Text('Copy pages'),
        ),
      ],
    );
  }
}

class _PullAsTitleDialog extends StatefulWidget {
  const _PullAsTitleDialog({
    required this.defaultTitle,
    required this.copyLabel,
    required this.shortHash,
  });

  final String defaultTitle;
  final String copyLabel;
  final String shortHash;

  @override
  State<_PullAsTitleDialog> createState() => _PullAsTitleDialogState();
}

class _PullAsTitleDialogState extends State<_PullAsTitleDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.defaultTitle,
  )..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.defaultTitle.length,
    );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final v = _controller.text.trim();
    if (v.isEmpty) return;
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Pull as new local book'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Download "${widget.copyLabel}" (${widget.shortHash}) '
            'as a separate local book without overwriting existing local copies.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('pull-as-title-field'),
            controller: _controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(
              labelText: 'New local book title',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('pull-as-confirm-btn'),
          onPressed: _submit,
          child: const Text('Pull as'),
        ),
      ],
    );
  }
}
