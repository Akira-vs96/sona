import 'package:flutter/material.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/theme/sona_theme.dart';

/// Vertical 10-band (desktop) or compact 5-band (mobile) parametric equalizer panel.
class EqualizerPanel extends StatelessWidget {
  const EqualizerPanel({
    super.key,
    required this.engine,
    this.compactFiveBand = false,
  });

  final SonaAudioEngine engine;
  final bool compactFiveBand;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final indices = compactFiveBand ? const [0, 2, 5, 7, 9] : List.generate(10, (i) => i);
    final labels = compactFiveBand
        ? const ['31', '125', '1k', '4k', '16k']
        : EqPreset.frequencyLabels;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: ValueListenableBuilder<String>(
                valueListenable: engine.activeEqPreset,
                builder: (_, activePreset, _) => Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: EqPreset.defaults.map((preset) {
                    final isActive = activePreset == preset.name;
                    return InkWell(
                      onTap: () => engine.applyEqPreset(preset),
                      borderRadius: BorderRadius.circular(4),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: isActive ? p.surfaceHover : p.bg,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(
                            color: isActive ? p.accent : p.border,
                            width: 1,
                          ),
                        ),
                        child: Text(
                          preset.name,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
                            color: isActive ? p.textPrimary : p.textSecondary,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
            ),
            IconButton(
              onPressed: engine.resetEqualizer,
              icon: Icon(Icons.refresh, size: 17, color: p.textSecondary),
              tooltip: 'Сбросить эквалайзер и Preamp',
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: compactFiveBand ? 120 : 140,
          child: ValueListenableBuilder<List<double>>(
            valueListenable: engine.eqGainsDb,
            builder: (context, gains, _) {
              return Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: List.generate(indices.length, (i) {
                  final bandIdx = indices[i];
                  final val = gains[bandIdx];
                  return Expanded(
                    child: Column(
                      children: [
                        Text(
                          '${val >= 0 ? '+' : ''}${val.toStringAsFixed(0)}',
                          style: TextStyle(fontSize: 10, color: p.textSecondary),
                        ),
                        Expanded(
                          child: RotatedBox(
                            quarterTurns: 3,
                            child: Slider(
                              min: -12,
                              max: 12,
                              value: val.clamp(-12.0, 12.0),
                              onChanged: (v) => engine.setEqBand(bandIdx, v),
                              onChangeEnd: (_) => engine.commitEqFilters(),
                            ),
                          ),
                        ),
                        Text(
                          labels[i],
                          style: TextStyle(fontSize: 10, color: p.textSecondary),
                        ),
                      ],
                    ),
                  );
                }),
              );
            },
          ),
        ),
        const SizedBox(height: 10),
        ValueListenableBuilder<double>(
          valueListenable: engine.preampDb,
          builder: (context, preamp, _) {
            return Row(
              children: [
                Text(
                  'Preamp',
                  style: TextStyle(fontSize: 12, color: p.textSecondary),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Slider(
                    min: -12,
                    max: 12,
                    value: preamp.clamp(-12.0, 12.0),
                    onChanged: engine.setPreamp,
                  ),
                ),
                SizedBox(
                  width: 52,
                  child: Text(
                    '${preamp >= 0 ? '+' : ''}${preamp.toStringAsFixed(1)} dB',
                    textAlign: TextAlign.right,
                    style: TextStyle(fontSize: 11, color: p.textSecondary),
                  ),
                ),
              ],
            );
          },
        ),
        if (!compactFiveBand) ...[
          const SizedBox(height: 6),
          ValueListenableBuilder<bool>(
            valueListenable: engine.replayGainEnabled,
            builder: (context, rg, _) {
              return SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'ReplayGain (выравнивание громкости)',
                  style: TextStyle(fontSize: 12, color: p.textPrimary),
                ),
                value: rg,
                onChanged: engine.setReplayGain,
              );
            },
          ),
          const SizedBox(height: 4),
        ],
      ],
    );
  }
}
