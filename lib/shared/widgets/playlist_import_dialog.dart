import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:sona/core/import/playlist_import_service.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/features/mobile/mobile_screens.dart';
import 'package:sona/shared/widgets/studio_badges.dart';

/// Opens the playlist import modal as a studio Dialog on Desktop or full-screen route on Mobile.
Future<void> showPlaylistImportModal(BuildContext context, WidgetRef ref) async {
  final isMobile = MediaQuery.of(context).size.width < 700;
  if (isMobile) {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => const Scaffold(
          body: SafeArea(child: _PlaylistImportView(isFullScreen: true)),
        ),
      ),
    );
    return;
  }

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => const Dialog(
      child: SizedBox(
        width: 620,
        height: 660,
        child: _PlaylistImportView(isFullScreen: false),
      ),
    ),
  );
}

class _PlaylistImportView extends ConsumerStatefulWidget {
  const _PlaylistImportView({required this.isFullScreen});

  final bool isFullScreen;

  @override
  ConsumerState<_PlaylistImportView> createState() => _PlaylistImportViewState();
}

class _PlaylistImportViewState extends ConsumerState<_PlaylistImportView>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);
  final TextEditingController _urlCtrl = TextEditingController();
  final TextEditingController _textCtrl = TextEditingController();
  final TextEditingController _nameCtrl = TextEditingController();

  String? _selectedFilePath;
  String? _selectedFileName;
  String? _existingPlaylistId; // null => create new playlist
  bool _downloadOffline = false;

  bool _isRunning = false;
  ImportCancelToken? _cancelToken;
  ImportProgress _progress = const ImportProgress(
    processed: 0,
    total: 0,
    found: 0,
    notFound: 0,
  );
  ImportReport? _report;
  String? _savedPlaylistId;
  String? _error;

  @override
  void dispose() {
    _cancelToken?.cancel();
    _tabs.dispose();
    _urlCtrl.dispose();
    _textCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['m3u', 'm3u8', 'csv', 'json', 'txt'],
    );
    if (res == null || res.files.isEmpty) return;
    final file = res.files.first;
    final path = file.path;
    if (path == null || path.isEmpty) return;
    setState(() {
      _selectedFilePath = path;
      _selectedFileName = file.name;
      _error = null;
      if (_nameCtrl.text.trim().isEmpty) {
        _nameCtrl.text = p.basenameWithoutExtension(file.name);
      }
    });
  }

  Future<void> _startImport() async {
    final service = ref.read(sonaServicesProvider).importService;
    final controller = ref.read(sonaControllerProvider.notifier);
    final tabIdx = _tabs.index;

    setState(() {
      _error = null;
      _report = null;
      _savedPlaylistId = null;
    });

    if (tabIdx == 0 && _urlCtrl.text.trim().isEmpty) {
      setState(() => _error = 'Вставьте ссылку на плейлист YouTube, YT Music, Spotify или SoundCloud');
      return;
    }
    if (tabIdx == 1 && (_selectedFilePath == null || _selectedFilePath!.isEmpty)) {
      setState(() => _error = 'Выберите файл .m3u, .m3u8, .csv, .json или .txt');
      return;
    }
    if (tabIdx == 2 && _textCtrl.text.trim().isEmpty) {
      setState(() => _error = 'Вставьте хотя бы одну строку в формате «Исполнитель - Название»');
      return;
    }

    final token = ImportCancelToken();
    setState(() {
      _isRunning = true;
      _cancelToken = token;
      _progress = const ImportProgress(
        processed: 0,
        total: 0,
        found: 0,
        notFound: 0,
        statusText: 'Подготовка...',
      );
    });

    try {
      void onProg(ImportProgress prog) {
        if (!mounted) return;
        setState(() => _progress = prog);
      }

      final ImportReport report;
      if (tabIdx == 0) {
        report = await service.importFromUrl(
          _urlCtrl.text.trim(),
          cancelToken: token,
          onProgress: onProg,
        );
      } else if (tabIdx == 1) {
        report = await service.importFromFile(
          _selectedFilePath!,
          cancelToken: token,
          onProgress: onProg,
        );
      } else {
        final desired = _nameCtrl.text.trim();
        report = await service.importFromText(
          _textCtrl.text,
          suggestedTitle: desired.isEmpty ? 'Импортированный плейлист' : desired,
          cancelToken: token,
          onProgress: onProg,
        );
      }

      if (!mounted) return;

      if (_nameCtrl.text.trim().isEmpty && report.suggestedTitle.isNotEmpty) {
        _nameCtrl.text = report.suggestedTitle;
      }

      String? savedId;
      if (report.tracks.isNotEmpty) {
        savedId = await controller.commitImportedPlaylist(
          existingPlaylistId: _existingPlaylistId,
          newPlaylistName: _nameCtrl.text.trim().isNotEmpty
              ? _nameCtrl.text.trim()
              : report.suggestedTitle,
          tracks: report.tracks,
          downloadOffline: _downloadOffline,
        );
      }

      if (!mounted) return;
      setState(() {
        _isRunning = false;
        _report = report;
        _savedPlaylistId = savedId;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isRunning = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _cancelImport() {
    _cancelToken?.cancel();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final state = ref.watch(sonaControllerProvider);
    final controller = ref.read(sonaControllerProvider.notifier);

    return Material(
      color: p.shell,
      shape: widget.isFullScreen
          ? null
          : RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(color: p.border, width: 1),
            ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
            child: Row(
              children: [
                Icon(Icons.file_download_outlined, size: 19, color: p.accent),
                const SizedBox(width: 10),
                Text(
                  'Импорт плейлиста',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: p.textPrimary,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Закрыть',
                  icon: Icon(Icons.close, size: 19, color: p.textSecondary),
                  onPressed: () {
                    if (_isRunning) _cancelImport();
                    Navigator.of(context).pop();
                  },
                ),
              ],
            ),
          ),
          Divider(color: p.border, height: 1),

          if (_isRunning)
            Expanded(child: _buildProgressView(p))
          else if (_report != null)
            Expanded(child: _buildReportView(p, controller, _report!))
          else
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TabBar(
                    controller: _tabs,
                    indicatorColor: p.accent,
                    labelColor: p.textPrimary,
                    unselectedLabelColor: p.textSecondary,
                    dividerColor: p.border,
                    labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                    tabs: const [
                      Tab(text: 'По ссылке'),
                      Tab(text: 'Из файла'),
                      Tab(text: 'Списком текста'),
                    ],
                  ),
                  Expanded(
                    child: TabBarView(
                      controller: _tabs,
                      children: [
                        _buildUrlTab(p),
                        _buildFileTab(p),
                        _buildTextTab(p),
                      ],
                    ),
                  ),
                  Divider(color: p.border, height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_error != null) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            decoration: BoxDecoration(
                              color: p.surface,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: p.danger, width: 1),
                            ),
                            child: Text(
                              _error!,
                              style: TextStyle(fontSize: 12, color: p.danger),
                            ),
                          ),
                          const SizedBox(height: 10),
                        ],
                        DropdownButtonFormField<String?>(
                          value: _existingPlaylistId,
                          dropdownColor: p.surface,
                          decoration: const InputDecoration(
                            labelText: 'Куда импортировать',
                          ),
                          items: [
                            const DropdownMenuItem<String?>(
                              value: null,
                              child: Text('Создать новый плейлист'),
                            ),
                            ...state.playlists.map(
                              (pl) => DropdownMenuItem<String?>(
                                value: pl.id,
                                child: Text('${pl.name} (${pl.trackCount})'),
                              ),
                            ),
                          ],
                          onChanged: (v) => setState(() => _existingPlaylistId = v),
                        ),
                        if (_existingPlaylistId == null) ...[
                          const SizedBox(height: 10),
                          TextField(
                            controller: _nameCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Название нового плейлиста',
                              hintText: 'Автозаполняется из ссылки или имени файла',
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        CheckboxListTile(
                          value: _downloadOffline,
                          onChanged: (v) => setState(() => _downloadOffline = v ?? false),
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: const Text(
                            'Сразу скачать все треки в оффлайн',
                            style: TextStyle(fontSize: 13),
                          ),
                          subtitle: Text(
                            'Учитывается лимит кэша (${state.cacheLimitGb.toStringAsFixed(1)} ГБ)',
                            style: TextStyle(fontSize: 11, color: p.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(color: p.border, height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('Отмена'),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(backgroundColor: p.accent),
                          onPressed: _startImport,
                          icon: const Icon(Icons.download, size: 17),
                          label: const Text('Импортировать'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildUrlTab(SonaPalette p) {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Поддерживаемые сервисы',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.textSecondary),
          ),
          const SizedBox(height: 8),
          const Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              FormatBadge(label: 'YouTube'),
              FormatBadge(label: 'YouTube Music'),
              FormatBadge(label: 'Spotify'),
              FormatBadge(label: 'SoundCloud'),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _urlCtrl,
            autofocus: !widget.isFullScreen,
            decoration: const InputDecoration(
              labelText: 'Ссылка на плейлист или альбом',
              hintText: 'https://open.spotify.com/playlist/...',
              prefixIcon: Icon(Icons.link, size: 18),
            ),
            onSubmitted: (_) => _startImport(),
          ),
          const SizedBox(height: 12),
          Text(
            'API-ключи не требуются. Для Spotify треки автоматически сопоставляются через YouTube Music, YouTube и SoundCloud.',
            style: TextStyle(fontSize: 12, color: p.textSecondary, height: 1.4),
          ),
        ],
      ),
    );
  }

  Widget _buildFileTab(SonaPalette p) {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StudioCard(
            padding: const EdgeInsets.all(20),
            child: Column(
              children: [
                Icon(Icons.insert_drive_file_outlined, size: 34, color: p.accent),
                const SizedBox(height: 10),
                Text(
                  _selectedFileName ?? 'Выберите файл плейлиста',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '.m3u, .m3u8, .csv (Spotify/Exportify, VK, Яндекс), .json (бэкап Sona), .txt',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11, color: p.textSecondary),
                ),
                const SizedBox(height: 14),
                OutlinedButton.icon(
                  onPressed: _pickFile,
                  icon: const Icon(Icons.folder_open_outlined, size: 17),
                  label: Text(_selectedFileName == null ? 'Выбрать файл' : 'Заменить файл'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Существующие локальные файлы из .m3u/.m3u8 привязываются напрямую без сети; отсутствующие ищутся онлайн.',
            style: TextStyle(fontSize: 12, color: p.textSecondary, height: 1.4),
          ),
        ],
      ),
    );
  }

  Widget _buildTextTab(SonaPalette p) {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'По одному треку на строку (нумерация и пустые строки игнорируются):',
            style: TextStyle(fontSize: 12, color: p.textSecondary),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: TextField(
              controller: _textCtrl,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(
                hintText: '1. Кино - Группа крови\n2. Daft Punk — Veridis Quo\nKordhell - Murder In My Mind',
                alignLabelWithHint: true,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProgressView(SonaPalette p) {
    final prog = _progress;
    final label = prog.total > 0
        ? 'Импорт: ${prog.processed} / ${prog.total} • Найдено: ${prog.found} • Не найдено: ${prog.notFound}'
        : (prog.statusText.isNotEmpty ? prog.statusText : 'Загрузка списка треков...');

    return Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: p.textPrimary),
          ),
          const SizedBox(height: 14),
          LinearProgressIndicator(
            value: prog.total > 0 ? prog.ratio : null,
            backgroundColor: p.border,
            color: p.accent,
            minHeight: 4,
          ),
          if (prog.currentLabel.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              prog.currentLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: p.textSecondary),
            ),
          ],
          const SizedBox(height: 24),
          Center(
            child: OutlinedButton(
              onPressed: _cancelImport,
              child: const Text('Отмена'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReportView(SonaPalette p, SonaController controller, ImportReport report) {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StudioCard(
            child: Row(
              children: [
                Icon(
                  report.tracks.isNotEmpty ? Icons.check_circle_outline : Icons.info_outline,
                  color: report.tracks.isNotEmpty ? p.statusGreen : p.accent,
                  size: 26,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        report.cancelled ? 'Импорт остановлен' : 'Импорт завершён',
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Найдено: ${report.foundCount} • Пропущено дублей: ${report.skippedCount} • Не найдено: ${report.notFound.length}',
                        style: TextStyle(fontSize: 12, color: p.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (report.notFound.isNotEmpty) ...[
            Text(
              'Не найденные треки (${report.notFound.length}):',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.textSecondary),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: p.border, width: 1),
                ),
                child: ListView.separated(
                  itemCount: report.notFound.length,
                  separatorBuilder: (_, _) => Divider(color: p.border, height: 1),
                  itemBuilder: (ctx, i) {
                    final seed = report.notFound[i];
                    return ListTile(
                      dense: true,
                      title: Text(
                        seed.displayLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                      trailing: TextButton(
                        onPressed: () {
                          controller.openManualSearch(
                            seed.searchQuery,
                            isMobile: widget.isFullScreen,
                          );
                          Navigator.of(context).pop();
                        },
                        child: Text(
                          'Найти вручную',
                          style: TextStyle(fontSize: 12, color: p.accent),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ] else
            const Spacer(),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => setState(() {
                  _report = null;
                  _error = null;
                }),
                child: const Text('Импортировать ещё'),
              ),
              const SizedBox(width: 8),
              if (_savedPlaylistId != null)
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: p.accent),
                  onPressed: () async {
                    final targetId = _savedPlaylistId!;
                    await controller.openPlaylist(
                      targetId,
                      navigateDesktopRoute: !widget.isFullScreen,
                    );
                    if (!context.mounted) return;
                    if (widget.isFullScreen) {
                      await Navigator.of(context).pushReplacement(
                        MaterialPageRoute<void>(
                          builder: (_) => MobilePlaylistDetailScreen(playlistId: targetId),
                        ),
                      );
                    } else {
                      Navigator.of(context).pop();
                    }
                  },
                  child: const Text('Открыть плейлист'),
                )
              else
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: p.accent),
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Закрыть'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
