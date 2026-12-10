import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

import '../../application/project_index_bootstrap.dart';
import '../../application/providers.dart';
import '../../design/tokens.dart';
import '../../design/widgets/app_scaffold.dart';
import '../composer/composer_screen.dart';
import '../manual_import/manual_import_screen.dart';
import '../settings/settings_screen.dart';
import '../shared/desktop_image_drop_region.dart';

class ProjectBrowserScreen extends ConsumerWidget {
  final bool embedded;

  const ProjectBrowserScreen({super.key, this.embedded = false});

  Future<void> _handleDroppedPaths(
    BuildContext context,
    PlatformServiceBundle services,
    List<String> paths,
  ) async {
    final importer = services.externalFileImportService;
    if (importer == null || paths.isEmpty) return;
    final strings = AppLocalizations.of(context);
    try {
      final assets = await importer.importPaths(paths);
      if (!context.mounted) {
        final temporaryPaths = [
          for (final asset in assets)
            if (asset.isTemporary) asset.localPath,
        ];
        if (temporaryPaths.isNotEmpty) {
          unawaited(
            services.temporaryAssetService
                ?.releaseTemporaryAssets(temporaryPaths)
                .catchError((Object _) => 0),
          );
        }
        return;
      }
      if (assets.isEmpty) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(strings.importDropHint)));
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ManualImportScreen(initialAssets: assets),
        ),
      );
    } on PlatformServiceException catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.composerPlatformActionFailedWithDetail(error.message),
          ),
        ),
      );
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(strings.composerDropImportFailed)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = AppLocalizations.of(context);
    final projects = ref.watch(projectListProvider);
    final indexBootstrap = ref.watch(appIndexBootstrapProvider);
    final engine = ref.watch(stitchEngineProvider);
    final services = ref.watch(platformServicesProvider);
    final body = DesktopImageDropRegion(
      enabled: services.supports(PlatformCapability.canImportDroppedFiles),
      dropTargetService: services.fileDropTargetService,
      onPaths: (paths) => _handleDroppedPaths(context, services, paths),
      child: _ProjectBrowserBody(
        projects: projects,
        indexBootstrap: indexBootstrap,
        onRetryIndex: () =>
            unawaited(ref.read(appIndexBootstrapProvider.notifier).retry()),
        engine: engine,
        strings: strings,
      ),
    );

    if (embedded) return body;
    return AppScaffold(
      title: strings.appTitle,
      showBack: false,
      actions: [
        IconButton(
          tooltip: strings.projectBrowserSettingsTooltip,
          icon: const Icon(Icons.settings_outlined),
          onPressed: () async {
            await Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
            );
          },
        ),
      ],
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const ManualImportScreen()),
          );
        },
        icon: const Icon(Icons.add),
        label: Text(strings.newProject),
      ),
      body: body,
    );
  }
}

class _ProjectBrowserBody extends StatelessWidget {
  final List<ProjectSummary> projects;
  final ProjectIndexBootstrapState indexBootstrap;
  final VoidCallback onRetryIndex;
  final StitchEngineGateway engine;
  final AppLocalizations strings;

  const _ProjectBrowserBody({
    required this.projects,
    required this.indexBootstrap,
    required this.onRetryIndex,
    required this.engine,
    required this.strings,
  });

  @override
  Widget build(BuildContext context) {
    final Widget content;
    if (projects.isEmpty) {
      content = ConstrainedContent(
        maxWidth: 760,
        child: ListView(
          children: [
            const SizedBox(height: 48),
            Center(
              child: StitcherMark(
                size: 64,
                color: Theme.of(context).colorScheme.primary,
                semanticLabel: strings.projectBrowserIconLabel,
              ),
            ),
            const SizedBox(height: 20),
            Semantics(
              header: true,
              child: Text(
                strings.projectBrowserCreateFirstTitle,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              strings.projectBrowserCreateFirstDescription,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 32),
            if (engine.availability != EngineAvailability.ready)
              StatusBanner(
                title: strings.projectBrowserEngineUnavailableTitle,
                message: strings.projectBrowserEngineUnavailableMessage,
                icon: Icons.build_circle_outlined,
                liveRegion: false,
              ),
          ],
        ),
      );
    } else {
      content = LayoutBuilder(
        builder: (context, constraints) {
          final columns = constraints.maxWidth >= StitcherBreakpoints.expanded
              ? 3
              : 1;
          if (columns == 1) {
            return ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: projects.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (context, index) =>
                  _ProjectCard(project: projects[index]),
            );
          }
          return GridView.builder(
            padding: const EdgeInsets.all(24),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: 16,
              crossAxisSpacing: 16,
              childAspectRatio: 1.7,
            ),
            itemCount: projects.length,
            itemBuilder: (context, index) =>
                _ProjectCard(project: projects[index]),
          );
        },
      );
    }

