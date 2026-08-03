import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

import '../../application/providers.dart';

class _OnboardingPage {
  final String title;
  final String description;
  final IconData icon;

  const _OnboardingPage({
    required this.title,
    required this.description,
    required this.icon,
  });
}

class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  final _controller = PageController();
  int _currentPage = 0;

  Future<void> _finish() async {
    await ref.read(appSettingsProvider.notifier).completeOnboarding();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = AppLocalizations.of(context);
    final services = ref.watch(platformServicesProvider);
    final pages = [
      _OnboardingPage(
        title: strings.onboardingStitchTitle,
        description: strings.onboardingStitchDescription,
        icon: Icons.auto_fix_high,
      ),
      _OnboardingPage(
        title: strings.onboardingAlignmentTitle,
        description: strings.onboardingAlignmentDescription,
        icon: Icons.align_vertical_center,
      ),
      _OnboardingPage(
        title: strings.onboardingExportTitle,
        description: services.supports(PlatformCapability.canExportSlicedImages)
            ? strings.onboardingExportSlicedDescription
            : strings.onboardingExportDescription,
        icon: Icons.edit_outlined,
      ),
    ];

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: PageView.builder(
                controller: _controller,
                onPageChanged: (page) => setState(() => _currentPage = page),
                itemCount: pages.length,
                itemBuilder: (context, index) {
                  final page = pages[index];
                  return LayoutBuilder(
                    builder: (context, constraints) {
                      final horizontalPadding = constraints.maxWidth < 600
                          ? 24.0
                          : 48.0;
                      return SingleChildScrollView(
                        padding: EdgeInsets.symmetric(
                          horizontal: horizontalPadding,
                          vertical: 24,
                        ),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: constraints.maxHeight - 48,
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                page.icon,
                                size: 88,
                                color: theme.colorScheme.primary,
                              ),
                              const SizedBox(height: 36),
                              Text(
                                page.title,
                                style: theme.textTheme.headlineMedium,
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 16),
                              Text(
                                page.description,
                                style: theme.textTheme.bodyLarge?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),

            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(pages.length, (i) {
                return Semantics(
                  label: strings.pageOfPages(i + 1, pages.length),
                  selected: _currentPage == i,
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    width: _currentPage == i ? 24 : 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: _currentPage == i
                          ? theme.colorScheme.primary
                          : theme.colorScheme.outline,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                );
              }),
            ),
            const SizedBox(height: 32),

            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: FilledButton(
                onPressed: () async {
                  if (_currentPage < pages.length - 1) {
                    await _controller.nextPage(
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeInOut,
                    );
                  } else {
                    await _finish();
                  }
                },
                style: FilledButton.styleFrom(
                  minimumSize: const Size(double.infinity, 56),
                ),
                child: Text(
                  _currentPage < pages.length - 1
                      ? strings.next
                      : strings.getStarted,
                ),
              ),
            ),
            const SizedBox(height: 16),
            TextButton(
              key: const Key('onboarding-skip'),
              onPressed: () async {
                await _finish();
              },
              child: Text(strings.skip),
            ),
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }
}
