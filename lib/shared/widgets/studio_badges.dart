import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/core/utils/ru_plurals.dart';

class FormatBadge extends StatelessWidget {
  const FormatBadge({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: p.surfaceHover,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: p.border, width: 1),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: p.textSecondary,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}

class StatusDotBadge extends StatelessWidget {
  const StatusDotBadge({
    super.key,
    required this.label,
    this.isActive = true,
  });

  final String label;
  final bool isActive;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dotColor = isActive ? p.statusGreen : p.textSecondary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: isActive ? p.statusGreen : p.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}

class StudioCard extends StatelessWidget {
  const StudioCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.radius = 12,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Material(
      color: p.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(color: p.border, width: 1),
      ),
      child: Padding(
        padding: padding,
        child: child,
      ),
    );
  }
}

/// Compact Material 3 empty-state placeholder with optional CTA button.
class EmptyStateView extends StatelessWidget {
  const EmptyStateView({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return StudioCard(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: p.surfaceHover,
              borderRadius: BorderRadius.circular(10),
            ),
            alignment: Alignment.center,
            child: Icon(icon, size: 20, color: p.textSecondary),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.textPrimary),
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(width: 12),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: p.accent),
              onPressed: onAction,
              child: Text(actionLabel!, style: const TextStyle(fontSize: 12)),
            ),
          ],
        ],
      ),
    );
  }
}

class CloudSyncBadge extends StatelessWidget {
  const CloudSyncBadge({super.key, this.size = 14});

  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Tooltip(
      message: 'В облаке (R2)',
      child: Icon(
        Icons.cloud_done_outlined,
        size: size,
        color: p.statusGreen,
      ),
    );
  }
}

class CloudQuotaBar extends StatelessWidget {
  const CloudQuotaBar({
    super.key,
    required this.quota,
    this.onRefresh,
    this.maxWidth = 220,
    this.compact = false,
  });

  final CloudQuotaInfo? quota;
  final VoidCallback? onRefresh;
  final double maxWidth;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final q = quota;
    final usedGb = (q?.usedGb ?? 0.0).toStringAsFixed(2);
    final limitGb = (q?.limitGb ?? 5.5).toStringAsFixed(1);
    final countLabel = q != null ? ' • ${formatTrackCountRu(q.trackCount)}' : '';
    final label = compact
        ? (q != null ? 'R2: $usedGb / $limitGb ГБ' : 'R2: загрузка...')
        : (q != null
            ? 'Облако (R2): $usedGb / $limitGb ГБ$countLabel'
            : 'Облако (R2): загрузка квоты...');
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.cloud_outlined, size: 14, color: p.textSecondary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: p.textPrimary),
                ),
              ),
              if (onRefresh != null)
                InkWell(
                  onTap: onRefresh,
                  borderRadius: BorderRadius.circular(4),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Icon(Icons.refresh, size: 13, color: p.textSecondary),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 5),
          LinearProgressIndicator(
            value: q?.ratio ?? 0.0,
            backgroundColor: p.border,
            color: (q?.ratio ?? 0.0) >= 0.9 ? p.danger : p.accent,
            minHeight: 3,
          ),
        ],
      ),
    );
  }
}

/// Shows a confirmation dialog listing cloud tracks that already exist locally
/// or offline on this device, and removes only their R2 copies when confirmed.
Future<void> showReclaimCloudDialog(BuildContext context, WidgetRef ref) async {
  final controller = ref.read(sonaControllerProvider.notifier);
  final reclaimable = await controller.getReclaimableCloudTracks();
  if (!context.mounted) return;
  if (reclaimable.isEmpty) {
    controller.showToast('Нет облачных треков, которые уже сохранены на этом устройстве');
    return;
  }
  final totalBytes = reclaimable.fold<int>(
    0,
    (sum, t) => sum + (t.cloudSizeBytes > 0 ? t.cloudSizeBytes : t.fileSizeBytes),
  );
  final sizeLabel = totalBytes >= 1000 * 1000 * 1000
      ? '${(totalBytes / 1e9).toStringAsFixed(2)} ГБ'
      : '${(totalBytes / 1e6).toStringAsFixed(1)} МБ';

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Освободить облако R2'),
      content: Text(
        'Найдено ${formatTrackCountRu(reclaimable.length)} (~$sizeLabel), которые уже есть локально или скачаны на этом устройстве.\n\n'
        'Файлы и обложки на дисках устройств НЕ будут удалены — освободится только место в облаке R2.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Освободить'),
        ),
      ],
    ),
  );
  if (confirmed == true) {
    await controller.reclaimCloudSpace(reclaimable);
  }
}