    if (indexBootstrap.phase == ProjectIndexBootstrapPhase.ready) {
      return content;
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 16, 16, 0),
          child: _ProjectIndexStatus(
            state: indexBootstrap,
            strings: strings,
            retryLabel: strings.commonRetry,
            onRetry: onRetryIndex,
          ),
        ),
        Expanded(child: content),
      ],
    );
  }
}

class _ProjectIndexStatus extends StatelessWidget {
  final ProjectIndexBootstrapState state;
  final AppLocalizations strings;
  final String retryLabel;
  final VoidCallback onRetry;

  const _ProjectIndexStatus({
    required this.state,
    required this.strings,
    required this.retryLabel,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final failed = state.phase == ProjectIndexBootstrapPhase.failed;
    final rebuilding = state.phase == ProjectIndexBootstrapPhase.rebuilding;
    return StatusBanner(
      title: failed
          ? strings.projectBrowserIndexStatusFailedTitle
          : rebuilding
          ? strings.projectBrowserIndexStatusRebuildingTitle
          : strings.projectBrowserIndexStatusLoadingTitle,
      message: failed
          ? state.errorMessage ?? strings.projectBrowserIndexStatusFailedMessage
          : rebuilding
          ? strings.projectBrowserIndexStatusRebuildingMessage
          : strings.projectBrowserIndexStatusLoadingMessage,
      icon: failed
          ? Icons.error_outline
          : rebuilding
          ? Icons.settings_backup_restore
          : Icons.hourglass_top,
      isError: failed,
      action: failed
          ? TextButton(onPressed: onRetry, child: Text(retryLabel))
          : const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
    );
  }
}

class _ProjectCard extends ConsumerStatefulWidget {
  final ProjectSummary project;

  const _ProjectCard({required this.project});

  @override
  ConsumerState<_ProjectCard> createState() => _ProjectCardState();
}

class _ProjectCardState extends ConsumerState<_ProjectCard> {
  bool _opening = false;
  bool _deleting = false;
  bool _recovered = false;
  String? _errorTitle;
  String? _errorMessage;

