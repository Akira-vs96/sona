import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sona/core/database/app_database.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/features/desktop/desktop_settings_screen.dart';
import 'package:sona/l10n/app_localizations.dart';

void main() {
  testWidgets('AppLocalizations renders Russian and English strings and persists localeCode', (tester) async {
    final db = await SonaDatabase.openInMemory();
    final services = await SonaServices.bootstrap(overrideDb: db, enableNativePlayer: false);

    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sonaServicesProvider.overrideWithValue(services)],
        child: Consumer(
          builder: (context, ref, _) {
            final code = ref.watch(sonaControllerProvider.select((s) => s.localeCode));
            final locale = switch (code) {
              'ru' => const Locale('ru'),
              'en' => const Locale('en'),
              _ => const Locale('ru'),
            };
            return MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: locale,
              theme: SonaTheme.build(Brightness.dark),
              home: const Scaffold(body: DesktopSettingsScreen()),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Язык интерфейса'), findsOneWidget);
    final container = ProviderScope.containerOf(tester.element(find.byType(DesktopSettingsScreen)));
    await container.read(sonaControllerProvider.notifier).setLocaleCode('en');
    await tester.pumpAndSettle();

    expect(find.text('Interface language'), findsOneWidget);
    expect(await db.getSetting('app_locale'), 'en');

    await services.dispose();
  });
}
