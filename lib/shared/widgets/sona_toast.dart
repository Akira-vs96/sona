import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';

/// Compact non-blocking studio Toast overlay.
/// Renders flat surface (`#1A1A20` dark), `1px` border, status dot, auto-dismisses after 3.5s.
class SonaToastOverlay extends ConsumerStatefulWidget {
  const SonaToastOverlay({
    super.key,
    this.isMobile = false,
  });

  final bool isMobile;

  @override
  ConsumerState<SonaToastOverlay> createState() => _SonaToastOverlayState();
}

class _SonaToastOverlayState extends ConsumerState<SonaToastOverlay> {
  Timer? _timer;
  int? _lastToastId;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _scheduleDismiss(SonaToast toast) {
    final id = toast.id;
    if (_lastToastId == id) return;
    _lastToastId = id;
    _timer?.cancel();
    final duration = toast.actionLabel != null
        ? const Duration(seconds: 7)
        : const Duration(milliseconds: 3500);
    _timer = Timer(duration, () {
      if (!mounted) return;
      final current = ref.read(sonaControllerProvider).toast;
      if (current?.id == id) {
        ref.read(sonaControllerProvider.notifier).dismissToast();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<SonaToast?>(
      sonaControllerProvider.select((s) => s.toast),
      (prev, next) {
        if (next != null) {
          _scheduleDismiss(next);
        } else {
          _timer?.cancel();
          _lastToastId = null;
        }
      },
    );
    final toast = ref.watch(sonaControllerProvider.select((s) => s.toast));
    if (toast == null) return const SizedBox.shrink();

    final p = context.palette;
    final dotColor = toast.isError
        ? p.danger
        : toast.isSuccess
            ? p.statusGreen
            : p.textSecondary;

    final card = Material(
      color: Colors.transparent,
      child: Container(
        constraints: BoxConstraints(maxWidth: widget.isMobile ? 360 : 420),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: toast.isError ? p.danger.withAlpha(140) : p.border,
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                toast.message,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: p.textPrimary, height: 1.3),
              ),
            ),
            if (toast.actionLabel != null && toast.onAction != null) ...[
              const SizedBox(width: 8),
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: p.accent,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () {
                  final action = toast.onAction!;
                  ref.read(sonaControllerProvider.notifier).dismissToast();
                  action();
                },
                child: Text(
                  toast.actionLabel!,
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                ),
              ),
            ],
            const SizedBox(width: 6),
            InkWell(
              onTap: () => ref.read(sonaControllerProvider.notifier).dismissToast(),
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(Icons.close, size: 15, color: p.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );

    if (widget.isMobile) {
      return Positioned(
        left: 14,
        right: 14,
        bottom: 16,
        child: Center(
          child: Dismissible(
            key: ValueKey('sona_toast_${toast.id}'),
            direction: DismissDirection.horizontal,
            onDismissed: (_) => ref.read(sonaControllerProvider.notifier).dismissToast(),
            child: card,
          ),
        ),
      );
    }

    return Positioned(
      right: 20,
      bottom: 92,
      child: card,
    );
  }
}
