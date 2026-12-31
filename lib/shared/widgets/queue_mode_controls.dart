import 'package:flutter/material.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/theme/sona_theme.dart';

IconData queueModeIcon(SonaQueueMode mode) => switch (mode) {
      SonaQueueMode.normalLoop => Icons.repeat_rounded,
      SonaQueueMode.shuffleLoop => Icons.shuffle_rounded,
      SonaQueueMode.repeatOne => Icons.repeat_one_rounded,
      SonaQueueMode.repeatOff => Icons.arrow_right_alt_rounded,
    };

bool queueModeIsHighlighted(SonaQueueMode mode) => mode != SonaQueueMode.repeatOff;

String repeatModeTooltip(SonaRepeatMode mode) => switch (mode) {
      SonaRepeatMode.all => 'Режим: По порядку (повтор круга)',
      SonaRepeatMode.one => 'Режим: Повтор одного трека',
      SonaRepeatMode.off => 'Режим: Без повтора (стоп в конце)',
    };

/// Compact dropdown chip displaying the current queue mode with icon + Russian label.
class QueueModeSelectorChip extends StatelessWidget {
  const QueueModeSelectorChip({
    super.key,
    required this.engine,
    this.compact = false,
  });

  final SonaAudioEngine engine;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ValueListenableBuilder<SonaQueueMode>(
      valueListenable: engine.queueMode,
      builder: (_, mode, _) {
        final active = queueModeIsHighlighted(mode);
        final fg = active ? p.accent : p.textSecondary;
        return PopupMenuButton<SonaQueueMode>(
          tooltip: mode.tooltip,
          initialValue: mode,
          onSelected: engine.setQueueMode,
          itemBuilder: (_) => [
            for (final m in SonaQueueMode.values)
              PopupMenuItem<SonaQueueMode>(
                value: m,
                child: Row(
                  children: [
                    Icon(
                      queueModeIcon(m),
                      size: 17,
                      color: m == mode ? p.accent : p.textSecondary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            m.label,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: m == mode ? FontWeight.w600 : FontWeight.w400,
                              color: m == mode ? p.accent : p.textPrimary,
                            ),
                          ),
                          Text(
                            m.tooltip,
                            style: TextStyle(fontSize: 10, color: p.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    if (m == mode) Icon(Icons.check, size: 15, color: p.accent),
                  ],
                ),
              ),
          ],
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 8 : 10,
              vertical: compact ? 4 : 5,
            ),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: active ? p.accent.withAlpha(110) : p.border,
                width: 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(queueModeIcon(mode), size: 14, color: fg),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    compact ? mode.shortLabel : mode.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: active ? p.textPrimary : p.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                Icon(Icons.arrow_drop_down, size: 15, color: p.textSecondary),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Compact transport button cycling through all 4 queue modes with clear tooltip.
class QueueModeCycleButton extends StatelessWidget {
  const QueueModeCycleButton({
    super.key,
    required this.engine,
    this.iconSize = 18,
  });

  final SonaAudioEngine engine;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ValueListenableBuilder<SonaQueueMode>(
      valueListenable: engine.queueMode,
      builder: (_, mode, _) => IconButton(
        onPressed: engine.cycleQueueMode,
        tooltip: '${mode.label} — нажмите для смены режима',
        icon: Icon(
          queueModeIcon(mode),
          size: iconSize,
          color: queueModeIsHighlighted(mode) ? p.accent : p.textSecondary,
        ),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}
