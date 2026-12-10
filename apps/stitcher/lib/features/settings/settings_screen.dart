import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

import '../../application/providers.dart';
import '../../design/widgets/app_scaffold.dart';

class SettingsScreen extends ConsumerWidget {
  final bool embedded;

  const SettingsScreen({super.key, this.embedded = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = AppLocalizations.of(context);
    final services = ref.watch(platformServicesProvider);
    final watchedFolders = ref.watch(watchedFoldersProvider);
    final watchedFoldersController = ref.read(watchedFoldersProvider.notifier);
    final appSettings = ref.watch(appSettingsProvider);
    final appSettingsController = ref.read(appSettingsProvider.notifier);
    final indexIsPersistent = ref
        .watch(appIndexRepositoryProvider)
        .isPersistent;
    final copySourcesIntoProject = ref.watch(copySourcesIntoProjectProvider);
    final memoryBudgetMiB = ref.watch(memoryBudgetMiBProvider);
    final automaticDiscovery = ref.watch(automaticDiscoveryEnabledProvider);
    final floatingUiRemoval = ref.watch(floatingUiRemovalEnabledProvider);
    final themePreference = ref.watch(themePreferenceProvider);
    final foldersBusy =
        !watchedFolders.loaded || watchedFolders.changingFolders;
    final body = ConstrainedContent(
      maxWidth: 820,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: ListView(
        children: [
          if (!indexIsPersistent) ...[
            const SizedBox(height: 16),
            StatusBanner(
              title: strings.settingsSessionOnlyTitle,
              message: strings.settingsSessionOnlyMessage,
              icon: Icons.info_outline,
              liveRegion: false,
            ),
          ],
          if (appSettings.persistenceError != null) ...[
            const SizedBox(height: 12),
            StatusBanner(
              title: strings.settingsPersistenceProblemTitle,
              message: _settingsError(
                strings,
                _toWatchedFolderErrorCode(appSettings.persistenceErrorCode),
              ),
              icon: Icons.error_outline,
              isError: true,
            ),
          ],
          if (watchedFolders.errorMessage != null) ...[
            const SizedBox(height: 12),
            StatusBanner(
              title: strings.settingsProblemTitle,
              message: _settingsError(
                strings,
                _toWatchedFolderErrorCode(watchedFolders.errorCode),
              ),
              icon: Icons.error_outline,
              isError: true,
            ),
          ],
          SectionHeading(
            title: strings.settingsAppearanceSection,
            padding: const EdgeInsetsDirectional.fromSTEB(16, 24, 16, 8),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  strings.settingsThemeTitle,
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
                const SizedBox(height: 8),
                SegmentedButton<AppThemePreference>(
                  key: const Key('settings-theme-selector'),
                  segments: [
                    ButtonSegment(
                      value: AppThemePreference.system,
                      label: Text(strings.settingsThemeSystem),
                    ),
                    ButtonSegment(
                      value: AppThemePreference.light,
                      label: Text(strings.settingsThemeLight),
                    ),
                    ButtonSegment(
                      value: AppThemePreference.dark,
                      label: Text(strings.settingsThemeDark),
                    ),
                  ],
                  selected: {themePreference},
                  onSelectionChanged: (selection) {
                    appSettingsController.setThemePreference(selection.first);
                  },
                ),
              ],
            ),
          ),
          const Divider(),
          SectionHeading(
            title: strings.settingsStorageSection,
            padding: const EdgeInsetsDirectional.fromSTEB(16, 24, 16, 8),
          ),
          SwitchListTile(
            title: Text(strings.settingsCopySourcesTitle),
            subtitle: Text(
              !services.supports(PlatformCapability.canReferenceExternalSources)
                  ? strings.settingsCopySourcesRequired
                  : strings.settingsCopySourcesOptional,
            ),
            value: copySourcesIntoProject,
            onChanged:
                !services.supports(
                  PlatformCapability.canReferenceExternalSources,
                )
                ? null
                : (value) {
                    appSettingsController.setCopySourcesIntoProject(value);
                  },
          ),
          const Divider(),
          SectionHeading(
            title: strings.settingsWatchedFoldersSection,
            padding: const EdgeInsetsDirectional.fromSTEB(16, 24, 16, 8),
          ),
          if (!services.supports(PlatformCapability.canWatchFolders))
            ListTile(
              leading: const Icon(Icons.folder_off_outlined),
              title: Text(strings.settingsWatchingUnavailableTitle),
              subtitle: Text(strings.settingsWatchingUnavailableMessage),
            )
          else ...[
            for (final folder in watchedFolders.watchedFolders)
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(
                  folder,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: IconButton(
                  tooltip: strings.settingsStopWatchingTooltip(folder),
                  icon: const Icon(Icons.close),
                  onPressed: foldersBusy
                      ? null
                      : () => watchedFoldersController.removeWatchedFolder(
                          folder,
                        ),
                ),
              ),
            ListTile(
              leading: foldersBusy
                  ? const SizedBox.square(
                      dimension: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.create_new_folder_outlined),
              title: Text(strings.settingsAddWatchedFolderTitle),
              subtitle: Text(strings.settingsAddWatchedFolderMessage),
              enabled: !foldersBusy,
              onTap: foldersBusy
                  ? null
                  : watchedFoldersController.addWatchedFolder,
            ),
          ],
          const Divider(),
          SectionHeading(
            title: strings.settingsProcessingSection,
            padding: const EdgeInsetsDirectional.fromSTEB(16, 24, 16, 8),
          ),
          ListTile(
            title: Text(strings.settingsMemoryBudgetTitle),
            subtitle: Text(
              strings.settingsMemoryBudgetMessage(memoryBudgetMiB),
            ),
            trailing: DropdownButton<int>(
              value: memoryBudgetMiB,
              onChanged: (value) {
                if (value != null) {
                  appSettingsController.setMemoryBudgetMiB(value);
                }
              },
              items: [
                DropdownMenuItem(
                  value: 128,
                  child: Text(strings.settingsMemoryOption(128)),
                ),
                DropdownMenuItem(
                  value: 256,
                  child: Text(strings.settingsMemoryOption(256)),
                ),
                DropdownMenuItem(
                  value: 512,
                  child: Text(strings.settingsMemoryOption(512)),
                ),
                DropdownMenuItem(
                  value: 1024,
                  child: Text(strings.settingsMemoryOptionGiB),
                ),
              ],
            ),
          ),
          if (services.supports(PlatformCapability.canDiscoverScreenshots))
            SwitchListTile(
              title: Text(strings.settingsAutomaticDiscoveryTitle),
              subtitle: Text(strings.settingsAutomaticDiscoveryMessage),
              value: automaticDiscovery,
              onChanged: (value) {
                appSettingsController.setAutomaticDiscoveryEnabled(value);
              },
            ),
          SwitchListTile(
            title: Text(strings.settingsFloatingUiTitle),
            subtitle: Text(strings.settingsFloatingUiMessage),
            value: floatingUiRemoval,
            onChanged: (value) {
              appSettingsController.setFloatingUiRemovalEnabled(value);
            },
          ),
          const Divider(),
          SectionHeading(
            title: strings.settingsPrivacySection,
            padding: const EdgeInsetsDirectional.fromSTEB(16, 24, 16, 8),
          ),
          ListTile(
            leading: const Icon(Icons.offline_bolt_outlined),
            title: Text(strings.settingsOfflineTitle),
            subtitle: Text(
              strings.settingsOfflineMessage(services.platformLabel),
            ),
          ),
          ListTile(
            title: Text(strings.appTitle),
            subtitle: Text(strings.settingsVersion),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );

    if (embedded) return body;
    return AppScaffold(title: strings.settings, body: body);
  }
}

WatchedFolderErrorCode _toWatchedFolderErrorCode(String? code) =>
    switch (code) {
      'watched_folders_restore_failed' ||
      'settings_restore_failed' => WatchedFolderErrorCode.restoreFailed,
      'permission_denied' ||
      'permission_required' => WatchedFolderErrorCode.folderSelectionFailed,
      'watched_folder_save_failed' || 'watched_folder_operation_failed' =>
        WatchedFolderErrorCode.listUpdateFailed,
      'watched_folder_rollback_failed' ||
      'folder_watch_replace_failed' ||
      'folder_watch_stop_failed' => WatchedFolderErrorCode.listRollbackFailed,
      'settings_save_failed' => WatchedFolderErrorCode.saveFailed,
      'folder_watch_failed' ||
      'folder_watch_engine_unavailable' ||
      'folder_watch_cleanup_failed' ||
      'watchInotifyLimit' => WatchedFolderErrorCode.watchUnavailable,
      'folder_watch_start_failed' =>
        WatchedFolderErrorCode.folderSelectionFailed,
      _ => WatchedFolderErrorCode.unknown,
    };

String _settingsError(AppLocalizations strings, WatchedFolderErrorCode code) =>
    switch (code) {
      WatchedFolderErrorCode.restoreFailed => strings.settingsRestoreFailed,
      WatchedFolderErrorCode.folderSelectionFailed =>
        strings.settingsFolderSelectionFailed,
      WatchedFolderErrorCode.listUpdateFailed ||
      WatchedFolderErrorCode.listRollbackFailed =>
        strings.settingsFolderListUpdateFailed,
      WatchedFolderErrorCode.saveFailed => strings.settingsSaveFailed,
      WatchedFolderErrorCode.watchUnavailable =>
        strings.settingsWatchingUnavailableMessage,
      WatchedFolderErrorCode.unknown => strings.settingsOperationFailed,
    };
