import 'bridge/lib.dart';

export 'bridge/lib.dart' show LabStats, Point;

/// Injectable stats source (ARCHITECTURE_PLAN.md §4): production calls into
/// Rust through flutter_rust_bridge; widget tests substitute a fake because
/// the test harness has no native library loaded.
abstract class StatsBackend {
  Future<LabStats> tick(double nowMs, double? gapMs);
  Future<void> reset();
}

class FfiStatsBackend implements StatsBackend {
  const FfiStatsBackend();

  @override
  Future<LabStats> tick(double nowMs, double? gapMs) =>
      labTick(nowMs: nowMs, gapMs: gapMs);

  @override
  Future<void> reset() => labReset();
}
