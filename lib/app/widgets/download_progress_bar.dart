import 'package:material_ui/material_ui.dart';
import 'package:mneme/l10n/l10n.dart';

const int _bytesPerMb = 1024 * 1024;

/// Formats [bytes] as a consistent megabyte string across the app:
/// - `< 10 MB`: one decimal place (e.g. `1.2`)
/// - `>= 10 MB`: rounded integer (e.g. `73`)
/// - `<= 0`: `'0'`
String formatDownloadSizeMb(int bytes) {
  if (bytes <= 0) return '0';
  final mb = bytes / _bytesPerMb;
  if (mb < 10) {
    final fixed = mb.toStringAsFixed(1);
    return fixed == '0.0' ? '0.1' : fixed;
  }
  return mb.round().toString();
}

/// Returns integer megabytes rounded (minimum 1 when [bytes] > 0) for
/// compact integer-parameter localized strings like `(~{mb} MB)`.
int roundedDownloadMb(int bytes) {
  if (bytes <= 0) return 0;
  return (bytes / _bytesPerMb).round().clamp(1, 1 << 30);
}

/// Formats `[receivedBytes]` / `[totalBytes]` using integer MB values clamped
/// so received never exceeds total.
({int received, int total}) formatDownloadProgressMb(
  int receivedBytes,
  int totalBytes,
) {
  if (totalBytes <= 0) return (received: 0, total: 0);
  final total = (totalBytes / _bytesPerMb).ceil().clamp(1, 1 << 30);
  final received = (receivedBytes / _bytesPerMb).round().clamp(0, total);
  return (received: received, total: total);
}

/// Unified Material 3 download progress indicator used across onboarding,
/// settings, search index prompts, downloads sheet, voice dock, recitation,
/// reader, and author offline downloads.
class DownloadProgressBar extends StatelessWidget {
  const DownloadProgressBar({
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.progress,
    this.label,
    this.detailText,
    this.onCancel,
    this.cancelKey,
    this.centered = false,
    this.compact = false,
    this.isQueued = false,
    this.isExtracting = false,
    this.isPreparing = false,
    this.color,
    super.key,
  });

  /// Bytes downloaded so far when displaying byte-based progress.
  final int receivedBytes;

  /// Total expected bytes when displaying byte-based progress.
  final int totalBytes;

  /// Optional explicit normalized progress (`0.0..1.0`). When omitted,
  /// progress is derived from [receivedBytes] / [totalBytes].
  final double? progress;

  /// Optional status label shown above the bar (or below when no detail text
  /// is available in compact inline mode).
  final String? label;

  /// Optional formatted detail override (e.g. `"3 of 12 poems"`).
  final String? detailText;

  /// Optional cancel callback rendering a compact Cancel button.
  final VoidCallback? onCancel;

  /// Optional key assigned to the Cancel button.
  final Key? cancelKey;

  /// Whether to render the centered onboarding layout instead of the compact
  /// inline row layout.
  final bool centered;

  /// Uses tighter vertical spacing and smaller indicator height for dense
  /// surfaces such as `VoiceDockPanel` or `ReaderPage`.
  final bool compact;

  /// Whether the download is waiting in the queue rather than transferring.
  final bool isQueued;

  /// Whether the verified archive is being decompressed (shows % without MB).
  final bool isExtracting;

  /// Whether the extracted database is being finalized (indeterminate bar).
  final bool isPreparing;

  /// Optional progress bar color override.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final double? fraction;
    final String? bytesText;
    final String? percentText;
    if (isPreparing) {
      fraction = null;
      bytesText = detailText ?? l10n.preparingDatabase;
      percentText = null;
    } else if (isExtracting) {
      fraction = progress != null
          ? progress!.clamp(0.0, 1.0)
          : (totalBytes > 0
                ? (receivedBytes / totalBytes).clamp(0.0, 1.0)
                : null);
      bytesText = detailText ?? l10n.extractingArchive;
      percentText = fraction != null ? '${(fraction * 100).round()}%' : null;
    } else {
      fraction = isQueued
          ? 0.0
          : (progress != null
                ? progress!.clamp(0.0, 1.0)
                : (totalBytes > 0 && receivedBytes > 0
                      ? (receivedBytes / totalBytes).clamp(0.0, 1.0)
                      : null));
      final mbPair = (!isQueued && totalBytes > 0 && receivedBytes > 0)
          ? formatDownloadProgressMb(receivedBytes, totalBytes)
          : null;
      bytesText =
          detailText ??
          (isQueued
              ? l10n.downloadsQueued
              : (mbPair != null
                    ? l10n.downloadProgress(mbPair.received, mbPair.total)
                    : null));
      percentText = (!isQueued && fraction != null)
          ? '${(fraction * 100).round()}%'
          : null;
    }
    final footerText = bytesText ?? label;
    final showTopLabel =
        label != null &&
        !isExtracting &&
        !isPreparing &&
        (centered || bytesText != null);
    final barHeight = compact ? 4.0 : 6.0;
    final topGap = centered ? 14.0 : (compact ? 4.0 : 6.0);
    final bottomGap = centered ? 12.0 : (compact ? 4.0 : 6.0);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: centered
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.stretch,
      children: [
        if (showTopLabel) ...[
          Text(
            label!,
            style: centered
                ? theme.textTheme.bodyLarge
                : theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
            textAlign: centered ? TextAlign.center : TextAlign.start,
          ),
          SizedBox(height: topGap),
        ],
        LinearProgressIndicator(
          value: fraction,
          minHeight: barHeight,
          borderRadius: BorderRadius.circular(4),
          color: color,
        ),
        if (footerText != null || percentText != null || onCancel != null) ...[
          SizedBox(height: bottomGap),
          if (centered) ...[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (footerText != null)
                  Flexible(
                    child: Text(
                      footerText,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                if (footerText != null && percentText != null)
                  const SizedBox(width: 8),
                if (percentText != null)
                  Text(
                    percentText,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
            if (onCancel != null) ...[
              const SizedBox(height: 16),
              TextButton(
                key: cancelKey,
                onPressed: onCancel,
                child: Text(l10n.cancel),
              ),
            ],
          ] else
            Row(
              children: [
                if (footerText != null)
                  Expanded(
                    child: Text(
                      footerText,
                      style: theme.textTheme.bodySmall,
                    ),
                  )
                else
                  const Spacer(),
                if (percentText != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    percentText,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
                if (onCancel != null) ...[
                  const SizedBox(width: 4),
                  TextButton(
                    key: cancelKey,
                    style: compact
                        ? TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 32),
                          )
                        : null,
                    onPressed: onCancel,
                    child: Text(l10n.cancel),
                  ),
                ],
              ],
            ),
        ],
      ],
    );
  }
}
