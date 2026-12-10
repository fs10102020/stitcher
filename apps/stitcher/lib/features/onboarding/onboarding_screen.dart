import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

import '../../application/providers.dart';
import '../../design/tokens.dart';

class _OnboardingPage {
  final String title;
  final String description;
  final Widget visual;

  const _OnboardingPage({
    required this.title,
    required this.description,
    required this.visual,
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

  Future<void> _goToPage(int index, int total) async {
    final target = index.clamp(0, total - 1);
    if (target == _currentPage) return;
    final duration = StitcherMotion.duration(context, StitcherMotion.standard);
    if (duration == Duration.zero) {
      _controller.jumpToPage(target);
      return;
    }
    await _controller.animateToPage(
      target,
      duration: duration,
      curve: Curves.easeInOut,
    );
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
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final pages = [
      _OnboardingPage(
        title: strings.onboardingStitchTitle,
        description: strings.onboardingStitchDescription,
        visual: StitcherMark(size: 80, color: theme.colorScheme.primary),
      ),
      _OnboardingPage(
        title: strings.onboardingAlignmentTitle,
        description: strings.onboardingAlignmentDescription,
        visual: ExcludeSemantics(
          child: Icon(
            Icons.align_vertical_center,
            size: 80,
            color: theme.colorScheme.primary,
          ),
        ),
      ),
      _OnboardingPage(
        title: strings.onboardingExportTitle,
        description: services.supports(PlatformCapability.canExportSlicedImages)
            ? strings.onboardingExportSlicedDescription
            : strings.onboardingExportDescription,
        visual: ExcludeSemantics(
          child: Icon(
            Icons.edit_outlined,
            size: 80,
            color: theme.colorScheme.primary,
          ),
        ),
      ),
    ];

    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.arrowLeft): _OnboardingStepIntent(
          -1,
        ),
        SingleActivator(LogicalKeyboardKey.arrowRight): _OnboardingStepIntent(
          1,
        ),
      },
      child: Actions(
        actions: {
          _OnboardingStepIntent: CallbackAction<_OnboardingStepIntent>(
            onInvoke: (intent) {
              final delta = rtl ? -intent.delta : intent.delta;
              unawaited(_goToPage(_currentPage + delta, pages.length));
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            body: SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    children: [
                      Expanded(
                        child: PageView.builder(
                          controller: _controller,
                          onPageChanged: (page) =>
                              setState(() => _currentPage = page),
                          itemCount: pages.length,
                          itemBuilder: (context, index) {
                            final page = pages[index];
                            return LayoutBuilder(
                              builder: (context, constraints) {
                                final horizontalPadding =
                                    constraints.maxWidth <
                                        StitcherBreakpoints.compact
                                    ? 24.0
                                    : 48.0;
                                return SingleChildScrollView(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: horizontalPadding,
                                    vertical: 24,
                                  ),
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      minHeight: (constraints.maxHeight - 48)
                                          .clamp(0.0, double.infinity),
                                    ),
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        page.visual,
                                        const SizedBox(height: 36),
                                        Semantics(
                                          header: true,
                                          child: Text(
                                            page.title,
                                            style:
                                                theme.textTheme.headlineMedium,
                                            textAlign: TextAlign.center,
                                          ),
                                        ),
                                        const SizedBox(height: 16),
                                        Text(
                                          page.description,
                                          style: theme.textTheme.bodyLarge
                                              ?.copyWith(
                                                color: theme
                                                    .colorScheme
                                                    .onSurfaceVariant,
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
                          final active = _currentPage == i;
                          return Semantics(
                            button: true,
                            selected: active,
                            label: strings.onboardingPageIndicatorLabel(
                              i + 1,
                              pages.length,
                            ),
                            child: InkWell(
                              key: Key('onboarding-dot-$i'),
                              onTap: () =>
                                  unawaited(_goToPage(i, pages.length)),
                              borderRadius: BorderRadius.circular(
                                StitcherTokens.radiusControl,
                              ),
                              child: SizedBox(
                                width: 44,
                                height: 44,
                                child: Center(
                                  child: AnimatedContainer(
                                    duration: StitcherMotion.duration(
                                      context,
                                      StitcherMotion.fast,
                                    ),
                                    width: active ? 24 : 8,
                                    height: 8,
                                    decoration: BoxDecoration(
                                      color: active
                                          ? theme.colorScheme.primary
                                          : theme.colorScheme.outline,
                                      borderRadius: BorderRadius.circular(
                                        StitcherTokens.radiusIndicator,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        }),
                      ),
                      const SizedBox(height: 16),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: FilledButton(
                          onPressed: () async {
                            if (_currentPage < pages.length - 1) {
                              await _goToPage(_currentPage + 1, pages.length);
                            } else {
                              await _finish();
                            }
                          },
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(double.infinity, 52),
                          ),
                          child: Text(
                            _currentPage < pages.length - 1
                                ? strings.next
                                : strings.getStarted,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextButton(
                        key: const Key('onboarding-skip'),
                        onPressed: _finish,
                        child: Text(strings.skip),
                      ),
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OnboardingStepIntent extends Intent {
  final int delta;

  const _OnboardingStepIntent(this.delta);
}
