import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/lrclib_lyrics_service.dart';
import 'package:sona/core/theme/sona_theme.dart';

/// Synced LRC lyrics view — active line crisp primary text, others muted secondary.
class SyncedLyricsView extends StatelessWidget {
  const SyncedLyricsView({
    super.key,
    required this.lyrics,
    required this.isLoading,
    required this.progressListenable,
    required this.onSeek,
  });

  final LyricsResult lyrics;
  final bool isLoading;
  final ValueListenable<PlaybackProgress> progressListenable;
  final ValueChanged<Duration> onSeek;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    if (isLoading) {
      return Center(
        child: Text(
          'Загрузка текста...',
          style: TextStyle(color: p.textSecondary, fontSize: 13),
        ),
      );
    }
    if (lyrics.isEmpty) {
      return Center(
        child: Text(
          'Текст песни не найден',
          style: TextStyle(color: p.textSecondary, fontSize: 13),
        ),
      );
    }

    if (!lyrics.hasSynced) {
      return SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: Text(
          lyrics.plainLyrics ?? '',
          style: TextStyle(
            fontSize: 15,
            height: 1.7,
            color: p.textPrimary.withAlpha(220),
          ),
        ),
      );
    }

    return ValueListenableBuilder<PlaybackProgress>(
      valueListenable: progressListenable,
      builder: (context, prog, _) {
        final activeIdx = lyrics.activeIndexAt(prog.position);
        return ListView.builder(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          itemCount: lyrics.syncedLines.length,
          itemBuilder: (context, index) {
            final line = lyrics.syncedLines[index];
            final isActive = index == activeIdx;
            return InkWell(
              onTap: () => onSeek(line.timestamp),
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
                child: Text(
                  line.text,
                  style: TextStyle(
                    fontSize: isActive ? 18 : 15,
                    fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
                    color: isActive ? p.textPrimary : p.textSecondary.withAlpha(170),
                    height: 1.4,
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
