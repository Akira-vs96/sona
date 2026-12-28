import 'package:flutter/widgets.dart';

/// Tracks both mobile `AppLifecycleState` and desktop tray-hidden state.
/// Exposes `isUiActive` so all animations, tickers, waveform redraws, and
/// progress polling stop completely when the app is hidden or backgrounded.
class SonaLifecycleController with WidgetsBindingObserver {
  SonaLifecycleController() {
    WidgetsBinding.instance.addObserver(this);
  }

  final ValueNotifier<bool> isUiActive = ValueNotifier<bool>(true);
  bool _appResumed = true;
  bool _windowVisible = true;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appResumed = state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
    _recompute();
  }

  void setWindowVisible(bool visible) {
    _windowVisible = visible;
    _recompute();
  }

  void _recompute() {
    final active = _appResumed && _windowVisible;
    if (isUiActive.value != active) {
      isUiActive.value = active;
    }
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    isUiActive.dispose();
  }
}
