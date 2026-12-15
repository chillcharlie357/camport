/// Outcome of a single-photo preview download, resolved when the requested
/// member reaches a terminal state so the preview can render it while other
/// members continue independently in the queue.
final class PreviewImportResult {
  const PreviewImportResult({
    required this.completed,
    required this.queued,
    required this.failed,
    this.unverified = const {},
  });

  /// File id → local destination path for members with verified publication.
  final Map<String, String> completed;

  /// File ids whose transfers are still running in the queue.
  final List<String> queued;

  /// File id → human-readable error for members that failed or were cancelled.
  final Map<String, String> failed;

  /// File ids whose original was published but could not be verified locally.
  /// These must not be presented as saved; they need a reverify action.
  final Set<String> unverified;

  static const empty = PreviewImportResult(
    completed: {},
    queued: [],
    failed: {},
    unverified: {},
  );

  String? pathFor(String fileId) => completed[fileId];
}
