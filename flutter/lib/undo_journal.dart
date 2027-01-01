/// Kinds of edits that can participate in the editor's chronological journal.
enum JournalKind { raster, vector, view }

/// One undoable operation. Vector commands carry a complete page-vector
/// snapshot; raster commands refer to the Rust surface history for their page;
/// view commands carry the previous page rotation.
class JournalCommand {
  const JournalCommand(
    this.kind, {
    this.pageId,
    this.payload,
    this.rotation,
  });

  final JournalKind kind;
  final String? pageId;
  final String? payload;
  final double? rotation;
}
