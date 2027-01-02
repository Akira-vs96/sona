import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sona/core/audio/stream_diagnostics_log.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/l10n/app_localizations.dart';
import 'package:sona/core/update/app_updater.dart';
import 'package:sona/shared/widgets/eq_panel.dart';
import 'package:sona/shared/widgets/studio_badges.dart';
import 'package:sona/shared/widgets/track_context_menu.dart';
import 'package:sona/shared/widgets/update_banner.dart';

class DesktopSettingsScreen extends ConsumerStatefulWidget {
  const DesktopSettingsScreen({super.key});

  @override
  ConsumerState<DesktopSettingsScreen> createState() => _DesktopSettingsScreenState();
}

class _DesktopSettingsScreenState extends ConsumerState<DesktopSettingsScreen> {
  final _serverCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _serverCtrl.text = ref.read(sonaControllerProvider).sync.serverUrl;
  }

  IconData _platformIcon(String platform) {
    final lower = platform.toLowerCase();
    if (lower.contains('android')) return Icons.phone_android;
    if (lower.contains('ios')) return Icons.phone_iphone;
    if (lower.contains('windows') || lower.contains('linux') || lower.contains('mac')) {
      return Icons.computer;
    }
    return Icons.devices;
  }

  String _formatLastSeen(DateTime dt) {
    final diff = DateTime.now().difference(dt.toLocal());
    if (diff.inMinutes < 1) return 'только что';
    if (diff.inMinutes < 60) return '${diff.inMinutes} мин назад';
    if (diff.inHours < 24) return '${diff.inHours} ч назад';
    return '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    _serverCtrl.dispose();
    _emailCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(sonaControllerProvider);
    final controller = ref.read(sonaControllerProvider.notifier);
    final audio = ref.read(sonaServicesProvider).audio;
    final p = context.palette;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Настройки', style: Theme.of(context).textTheme.headlineMedium),
          const SizedBox(height: 18),
          LayoutBuilder(
            builder: (ctx, c) {
              final twoCol = c.maxWidth >= 780;
              final cardWidth = twoCol ? (c.maxWidth - 16) / 2 : c.maxWidth;
              return Wrap(
                spacing: 16,
                runSpacing: 16,
                children: [
                  // 1. Account & Sync
                  SizedBox(
                    width: cardWidth,
                    child: StudioCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Аккаунт и синхронизация', style: Theme.of(context).textTheme.titleMedium),
                          const SizedBox(height: 10),
                          if (state.sync.isAuthenticated) ...[
                            StatusDotBadge(
                              label: state.sync.isSyncing ? 'Синхронизация...' : 'Синхронизировано',
                              isActive: !state.offlineMode,
                            ),
                            const SizedBox(height: 8),
                            Text(state.sync.email ?? '', style: TextStyle(fontSize: 13, color: p.textPrimary)),
                            const SizedBox(height: 10),
                            CloudQuotaBar(
                              quota: state.cloudQuota,
                              onRefresh: controller.refreshCloudQuota,
                              maxWidth: double.infinity,
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                OutlinedButton.icon(
                                  onPressed: () => showReclaimCloudDialog(context, ref),
                                  icon: const Icon(Icons.cleaning_services_outlined, size: 15),
                                  label: const Text('Освободить облако', style: TextStyle(fontSize: 12)),
                                ),
                              ],
                            ),
                            SwitchListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: const Text(
                                'Авто-очистка облака после скачивания',
                                style: TextStyle(fontSize: 12),
                              ),
                              subtitle: Text(
                                'Удалять копию из R2 после оффлайн-скачивания на это устройство (локальный файл и обложка сохраняются)',
                                style: TextStyle(fontSize: 10, color: p.textSecondary),
                              ),
                              value: state.autoCleanupCloudAfterDownload,
                              onChanged: controller.setAutoCleanupCloudAfterDownload,
                            ),
                            const SizedBox(height: 12),
                            if (state.sync.devices.isEmpty)
                              Text(
                                'Список устройств обновится после синхронизации.',
                                style: TextStyle(fontSize: 11, color: p.textSecondary),
                              )
                            else
                              Column(
                                children: state.sync.devices.map((d) {
                                  final isCurrent = d.id == state.sync.currentDeviceId;
                                  return Container(
                                    margin: const EdgeInsets.only(bottom: 6),
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                                    decoration: BoxDecoration(
                                      color: p.bg,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: isCurrent ? p.accent.withAlpha(120) : p.border,
                                        width: 1,
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(_platformIcon(d.platform), size: 16, color: isCurrent ? p.accent : p.textSecondary),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  Flexible(
                                                    child: Text(
                                                      d.deviceName,
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: p.textPrimary),
                                                    ),
                                                  ),
                                                  if (isCurrent) ...[
                                                    const SizedBox(width: 6),
                                                    const FormatBadge(label: 'Это устройство'),
                                                  ],
                                                ],
                                              ),
                                              Text(
                                                '${d.platform} • ${_formatLastSeen(d.lastSeenAt)}',
                                                style: TextStyle(fontSize: 10, color: p.textSecondary),
                                              ),
                                            ],
                                          ),
                                        ),
                                        if (!isCurrent)
                                          IconButton(
                                            tooltip: 'Отозвать устройство',
                                            icon: Icon(Icons.close, size: 15, color: p.danger),
                                            visualDensity: VisualDensity.compact,
                                            onPressed: () => controller.revokeDevice(d.id),
                                          ),
                                      ],
                                    ),
                                  );
                                }).toList(),
                              ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                FilledButton(
                                  style: FilledButton.styleFrom(backgroundColor: p.accent),
                                  onPressed: controller.syncNow,
                                  child: const Text('Синхронизировать сейчас'),
                                ),
                                const SizedBox(width: 8),
                                TextButton(onPressed: controller.logout, child: const Text('Выйти')),
                              ],
                            ),
                          ] else ...[
                            TextField(
                              controller: _serverCtrl,
                              decoration: const InputDecoration(labelText: 'Сервер (Render / self-hosted)'),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: _emailCtrl,
                              decoration: const InputDecoration(labelText: 'Email'),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: _passCtrl,
                              obscureText: true,
                              decoration: const InputDecoration(labelText: 'Пароль'),
                            ),
                            if (state.sync.error != null) ...[
                              const SizedBox(height: 6),
                              Text(state.sync.error!, style: TextStyle(fontSize: 11, color: p.danger)),
                            ],
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                FilledButton(
                                  style: FilledButton.styleFrom(backgroundColor: p.accent),
                                  onPressed: () => controller.login(
                                    serverUrl: _serverCtrl.text,
                                    email: _emailCtrl.text,
                                    password: _passCtrl.text,
                                  ),
                                  child: const Text('Войти'),
                                ),
                                const SizedBox(width: 8),
                                OutlinedButton(
                                  onPressed: () => controller.login(
                                    serverUrl: _serverCtrl.text,
                                    email: _emailCtrl.text,
                                    password: _passCtrl.text,
                                    register: true,
                                  ),
                                  child: const Text('Регистрация'),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  // 2. Audio Engine (libmpv)
                  SizedBox(
                    width: cardWidth,
                    child: StudioCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Аудиодвижок (libmpv)', style: Theme.of(context).textTheme.titleMedium),
                          const SizedBox(height: 10),
                          ValueListenableBuilder<List<String>>(
                            valueListenable: audio.audioDevices,
                            builder: (_, devices, _) => ValueListenableBuilder<String>(
                              valueListenable: audio.selectedDevice,
                              builder: (_, sel, _) {
                                final opts = devices.isNotEmpty ? devices : const ['Auto (Default)'];
                                return DropdownButtonFormField<String>(
                                  initialValue: opts.contains(sel) ? sel : opts.first,
                                  decoration: const InputDecoration(labelText: 'Устройство вывода'),
                                  items: opts
                                      .map((d) => DropdownMenuItem(value: d, child: Text(d, overflow: TextOverflow.ellipsis)))
                                      .toList(),
                                  onChanged: (v) {
                                    if (v != null) audio.setAudioDevice(v);
                                  },
                                );
                              },
                            ),
                          ),
                          const SizedBox(height: 10),
                          ValueListenableBuilder<bool>(
                            valueListenable: audio.gaplessEnabled,
                            builder: (_, g, _) => SwitchListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: const Text('Gapless воспроизведение', style: TextStyle(fontSize: 13)),
                              value: g,
                              onChanged: audio.setGapless,
                            ),
                          ),
                          ValueListenableBuilder<double>(
                            valueListenable: audio.crossfadeSeconds,
                            builder: (_, cf, _) => Row(
                              children: [
                                Text('Плавный переход (Fade): ${cf.toStringAsFixed(1)} сек',
                                    style: TextStyle(fontSize: 12, color: p.textSecondary)),
                                Expanded(
                                  child: Slider(
                                    min: 0,
                                    max: 4,
                                    divisions: 8,
                                    value: cf.clamp(0.0, 4.0),
                                    onChanged: audio.setCrossfade,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          ValueListenableBuilder<StreamingQuality>(
                            valueListenable: audio.streamingQuality,
                            builder: (_, q, _) => Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Качество стриминга', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                                const SizedBox(height: 6),
                                Row(
                                  children: [
                                    for (final (val, label) in const [
                                      (StreamingQuality.flac, 'Макс. качество'),
                                      (StreamingQuality.kbps320, 'Высокое (320k)'),
                                      (StreamingQuality.kbps192, 'Стандарт (192k)'),
                                    ])
                                      Expanded(
                                        child: Padding(
                                          padding: EdgeInsets.only(right: val == StreamingQuality.kbps192 ? 0 : 6),
                                          child: InkWell(
                                            onTap: () => audio.setStreamingQuality(val),
                                            borderRadius: BorderRadius.circular(6),
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
                                              alignment: Alignment.center,
                                              decoration: BoxDecoration(
                                                color: q == val ? p.surfaceHover : p.bg,
                                                borderRadius: BorderRadius.circular(6),
                                                border: Border.all(color: q == val ? p.accent : p.border, width: 1),
                                              ),
                                              child: Text(
                                                label,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: q == val ? FontWeight.w600 : FontWeight.w400,
                                                  color: q == val ? p.textPrimary : p.textSecondary,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 6),
                          SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Сворачивать в трей при закрытии', style: TextStyle(fontSize: 13)),
                            value: state.minimizeToTray,
                            onChanged: controller.setMinimizeToTray,
                          ),
                        ],
                      ),
                    ),
                  ),
                  // 3. 10-band EQ
                  SizedBox(
                    width: cardWidth,
                    child: StudioCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('10-полосный эквалайзер', style: Theme.of(context).textTheme.titleMedium),
                          const SizedBox(height: 12),
                          EqualizerPanel(engine: audio),
                        ],
                      ),
                    ),
                  ),
                  // 4. Storage & Theme
                  SizedBox(
                    width: cardWidth,
                    child: StudioCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Хранилище и интерфейс', style: Theme.of(context).textTheme.titleMedium),
                          const SizedBox(height: 10),
                          SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Автокэш прослушанных', style: TextStyle(fontSize: 13)),
                            value: state.autoCachePlayed,
                            onChanged: controller.setAutoCache,
                          ),
                          Text('Путь к кэшу: ${state.cachePath.isEmpty ? 'Локальная директория' : state.cachePath}',
                              style: TextStyle(fontSize: 11, color: p.textSecondary)),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Text('Лимит кэша: ${state.cacheLimitGb.toStringAsFixed(1)} ГБ', style: const TextStyle(fontSize: 12)),
                              Expanded(
                                child: Slider(
                                  min: 0.5,
                                  max: 32.0,
                                  value: state.cacheLimitGb.clamp(0.5, 32.0),
                                  onChanged: controller.setCacheLimitGb,
                                ),
                              ),
                            ],
                          ),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              OutlinedButton.icon(
                                onPressed: controller.clearCache,
                                icon: Icon(Icons.delete_sweep_outlined, size: 16, color: p.danger),
                                label: Text('Очистить кэш (${state.cacheUsedGb.toStringAsFixed(2)} ГБ)'),
                              ),
                              OutlinedButton.icon(
                                onPressed: () => showClearHistoryDialog(context, ref),
                                icon: Icon(Icons.history_toggle_off, size: 16, color: p.textSecondary),
                                label: const Text('Очистить историю прослушивания'),
                              ),
                              OutlinedButton.icon(
                                onPressed: controller.cleanBrokenEntries,
                                icon: Icon(Icons.cleaning_services_outlined, size: 16, color: p.textSecondary),
                                label: const Text('Очистить битые записи'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          Text('Тема оформления', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              for (final (mode, label) in const [
                                (SonaThemeMode.dark, 'Тёмная'),
                                (SonaThemeMode.light, 'Светлая'),
                                (SonaThemeMode.system, 'Системная'),
                              ])
                                Expanded(
                                  child: Padding(
                                    padding: EdgeInsets.only(right: mode == SonaThemeMode.system ? 0 : 6),
                                    child: InkWell(
                                      onTap: () => controller.setThemeMode(mode),
                                      borderRadius: BorderRadius.circular(6),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(vertical: 8),
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: state.themeMode == mode ? p.surfaceHover : p.bg,
                                          borderRadius: BorderRadius.circular(6),
                                          border: Border.all(
                                            color: state.themeMode == mode ? p.accent : p.border,
                                            width: 1,
                                          ),
                                        ),
                                        child: Text(
                                          label,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: state.themeMode == mode ? FontWeight.w600 : FontWeight.w400,
                                            color: state.themeMode == mode ? p.textPrimary : p.textSecondary,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            AppLocalizations.of(context)?.settingsLanguage ?? 'Язык интерфейса',
                            style: TextStyle(fontSize: 12, color: p.textSecondary),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              for (final (code, label) in [
                                ('system', AppLocalizations.of(context)?.langSystem ?? 'Системный'),
                                ('ru', 'Русский'),
                                ('en', 'English'),
                              ])
                                Expanded(
                                  child: Padding(
                                    padding: EdgeInsets.only(right: code == 'en' ? 0 : 6),
                                    child: InkWell(
                                      onTap: () => controller.setLocaleCode(code),
                                      borderRadius: BorderRadius.circular(6),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(vertical: 8),
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: state.localeCode == code ? p.surfaceHover : p.bg,
                                          borderRadius: BorderRadius.circular(6),
                                          border: Border.all(
                                            color: state.localeCode == code ? p.accent : p.border,
                                            width: 1,
                                          ),
                                        ),
                                        child: Text(
                                          label,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: state.localeCode == code ? FontWeight.w600 : FontWeight.w400,
                                            color: state.localeCode == code ? p.textPrimary : p.textSecondary,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 16),
          StudioCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.system_update_outlined, size: 18, color: p.accent),
                    const SizedBox(width: 8),
                    const Text('О приложении и обновления', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                    const Spacer(),
                    Text('v$kSonaAppVersion', style: TextStyle(fontSize: 12, color: p.textSecondary)),
                  ],
                ),
                if (state.updateError != null) ...[
                  const SizedBox(height: 8),
                  Text(state.updateError!, style: TextStyle(fontSize: 12, color: p.danger)),
                ],
                if (state.availableUpdate != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Доступна новая версия: ${state.availableUpdate!.tagName}',
                    style: TextStyle(fontSize: 12, color: p.statusGreen, fontWeight: FontWeight.w500),
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: p.accent),
                      onPressed: state.isCheckingUpdate
                          ? null
                          : () => controller.checkForUpdates(manual: true),
                      icon: const Icon(Icons.refresh, size: 16),
                      label: Text(state.isCheckingUpdate ? 'Проверка…' : 'Проверить обновления'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () {
                        final report = StreamDiagnosticsLog.instance
                            .formatReport(appVersion: kSonaAppVersion);
                        final count = StreamDiagnosticsLog.instance.entries.length;
                        Clipboard.setData(ClipboardData(text: report));
                        controller.showToast(
                          'Лог потоков скопирован ($count записей)',
                          isSuccess: true,
                        );
                      },
                      icon: const Icon(Icons.bug_report_outlined, size: 16),
                      label: const Text('Скопировать лог потоков'),
                    ),
                    if (state.availableUpdate != null)
                      OutlinedButton.icon(
                        onPressed: () => showUpdateDialog(context, ref, state.availableUpdate!),
                        icon: const Icon(Icons.download_outlined, size: 16),
                        label: Text('Установить ${state.availableUpdate!.tagName}'),
                      ),
                    OutlinedButton.icon(
                      onPressed: () => ref.read(sonaServicesProvider).updater.openUrlInBrowser(
                            state.availableUpdate?.releaseUrl ?? kSonaLatestReleaseUrl,
                          ),
                      icon: const Icon(Icons.open_in_new, size: 16),
                      label: const Text('Открыть в браузере'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
