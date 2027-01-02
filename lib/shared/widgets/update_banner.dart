import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/core/update/app_updater.dart';

/// Compact tonal Material 3 banner shown when a newer GitHub Release is available.
class UpdateBanner extends ConsumerWidget {
  const UpdateBanner({super.key, this.margin = const EdgeInsets.fromLTRB(16, 10, 16, 0)});

  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (update, dismissed) = ref.watch(
      sonaControllerProvider.select((s) => (s.availableUpdate, s.updateBannerDismissed)),
    );
    if (update == null || dismissed) return const SizedBox.shrink();

    final p = context.palette;
    return Padding(
      padding: margin,
      child: Material(
        color: p.accent.withAlpha(22),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: p.accent.withAlpha(80), width: 1),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(
            children: [
              Icon(Icons.system_update_outlined, size: 18, color: p.accent),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Доступна Sona ${update.tagName}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: p.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: p.accent,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => showUpdateDialog(context, ref, update),
                child: const Text('Обновить', style: TextStyle(fontSize: 12)),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Скрыть',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.close, size: 16, color: p.textSecondary),
                onPressed: () => ref.read(sonaControllerProvider.notifier).dismissUpdateBanner(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> showUpdateDialog(
  BuildContext context,
  WidgetRef ref,
  AppUpdateInfo info,
) async {
  final services = ref.read(sonaServicesProvider);
  final updater = services.updater;
  final isIos = Platform.isIOS;

  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) {
      var downloading = false;
      var progress = 0.0;
      var statusText = '';
      String? errorText;

      return StatefulBuilder(
        builder: (ctx, setState) {
          final p = ctx.palette;
          Future<void> startInstall() async {
            setState(() {
              downloading = true;
              progress = 0.0;
              errorText = null;
              statusText = isIos ? 'Открытие релиза…' : 'Скачивание ${info.assetName ?? ''}…';
            });
            try {
              final msg = await updater.downloadAndInstall(
                info,
                onProgress: (ratio, received, total) {
                  if (!ctx.mounted) return;
                  final mb = (received / (1024 * 1024)).toStringAsFixed(1);
                  final totMb = total > 0 ? ' / ${(total / (1024 * 1024)).toStringAsFixed(1)} МБ' : ' МБ';
                  setState(() {
                    progress = ratio;
                    statusText = 'Скачано $mb$totMb';
                  });
                },
                onBeforeExit: () => services.dispose(),
              );
              if (!ctx.mounted) return;
              setState(() {
                downloading = false;
                statusText = msg ?? 'Обновление готово к установке.';
              });
            } catch (e) {
              if (!ctx.mounted) return;
              setState(() {
                downloading = false;
                errorText = e.toString().replaceFirst('Exception: ', '');
                statusText = '';
              });
            }
          }

          return AlertDialog(
            title: Text('Обновление Sona ${info.tagName}', style: const TextStyle(fontSize: 16)),
            content: SizedBox(
              width: 390,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Текущая версия: ${info.currentVersion} → Новая: ${info.latestVersion}',
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                  if (info.assetName != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Файл: ${info.assetName}',
                      style: TextStyle(fontSize: 12, color: p.textPrimary),
                    ),
                  ],
                  if (info.releaseNotes.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 150),
                      child: SingleChildScrollView(
                        child: Text(
                          info.releaseNotes,
                          style: TextStyle(fontSize: 12, color: p.textSecondary, height: 1.4),
                        ),
                      ),
                    ),
                  ],
                  if (downloading) ...[
                    const SizedBox(height: 14),
                    LinearProgressIndicator(
                      value: progress > 0 ? progress : null,
                      color: p.accent,
                      backgroundColor: p.surfaceHover,
                    ),
                    const SizedBox(height: 6),
                    Text(statusText, style: TextStyle(fontSize: 11, color: p.textSecondary)),
                  ] else if (statusText.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(statusText, style: TextStyle(fontSize: 12, color: p.statusGreen)),
                  ],
                  if (errorText != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: p.danger.withAlpha(24),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: p.danger.withAlpha(90), width: 1),
                      ),
                      child: Text(
                        errorText!,
                        style: TextStyle(fontSize: 12, color: p.danger),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => updater.openUrlInBrowser(info.releaseUrl),
                child: const Text('Скачать в браузере'),
              ),
              TextButton(
                onPressed: downloading ? null : () => Navigator.pop(ctx),
                child: const Text('Закрыть'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: p.accent),
                onPressed: downloading ? null : startInstall,
                child: Text(isIos ? 'Открыть релиз' : (errorText != null ? 'Повторить' : 'Установить')),
              ),
            ],
          );
        },
      );
    },
  );
}