  Future<void> _openProject() async {
    if (_opening) return;
    final strings = AppLocalizations.of(context);
    setState(() {
      _opening = true;
      _errorTitle = null;
      _errorMessage = null;
      _recovered = false;
    });
    final engine = ref.read(stitchEngineProvider);
    ProjectDescriptor? descriptor;
    var recovered = false;
    try {
      descriptor = await engine.loadProject(widget.project.id);
    } catch (loadError) {
      if (!_shouldAttemptProjectRecovery(loadError)) {
        if (!mounted) return;
        setState(() {
          _opening = false;
          _errorTitle = strings.projectBrowserProjectRecoveryFailedTitle;
          _errorMessage = _projectLoadErrorMessage(strings, loadError);
        });
        return;
      }
      try {
        descriptor = await engine.recoverProject(widget.project.id);
        recovered = true;
      } catch (recoverError) {
        if (!mounted) return;
        setState(() {
          _opening = false;
          _errorTitle = strings.projectBrowserProjectRecoveryFailedTitle;
          _errorMessage = _projectErrorMessage(
            strings,
            recoverError,
            loadError,
          );
        });
        return;
      }
    }
    if (!mounted) return;
    late final ProjectSummary opened;
    try {
      opened = await ref
          .read(projectListProvider.notifier)
          .markOpened(widget.project);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _opening = false;
        _errorTitle = strings.projectBrowserProjectRecoveryFailedTitle;
        _errorMessage = _projectLoadErrorMessage(strings, error);
      });
      return;
    }
    if (!mounted) return;
    setState(() {
      _opening = false;
      _recovered = recovered;
    });
    ref.read(currentProjectProvider.notifier).state = opened;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ComposerScreen(
          project: opened,
          descriptor: descriptor,
          recoveredFromBackup: recovered,
        ),
      ),
    );
  }

  Future<void> _deleteProject() async {
    if (_opening || _deleting) return;
    final strings = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings.projectBrowserDeleteTitle),
        content: Text(
          strings.projectBrowserDeleteMessage(widget.project.displayName),
        ),
        actions: [
          TextButton(
            key: const Key('project-browser-delete-cancel'),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          FilledButton(
            key: const Key('project-browser-delete-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(strings.projectBrowserDeleteAction),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _deleting = true;
      _errorTitle = null;
      _errorMessage = null;
      _recovered = false;
    });
    try {
      final engine = ref.read(stitchEngineProvider);
      await engine.deleteProject(widget.project.id);
      if (!mounted) return;
      await ref.read(projectListProvider.notifier).remove(widget.project.id);
      if (!mounted) return;
      if (ref.read(currentProjectProvider)?.id == widget.project.id) {
        ref.read(currentProjectProvider.notifier).state = null;
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _errorTitle = strings.projectBrowserDeleteFailedTitle;
        _errorMessage = _projectActionErrorMessage(strings, error);
      });
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final project = widget.project;
    final strings = AppLocalizations.of(context);
    final opened = _localizedOpenedAt(context, project.lastOpenedAtUtc);
    final busy = _opening || _deleting;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          if (_errorMessage case final String message)
            Padding(
              padding: const EdgeInsets.all(8),
              child: StatusBanner(
                title:
                    _errorTitle ??
                    strings.projectBrowserProjectRecoveryFailedTitle,
                message: message,
                icon: Icons.error_outline,
                isError: true,
              ),
            ),
          if (_recovered)
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(8, 8, 8, 0),
              child: StatusBanner(
                title: strings.projectBrowserRecoveredTitle,
                message: strings.projectBrowserRecoveredMessage,
                icon: Icons.restore,
              ),
            ),
          Row(
            children: [
              Expanded(
                child: Semantics(
                  button: true,
                  enabled: !busy,
                  label: strings.projectBrowserOpenProjectLabel(
                    project.displayName,
                  ),
                  child: InkWell(
                    key: Key('project-browser-project:${project.id}'),
                    onTap: busy ? null : _openProject,
                    child: Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        16,
                        16,
                        8,
                        16,
                      ),
                      child: Row(
                        children: [
                          _ProjectThumbnail(project: project, strings: strings),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  project.displayName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(
                                    context,
                                  ).textTheme.titleMedium,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  strings.projectBrowserProjectMeta(
                                    project.sourceCount,
                                    opened,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.onSurfaceVariant,
                                      ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          const ExcludeSemantics(
                            child: Icon(Icons.chevron_right),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 8),
                child: busy
                    ? const SizedBox.square(
                        dimension: 48,
                        child: Center(
                          child: SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      )
                    : IconButton(
                        key: Key('project-browser-delete:${project.id}'),
                        tooltip: strings.projectBrowserDeleteTooltip,
                        onPressed: _deleteProject,
                        icon: const Icon(Icons.delete_outline),
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ProjectThumbnail extends StatelessWidget {
  final ProjectSummary project;
  final AppLocalizations strings;

  const _ProjectThumbnail({required this.project, required this.strings});

  @override
  Widget build(BuildContext context) {
    final path = project.thumbnailPath;
    if (path == null || path.isEmpty) {
      return CircleAvatar(
        radius: 28,
        child: Text(strings.commonNumber(project.sourceCount)),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(StitcherTokens.radiusControl),
      child: Image.file(
        File(path),
        width: 56,
        height: 56,
        fit: BoxFit.cover,
        cacheWidth: 112,
        errorBuilder: (context, error, stackTrace) => CircleAvatar(
          radius: 28,
          child: Text(strings.commonNumber(project.sourceCount)),
        ),
      ),
    );
  }
}

String _projectErrorMessage(
  AppLocalizations strings,
  Object recoverError,
  Object loadError,
) {
  final detail = switch (recoverError) {
    StitchEngineException error => error.message,
    EngineUnavailableException error => error.message,
    _ => null,
  };
  if (detail != null && detail.isNotEmpty) return detail;
  return _projectLoadErrorMessage(strings, loadError);
}

String _projectLoadErrorMessage(AppLocalizations strings, Object loadError) {
  return switch (loadError) {
    StitchEngineException error => error.message,
    EngineUnavailableException error => error.message,
    _ => strings.projectBrowserOpenFailedMessage,
  };
}

String _projectActionErrorMessage(AppLocalizations strings, Object error) {
  return switch (error) {
    StitchEngineException error => error.message,
    EngineUnavailableException error => error.message,
    _ => strings.projectBrowserDeleteFailedMessage,
  };
}

bool _shouldAttemptProjectRecovery(Object loadError) {
  return loadError is StitchEngineException &&
      loadError.recoverable &&
      (loadError.code == 'projectPrimaryMissing' ||
          loadError.code == 'projectPrimaryCorrupt');
}

/// Locale-aware "last opened" timestamp (short date + local time).
String _localizedOpenedAt(BuildContext context, DateTime lastOpenedAtUtc) {
  final locale = AppLocalizations.of(context).localeName;
  final local = lastOpenedAtUtc.toLocal();
  return DateFormat.yMMMd(locale).add_Hm().format(local);
}
