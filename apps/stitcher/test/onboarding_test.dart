import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/app.dart';
import 'package:stitcher/application/home_shell.dart';
import 'package:stitcher/application/persistence/app_index_repository.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/onboarding/onboarding_screen.dart';
import 'package:stitcher/l10n/app_localizations.dart';

void main() {
  testWidgets('first launch presents onboarding before the home shell', (
    tester,
  ) async {
    final repository = AppIndexRepository.disabled();
    await _pumpApp(tester, repository);

    expect(find.text('Stitch Screenshots'), findsOneWidget);
    expect(find.text('Skip'), findsOneWidget);
    expect(find.byType(HomeShell), findsNothing);
  });

  testWidgets('skip persists and the next launch opens the home shell', (
    tester,
  ) async {
    final repository = AppIndexRepository.disabled();
    await _pumpApp(tester, repository);

    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();
    expect(await repository.readSetting('onboardingCompleted'), isTrue);
    expect(find.byType(HomeShell), findsOneWidget);

    await _pumpApp(tester, repository);
    expect(find.byType(HomeShell), findsOneWidget);
    expect(find.text('Skip'), findsNothing);
  });

  testWidgets(
    'page indicator dots and arrow keys navigate onboarding pages in LTR and RTL',
    (tester) async {
      await _pumpOnboarding(tester, textDirection: TextDirection.ltr);
      expect(find.text('Stitch Screenshots'), findsOneWidget);
      expect(find.text('Next'), findsOneWidget);

      await tester.tap(find.byKey(const Key('onboarding-dot-2')));
      await tester.pumpAndSettle();
      expect(find.text('Edit & Export'), findsOneWidget);
      expect(find.text('Get Started'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(find.text('Smart Alignment'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.text('Edit & Export'), findsOneWidget);

      // In RTL, ArrowLeft advances forward through the onboarding deck.
      await _pumpOnboarding(tester, textDirection: TextDirection.rtl);
      expect(find.text('Stitch Screenshots'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(find.text('Smart Alignment'), findsOneWidget);
    },
  );
}

Future<void> _pumpApp(
  WidgetTester tester,
  AppIndexRepository repository,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appIndexRepositoryProvider.overrideWithValue(repository)],
      child: const StitcherApp(),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _pumpOnboarding(
  WidgetTester tester, {
  required TextDirection textDirection,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appIndexRepositoryProvider.overrideWithValue(
          AppIndexRepository.disabled(),
        ),
      ],
      child: MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) =>
            Directionality(textDirection: textDirection, child: child!),
        home: OnboardingScreen(key: ValueKey(textDirection)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
