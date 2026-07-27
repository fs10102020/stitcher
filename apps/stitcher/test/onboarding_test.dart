import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/app.dart';
import 'package:stitcher/application/home_shell.dart';
import 'package:stitcher/application/persistence/app_index_repository.dart';
import 'package:stitcher/application/providers.dart';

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
