import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

import '../features/automatic_discovery/discovery_screen.dart';
import '../features/manual_import/manual_import_screen.dart';
import '../features/project_browser/project_browser_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/tools/advanced_tools_screen.dart';
import 'providers.dart';
import 'shared_image_intake.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _selectedIndex = 0;
  bool _destinationSelectedByUser = false;
  bool _sharedImportInFlight = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_presentStartupImport());
    });
  }

  Future<void> _presentStartupImport() async {
    if (!mounted) return;
    final startupAssets = ref.read(startupImportAssetsProvider);
    if (startupAssets.isNotEmpty) {
      _sharedImportInFlight = true;
      try {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ManualImportScreen(initialAssets: startupAssets),
          ),
        );
      } finally {
        _sharedImportInFlight = false;
      }
    }
    if (mounted) unawaited(_consumePendingSharedImages());
  }

  Future<void> _openImporter() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const ManualImportScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final services = ref.watch(platformServicesProvider);
    final automaticDiscovery = ref.watch(automaticDiscoveryEnabledProvider);
    ref.listen<AsyncValue<PlatformEvent>>(platformEventsProvider, (
      previous,
      next,
    ) {
      next.whenData((event) {
        if (automaticDiscovery && event.type == 'mediaStoreChanged') {
          ref.invalidate(recentScreenshotsProvider);
        }
      });
    });
    ref.listen<SharedImageIntakeState>(sharedImageIntakeProvider, (
      previous,
      next,
    ) {
      if (next.pendingBatches.isNotEmpty) {
        unawaited(_consumePendingSharedImages());
      }
    });
    final destinations = <_HomeDestination>[
      _HomeDestination(
        label: strings.projects,
        icon: Icons.collections_bookmark_outlined,
        selectedIcon: Icons.collections_bookmark,
        body: const ProjectBrowserScreen(embedded: true),
      ),
      if (services.supports(PlatformCapability.canDiscoverScreenshots))
        _HomeDestination(
          label: strings.recent,
          icon: Icons.photo_library_outlined,
          selectedIcon: Icons.photo_library,
          body: const DiscoveryScreen(embedded: true),
        ),
      _HomeDestination(
        label: strings.settings,
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings,
        body: const SettingsScreen(embedded: true),
      ),
      _HomeDestination(
        label: strings.tools,
        icon: Icons.build_outlined,
        selectedIcon: Icons.build,
        body: const AdvancedToolsScreen(embedded: true),
      ),
    ];
    final discoveryIndex = destinations.indexWhere(
      (destination) => destination.label == strings.recent,
    );
    final compact =
        MediaQuery.sizeOf(context).width < StitcherBreakpoints.expanded;
    // Only trigger background discovery from HomeShell when compact auto-switch
    // is still eligible; on desktop or other tabs DiscoveryScreen owns its own
    // watch when visited.
    final shouldAutoCheckDiscovery =
        compact &&
        !_destinationSelectedByUser &&
        automaticDiscovery &&
        discoveryIndex >= 0 &&
        services.supports(PlatformCapability.canDiscoverScreenshots);
    final AsyncValue<RecentScreenshotDiscovery>? discoveryResult =
        shouldAutoCheckDiscovery ? ref.watch(recentScreenshotsProvider) : null;
    final hasConfidentDiscovery =
        discoveryResult?.maybeWhen(
          data: (discovery) =>
              discovery.grouping.groups.isNotEmpty &&
              discovery.grouping.groups.first.confidence >= 0.5,
          orElse: () => false,
        ) ??
        false;
    final autoDiscoveryIndex = shouldAutoCheckDiscovery && hasConfidentDiscovery
        ? discoveryIndex
        : null;
    final selectedIndex =
        autoDiscoveryIndex ??
        (_selectedIndex < destinations.length ? _selectedIndex : 0);
    final selected = destinations[selectedIndex];

    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.keyN, control: true):
            _NewProjectIntent(),
        SingleActivator(LogicalKeyboardKey.comma, control: true):
            _OpenSettingsIntent(),
      },
      child: Actions(
        actions: {
          _NewProjectIntent: CallbackAction<_NewProjectIntent>(
            onInvoke: (_) => _openImporter(),
          ),
          _OpenSettingsIntent: CallbackAction<_OpenSettingsIntent>(
            onInvoke: (_) {
              final index = destinations.indexWhere(
                (item) => item.label == strings.settings,
              );
              if (index >= 0) {
                setState(() {
                  _destinationSelectedByUser = true;
                  _selectedIndex = index;
                });
              }
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final expanded =
                  constraints.maxWidth >= StitcherBreakpoints.expanded;
              final onProjects = selected.label == strings.projects;
              final content = Scaffold(
                appBar: AppBar(
                  title: Text(onProjects ? strings.appTitle : selected.label),
                  actions: [
                    if (expanded && onProjects)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 16),
                        child: Tooltip(
                          message: strings.homeImportShortcutTooltip,
                          child: FilledButton.icon(
                            key: const Key('home-new-project-action'),
                            onPressed: _openImporter,
                            icon: const Icon(Icons.add),
                            label: Text(strings.newProject),
                          ),
                        ),
                      ),
                  ],
                ),
                body: KeyedSubtree(
                  key: ValueKey(selected.label),
                  child: selected.body,
                ),
                floatingActionButton: !expanded && onProjects
                    ? FloatingActionButton.extended(
                        onPressed: _openImporter,
                        icon: const Icon(Icons.add),
                        label: Text(strings.newProject),
                      )
                    : null,
                bottomNavigationBar: expanded
                    ? null
                    : NavigationBar(
                        selectedIndex: selectedIndex,
                        onDestinationSelected: (index) {
                          setState(() {
                            _destinationSelectedByUser = true;
                            _selectedIndex = index;
                          });
                        },
                        destinations: [
                          for (final destination in destinations)
                            NavigationDestination(
                              icon: Icon(destination.icon),
                              selectedIcon: Icon(destination.selectedIcon),
                              label: destination.label,
                            ),
                        ],
                      ),
              );

              if (!expanded) return content;
              return Scaffold(
                body: SafeArea(
                  child: Row(
                    children: [
                      NavigationRail(
                        extended: constraints.maxWidth >= 1280,
                        selectedIndex: selectedIndex,
                        onDestinationSelected: (index) {
                          setState(() {
                            _destinationSelectedByUser = true;
                            _selectedIndex = index;
                          });
                        },
                        labelType: constraints.maxWidth >= 1280
                            ? NavigationRailLabelType.none
                            : NavigationRailLabelType.all,
                        leading: Padding(
                          padding: const EdgeInsets.only(top: 8, bottom: 16),
                          child: StitcherMark(
                            size: 28,
                            color: Theme.of(context).colorScheme.primary,
                            semanticLabel: strings.appLogoLabel,
                          ),
                        ),
                        destinations: [
                          for (final destination in destinations)
                            NavigationRailDestination(
                              icon: Icon(destination.icon),
                              selectedIcon: Icon(destination.selectedIcon),
                              label: Text(destination.label),
                            ),
                        ],
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(child: content),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _consumePendingSharedImages() async {
    if (_sharedImportInFlight) return;
    final controller = ref.read(sharedImageIntakeProvider.notifier);
    final batch = controller.takeNextBatch();
    if (batch == null) return;
    _sharedImportInFlight = true;
    try {
      if (!mounted) return;
      for (final notice in batch.notices) {
        _showSharedNotice(notice);
      }
      if (batch.assets.isNotEmpty) {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ManualImportScreen(initialAssets: batch.assets),
          ),
        );
      }
    } finally {
      controller.completeBatch(batch);
      _sharedImportInFlight = false;
    }
    if (mounted) unawaited(_consumePendingSharedImages());
  }

  void _showSharedNotice(SharedImageIntakeNotice notice) {
    if (!mounted) return;
    final strings = AppLocalizations.of(context);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(notice.localizedMessage(strings))));
  }
}

class _HomeDestination {
  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final Widget body;

  const _HomeDestination({
    required this.label,
    required this.icon,
    required this.selectedIcon,
    required this.body,
  });
}

class _NewProjectIntent extends Intent {
  const _NewProjectIntent();
}

class _OpenSettingsIntent extends Intent {
  const _OpenSettingsIntent();
}
