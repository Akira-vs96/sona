import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/theme/sona_theme.dart';

/// Interactive flat-studio waveform scrubber isolated inside a `RepaintBoundary`.
/// Matches reference mockup: ~88 thin bars (coral played / graphite unplayed) with
/// a crisp white vertical playhead line and dot on top.
class WaveformScrubber extends StatelessWidget {
  const WaveformScrubber({
    super.key,
    required this.peaks,
    required this.progressListenable,
    required this.onSeek,
    this.height = 56,
  });

  final List<double> peaks;
  final ValueListenable<PlaybackProgress> progressListenable;
  final ValueChanged<Duration> onSeek;
  final double height;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth.clamp(40.0, 1200.0);
          return ValueListenableBuilder<PlaybackProgress>(
            valueListenable: progressListenable,
            builder: (context, prog, _) {
              void handleSeek(Offset localPos) {
                final ratio = (localPos.dx / width).clamp(0.0, 1.0);
                final ms = (prog.duration.inMilliseconds * ratio).round();
                onSeek(Duration(milliseconds: ms));
              }

              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => handleSeek(d.localPosition),
                onHorizontalDragUpdate: (d) => handleSeek(d.localPosition),
                child: SizedBox(
                  height: height,
                  width: double.infinity,
                  child: CustomPaint(
                    painter: _WaveformPainter(
                      peaks: peaks,
                      ratio: prog.ratio,
                      activeColor: p.accent,
                      inactiveColor: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFF2C2C34)
                          : p.border,
                      playheadColor: p.textPrimary,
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

class _WaveformPainter extends CustomPainter {
  _WaveformPainter({
    required this.peaks,
    required this.ratio,
    required this.activeColor,
    required this.inactiveColor,
    required this.playheadColor,
  });

  final List<double> peaks;
  final double ratio;
  final Color activeColor;
  final Color inactiveColor;
  final Color playheadColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (peaks.isEmpty) return;
    const targetBars = 88;
    final step = size.width / targetBars;
    const barWidth = 2.0;
    final activePaint = Paint()..color = activeColor;
    final inactivePaint = Paint()..color = inactiveColor;
    final usableHeight = (size.height - 10).clamp(12.0, size.height);
    final midY = size.height / 2 + 2;

    for (var i = 0; i < targetBars; i++) {
      final srcIdx = ((i / targetBars) * peaks.length).floor().clamp(0, peaks.length - 1);
      final amp = peaks[srcIdx].clamp(0.10, 1.0);
      final h = (usableHeight * amp).clamp(4.0, usableHeight);
      final x = i * step + (step - barWidth) / 2;
      final isPlayed = (i / targetBars) <= ratio;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x + barWidth / 2, midY), width: barWidth, height: h),
          const Radius.circular(1.0),
        ),
        isPlayed ? activePaint : inactivePaint,
      );
    }

    // White vertical playhead line + small circle dot on top
    final headX = (size.width * ratio).clamp(3.0, size.width - 3.0);
    final headPaint = Paint()
      ..color = playheadColor
      ..strokeWidth = 1.5;
    canvas.drawLine(Offset(headX, 6), Offset(headX, size.height - 2), headPaint);
    canvas.drawCircle(Offset(headX, 5), 3.5, Paint()..color = playheadColor);
  }

  @override
  bool shouldRepaint(_WaveformPainter oldDelegate) {
    return oldDelegate.ratio != ratio ||
        oldDelegate.peaks != peaks ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.inactiveColor != inactiveColor ||
        oldDelegate.playheadColor != playheadColor;
  }
}
