part of 'mobile_screens.dart';

class MobileSettingsScreen extends ConsumerStatefulWidget {
  const MobileSettingsScreen({super.key});

  @override
  ConsumerState<MobileSettingsScreen> createState() => _MobileSettingsScreenState();
}

class _MobileSettingsScreenState extends ConsumerState<MobileSettingsScreen> {
  final _serverCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _serverCtrl.text = ref.read(sonaControllerProvider).sync.serverUrl;
  }

  @override
  void dispose() {
    _serverCtrl.dispose();
    _emailCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  IconData _platformIcon(String platform) {
    final lower = platform.toLowerCase();
    if (lower.contains('android')) return Icons.phone_android;
    if (lower.contains('ios')) return Icons.phone_iphone;
    return Icons.computer;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(sonaControllerProvider);
    final controller = ref.read(sonaControllerProvider.notifier);
    final audio = ref.read(sonaServicesProvider).audio;
    final p = context.palette;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        StudioCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Аккаунт и синхронизация', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              if (state.sync.isAuthenticated) ...[
                StatusDotBadge(
                  label: state.sync.isSyncing ? 'Синхронизация...' : 'Синхронизировано',
                  isActive: !state.offlineMode,
                ),
                const SizedBox(height: 6),
                Text(state.sync.email ?? '', style: TextStyle(fontSize: 13, color: p.textPrimary)),
                const SizedBox(height: 10),
                CloudQuotaBar(
                  quota: state.cloudQuota,
                  onRefresh: controller.refreshCloudQuota,
                  maxWidth: double.infinity,
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => showReclaimCloudDialog(context, ref),
                  icon: const Icon(Icons.cleaning_services_outlined, size: 15),
                  label: const Text('Освободить облако', style: TextStyle(fontSize: 12)),
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Авто-очистка облака после скачивания',
                    style: TextStyle(fontSize: 12),
                  ),
                  subtitle: Text(
                    'Удалять копию из R2 после оффлайн-скачивания на телефон (файл и обложка сохраняются)',
                    style: TextStyle(fontSize: 10, color: p.textSecondary),
                  ),
                  value: state.autoCleanupCloudAfterDownload,
                  onChanged: controller.setAutoCleanupCloudAfterDownload,
                ),
                const SizedBox(height: 10),
                if (state.sync.devices.isNotEmpty) ...[
                  ...state.sync.devices.map((d) {
                    final isCurrent = d.id == state.sync.currentDeviceId;
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(_platformIcon(d.platform), size: 18, color: isCurrent ? p.accent : p.textSecondary),
                      title: Text(d.deviceName, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                      subtitle: Text(isCurrent ? '${d.platform} • Это устройство' : d.platform,
                          style: TextStyle(fontSize: 10, color: p.textSecondary)),
                      trailing: isCurrent
                          ? null
                          : IconButton(
                              icon: Icon(Icons.close, size: 16, color: p.danger),
                              onPressed: () => controller.revokeDevice(d.id),
                            ),
                    );
                  }),
                  const SizedBox(height: 8),
                ],
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(backgroundColor: p.accent),
                        onPressed: state.sync.isSyncing ? null : controller.syncNow,
                        child: const Text('Синхронизировать сейчас'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(onPressed: controller.logout, child: const Text('Выйти')),
                  ],
                ),
              ] else ...[
                TextField(
                  controller: _serverCtrl,
                  decoration: const InputDecoration(labelText: 'URL сервера'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _emailCtrl,
                  keyboardType: TextInputType.emailAddress,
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
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(backgroundColor: p.accent),
                        onPressed: () => controller.login(
                          serverUrl: _serverCtrl.text,
                          email: _emailCtrl.text,
                          password: _passCtrl.text,
                        ),
                        child: const Text('Войти'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => controller.login(
                          serverUrl: _serverCtrl.text,
                          email: _emailCtrl.text,
                          password: _passCtrl.text,
                          register: true,
                        ),
                        child: const Text('Регистрация'),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        StudioCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Эквалайзер (5 полос)', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              EqualizerPanel(engine: audio, compactFiveBand: true),
            ],
          ),
        ),
        const SizedBox(height: 12),
        StudioCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Аудиодвижок', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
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
                          (StreamingQuality.flac, 'Макс.'),
                          (StreamingQuality.kbps320, '320k'),
                          (StreamingQuality.kbps192, '192k'),
                        ])
                          Expanded(
                            child: Padding(
                              padding: EdgeInsets.only(right: val == StreamingQuality.kbps192 ? 0 : 6),
                              child: InkWell(
                                onTap: () => audio.setStreamingQuality(val),
                                borderRadius: BorderRadius.circular(6),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(vertical: 8),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: q == val ? p.surfaceHover : p.bg,
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: q == val ? p.accent : p.border, width: 1),
                                  ),
                                  child: Text(
                                    label,
                                    style: TextStyle(
                                      fontSize: 12,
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
              const SizedBox(height: 8),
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
              ValueListenableBuilder<bool>(
                valueListenable: audio.replayGainEnabled,
                builder: (_, rg, _) => SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('ReplayGain', style: TextStyle(fontSize: 13)),
                  value: rg,
                  onChanged: audio.setReplayGain,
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
            ],
          ),
        ),
        const SizedBox(height: 12),
        StudioCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Оффлайн-кэш', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Text('${state.cacheUsedGb.toStringAsFixed(2)} / ${state.cacheLimitGb.toStringAsFixed(1)} ГБ'),
              const SizedBox(height: 6),
              LinearProgressIndicator(
                value: state.cacheLimitGb <= 0
                    ? 0.0
                    : (state.cacheUsedGb / state.cacheLimitGb).clamp(0.0, 1.0),
                backgroundColor: p.border,
                color: p.accent,
                minHeight: 3,
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Автокэш прослушанных', style: TextStyle(fontSize: 13)),
                value: state.autoCachePlayed,
                onChanged: controller.setAutoCache,
              ),
              Row(
                children: [
                  Text('Лимит: ${state.cacheLimitGb.toStringAsFixed(1)} ГБ',
                      style: TextStyle(fontSize: 12, color: p.textSecondary)),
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
                    label: const Text('Очистить кэш'),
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
            ],
          ),
        ),
        const SizedBox(height: 12),
        StudioCard(
          child: Row(
            children: [
              Icon(Icons.bedtime_outlined, size: 19, color: p.textSecondary),
              const SizedBox(width: 10),
              Expanded(
                child: ValueListenableBuilder(
                  valueListenable: audio.sleepTimer,
                  builder: (_, timer, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Таймер сна', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                      Text(
                        timer.isActive ? 'Выключить через ${timer.label}' : 'Выключен',
                        style: TextStyle(fontSize: 11, color: p.textSecondary),
                      ),
                    ],
                  ),
                ),
              ),
              ValueListenableBuilder(
                valueListenable: audio.sleepTimer,
                builder: (_, timer, _) => Switch(
                  value: timer.isActive,
                  onChanged: (on) => audio.setSleepTimer(on ? const Duration(minutes: 30) : null),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        StudioCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Тема оформления', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              Row(
                children: [
                  for (final (mode, label) in const [
                    (SonaThemeMode.dark, 'Тёмная'),
                    (SonaThemeMode.light, 'Светлая'),
                    (SonaThemeMode.system, 'Система'),
                  ])
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(right: mode == SonaThemeMode.system ? 0 : 6),
                        child: InkWell(
                          onTap: () => controller.setThemeMode(mode),
                          borderRadius: BorderRadius.circular(18),
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: state.themeMode == mode ? p.accent : p.surfaceHover,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Text(
                              label,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: state.themeMode == mode ? Colors.white : p.textSecondary,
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
                          borderRadius: BorderRadius.circular(18),
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: state.localeCode == code ? p.accent : p.surfaceHover,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Text(
                              label,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: state.localeCode == code ? Colors.white : p.textSecondary,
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
        const SizedBox(height: 12),
        StudioCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.system_update_outlined, size: 18, color: p.accent),
                  const SizedBox(width: 8),
                  const Text('О приложении и обновления', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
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
                  'Доступна Sona ${state.availableUpdate!.tagName}',
                  style: TextStyle(fontSize: 12, color: p.statusGreen, fontWeight: FontWeight.w500),
                ),
              ],
              const SizedBox(height: 10),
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
                      label: Text('Обновить ${state.availableUpdate!.tagName}'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () => ref.read(sonaServicesProvider).updater.openUrlInBrowser(
                          state.availableUpdate?.releaseUrl ?? kSonaLatestReleaseUrl,
                        ),
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: const Text('В браузере'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
