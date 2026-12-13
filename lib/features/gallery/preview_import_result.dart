/// Outcome of a preview "view and save original" request, resolved when the
/// first viewable member reaches a terminal state so the preview can render it
/// while the remaining members continue independently in the queue.
final class PreviewImportResult {
  const PreviewImportResult({
    required this.completed,
    required this.queued,
    required this.failed,
  });

  /// File id → local destination path for members that finished importing.
  final Map<String, String> completed;

  /// File ids whose transfers are still running in the queue.
  final List<String> queued;

  /// File id → human-readable error for members that failed or were cancelled.
  final Map<String, String> failed;

  static const empty = PreviewImportResult(
    completed: {},
    queued: [],
    failed: {},
  );

  String? pathFor(String fileId) => completed[fileId];
}
