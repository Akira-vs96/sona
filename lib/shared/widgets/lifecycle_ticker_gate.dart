import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Disables all animation tickers inside its subtree when app is hidden/minimized to tray.
class LifecycleTickerGate extends StatelessWidget {
  const LifecycleTickerGate({
    super.key,
    required this.isActiveListenable,
    required this.child,
  });

  final ValueListenable<bool> isActiveListenable;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: isActiveListenable,
      builder: (_, active, child) => TickerMode(enabled: active, child: child!),
      child: child,
    );
  }
}
