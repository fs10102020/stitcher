import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/main.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_android/stitcher_android.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'real engine initializes and the home shell renders on Android',
    (tester) async {
      final services = await createAndroidPlatformServices();
      await runStitcherApp(platformServices: services);

      final onboarding = find.byKey(const Key('onboarding-skip'));
      final navigation = find.byType(NavigationBar);
      await _waitForAny(tester, [onboarding, navigation]);
      if (onboarding.evaluate().isNotEmpty) {
        await tester.tap(onboarding);
      }

      await _waitForAny(tester, [navigation]);
      final container = ProviderScope.containerOf(tester.element(navigation));
      expect(
        container.read(stitchEngineProvider).availability,
        EngineAvailability.ready,
        reason: 'the Rust engine must initialize on the Android device',
      );
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

Future<void> _waitForAny(
  WidgetTester tester,
  List<Finder> finders, {
  Duration timeout = const Duration(seconds: 120),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (finders.any((finder) => finder.evaluate().isNotEmpty)) return;
  }
  fail('Timed out after $timeout waiting for any of $finders');
}
