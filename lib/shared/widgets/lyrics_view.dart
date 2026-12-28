import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/sources/lrclib_lyrics_service.dart';
import 'package:sona/core/theme/sona_theme.dart';

/// Synced LRC lyrics view with smooth auto-scroll to active line
/// and temporary pause when the user scrolls manually.
class SyncedLyricsView extends StatefulWidget {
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
  State<SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends State<SyncedLyricsView> {
  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _lineKeys = {};
  Timer? _resumeAutoScrollTimer;
  int _lastActiveIdx = -1;
  bool _userScrolling = false;

  @override
  void didUpdateWidget(SyncedLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lyrics.rawLrc != widget.lyrics.rawLrc) {
      _lineKeys.clear();
      _lastActiveIdx = -1;
      _userScrolling = false;
      _resumeAutoScrollTimer?.cancel();
    }
  }

  @override
  void dispose() {
    _resumeAutoScrollTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  GlobalKey _keyFor(int index) => _lineKeys.putIfAbsent(index, GlobalKey.new);

  void _onUserScroll() {
    _userScrolling = true;
    _resumeAutoScrollTimer?.cancel();
    _resumeAutoScrollTimer = Timer(const Duration(seconds: 4), () {
      _userScrolling = false;
    });
  }

  void _scrollToActive(int activeIdx) {
    if (activeIdx < 0 || _userScrolling || activeIdx == _lastActiveIdx) return;
    _lastActiveIdx = activeIdx;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _userScrolling) return;
      final ctx = _lineKeys[activeIdx]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.35,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      } else if (_scrollController.hasClients) {
        final target = (activeIdx * 48.0).clamp(0.0, _scrollController.position.maxScrollExtent);
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    if (widget.isLoading) {
      return Center(
        child: Text(
          'Загрузка текста...',
          style: TextStyle(color: p.textSecondary, fontSize: 13),
        ),
      );
    }
    if (widget.lyrics.isEmpty) {
      return Center(
        child: Text(
          'Текст песни не найден',
          style: TextStyle(color: p.textSecondary, fontSize: 13),
        ),
      );
    }

    if (!widget.lyrics.hasSynced) {
      return SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: Text(
          widget.lyrics.plainLyrics ?? '',
          style: TextStyle(
            fontSize: 15,
            height: 1.7,
            color: p.textPrimary.withAlpha(220),
          ),
        ),
      );
    }

    return NotificationListener<UserScrollNotification>(
      onNotification: (n) {
        _onUserScroll();
        return false;
      },
      child: ValueListenableBuilder<PlaybackProgress>(
        valueListenable: widget.progressListenable,
        builder: (context, prog, _) {
          final activeIdx = widget.lyrics.activeIndexAt(prog.position);
          _scrollToActive(activeIdx);
          return ListView.builder(
            controller: _scrollController,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
            itemCount: widget.lyrics.syncedLines.length,
            itemBuilder: (context, index) {
              final line = widget.lyrics.syncedLines[index];
              final isActive = index == activeIdx;
              return InkWell(
                key: _keyFor(index),
                onTap: () {
                  _userScrolling = false;
                  _resumeAutoScrollTimer?.cancel();
                  _lastActiveIdx = -1;
                  widget.onSeek(line.timestamp);
                },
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
      ),
    );
  }
}
