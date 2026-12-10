import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

import '../../application/operation_consumer.dart';
import '../../application/providers.dart';
import '../../design/tokens.dart';
import '../manual_import/manual_import_screen.dart';
import 'tools_runtime_config_dialog.dart';

const _cloudSyncEndpointSettingKey = 'cloudSyncEndpoint';
const _pluginCatalogEndpointSettingKey = 'pluginCatalogEndpoint';

/// Capability-aware home for the expanded platform services.
///
/// The screen intentionally keeps the services small and file-oriented. A
/// capture or browser result is a temporary file; OCR returns bounded text
/// boxes; sync and plugin clients stream files. Full-resolution pixels never
/// enter this widget state.
class AdvancedToolsScreen extends ConsumerStatefulWidget {
  final bool embedded;

  const AdvancedToolsScreen({super.key, this.embedded = false});

  @override
  ConsumerState<AdvancedToolsScreen> createState() =>
      _AdvancedToolsScreenState();
}

class _AdvancedToolsScreenState extends ConsumerState<AdvancedToolsScreen> {
  final _webUrlController = TextEditingController(text: 'https://example.com');
  final Set<String> _handedOffPaths = {};
  final Set<ServiceCancellationToken> _activeTokens = {};
  LiveCaptureHandle? _captureHandle;
  CapturedMedia? _lastCapture;
  CapturedMedia? _lastWebCapture;
  TemporaryAssetService? _temporaryAssetService;
  OcrResult? _lastOcr;
  List<String> _ocrLanguages = const ['eng'];
  String _selectedOcrLanguage = 'eng';
  int _ocrLoadGeneration = 0;
  MockupFitMode _mockupFitMode = MockupFitMode.coverTop;
  MockupExportReceipt? _lastMockupExport;
  OperationConsumer<MockupOperationUpdate>? _mockupExportConsumer;
  OperationStatus? _mockupExportStatus;
  List<PluginManifest> _plugins = const [];
  List<InstalledPlugin> _installedPlugins = const [];
  int _pluginLoadGeneration = 0;
  int _handoffCounter = 0;
  bool _busy = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    final services = ref.read(platformServicesProvider);
    unawaited(_loadOcrLanguages(services.ocrService));
    unawaited(_loadInstalledPlugins(services.pluginCatalogService));
  }

  @override
  void dispose() {
    for (final token in _activeTokens) {
      token.cancel();
    }
    _activeTokens.clear();
    final mockupConsumer = _mockupExportConsumer;
    _mockupExportConsumer = null;
    if (mockupConsumer != null) {
      unawaited(mockupConsumer.cancel().catchError((Object _) {}));
    }
    _webUrlController.dispose();
    final handle = _captureHandle;
    if (handle != null) {
      unawaited(handle.cancel().catchError((Object _) {}));
    }
    final temporaryService = _temporaryAssetService;
    if (temporaryService != null) {
      unawaited(_releaseTemporaryMedia(temporaryService, _lastCapture));
      unawaited(_releaseTemporaryMedia(temporaryService, _lastWebCapture));
    }
    super.dispose();
  }

  Future<void> _loadOcrLanguages(OcrService? service) async {
    final generation = ++_ocrLoadGeneration;
    if (service == null || !service.isAvailable) {
      if (!mounted || generation != _ocrLoadGeneration) return;
      setState(() {
        _ocrLanguages = const ['eng'];
        _selectedOcrLanguage = 'eng';
      });
      return;
    }
    try {
      final available = await service.listAvailableLanguages();
      if (!mounted || generation != _ocrLoadGeneration) return;
      final normalized = <String>[
        for (final lang in available)
          if (lang.trim().isNotEmpty) lang.trim(),
      ];
      final languages = normalized.isEmpty
          ? const ['eng']
          : List<String>.unmodifiable(normalized.toSet());
      setState(() {
        _ocrLanguages = languages;
        if (!languages.contains(_selectedOcrLanguage)) {
          _selectedOcrLanguage = languages.first;
        }
      });
    } catch (_) {
      if (!mounted || generation != _ocrLoadGeneration) return;
      setState(() {
        _ocrLanguages = const ['eng'];
        _selectedOcrLanguage = 'eng';
      });
    }
  }

  Future<void> _loadInstalledPlugins(PluginCatalogService? service) async {
    final generation = ++_pluginLoadGeneration;
    if (service == null) {
      if (!mounted || generation != _pluginLoadGeneration) return;
      setState(() => _installedPlugins = const []);
      return;
    }
    try {
      final installed = await service.listInstalled();
      if (!mounted || generation != _pluginLoadGeneration) return;
      setState(
        () => _installedPlugins = List<InstalledPlugin>.unmodifiable(installed),
      );
    } catch (_) {
      if (!mounted || generation != _pluginLoadGeneration) return;
      setState(() => _installedPlugins = const []);
    }
  }

  Future<T> _withCancellationToken<T>(
    Future<T> Function(ServiceCancellationToken token) work,
  ) async {
    final token = ServiceCancellationToken();
    _activeTokens.add(token);
    try {
      return await work(token);
    } finally {
      _activeTokens.remove(token);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final services = ref.watch(platformServicesProvider);
    ref.listen<PlatformServiceBundle>(platformServicesProvider, (
      previous,
      next,
    ) {
      if (!identical(previous?.ocrService, next.ocrService)) {
        unawaited(_loadOcrLanguages(next.ocrService));
      }
      if (!identical(
        previous?.pluginCatalogService,
        next.pluginCatalogService,
      )) {
        unawaited(_loadInstalledPlugins(next.pluginCatalogService));
      }
    });
    _temporaryAssetService = services.temporaryAssetService;

    final body = LayoutBuilder(
      builder: (context, constraints) {
        final expanded = constraints.maxWidth >= StitcherBreakpoints.expanded;
        final captureCard = _captureCard(context, strings, services);
        final webCaptureCard = _webCaptureCard(context, strings, services);
        final ocrCard = _ocrCard(context, strings, services);
        final mockupCard = _mockupCard(context, strings, services);
        final syncCard = _syncCard(context, strings, services);
        final pluginCard = _pluginCard(context, strings, services);

        return SingleChildScrollView(
          child: ConstrainedContent(
            maxWidth: StitcherBreakpoints.maxContentWidth,
            padding: const EdgeInsetsDirectional.fromSTEB(16, 16, 16, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    strings.advancedToolsTitle,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  strings.advancedToolsDescription,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                if (_errorMessage case final String error) ...[
                  const SizedBox(height: 16),
                  StatusBanner(
                    key: const Key('tools-error-banner'),
                    title: strings.advancedToolsErrorBannerTitle,
                    message: error,
                    icon: Icons.error_outline,
                    isError: true,
                    action: IconButton(
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).closeButtonTooltip,
                      onPressed: () => setState(() => _errorMessage = null),
                      icon: const Icon(Icons.close),
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                if (expanded) ...[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: captureCard),
                      const SizedBox(width: 12),
                      Expanded(child: webCaptureCard),
                    ],
                  ),
                  const SizedBox(height: 12),
                  mockupCard,
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: ocrCard),
                      const SizedBox(width: 12),
                      Expanded(child: syncCard),
                    ],
                  ),
                  const SizedBox(height: 12),
                  pluginCard,
                ] else ...[
                  captureCard,
                  const SizedBox(height: 12),
                  webCaptureCard,
                  const SizedBox(height: 12),
                  ocrCard,
                  const SizedBox(height: 12),
                  mockupCard,
                  const SizedBox(height: 12),
                  syncCard,
                  const SizedBox(height: 12),
                  pluginCard,
                ],
              ],
            ),
          ),
        );
      },
    );

    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(title: Text(strings.tools)),
      body: body,
    );
  }

  Widget _captureCard(
    BuildContext context,
    AppLocalizations strings,
    PlatformServiceBundle services,
  ) {
    final available = services.supports(PlatformCapability.canLiveCapture);
    final handle = _captureHandle;
    return _ToolCard(
      title: strings.advancedToolsCaptureTitle,
      message: strings.advancedToolsCaptureMessage,
      icon: Icons.screen_share_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!available)
            Text(
              strings.advancedToolsUnavailable(
                strings.advancedToolsCaptureTitle,
              ),
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            )
          else
            FilledButton.icon(
              onPressed: _busy
                  ? null
                  : handle == null
                  ? () => _startCapture(services)
                  : () => _stopCapture(services),
              icon: Icon(
                handle == null ? Icons.fiber_manual_record : Icons.stop,
              ),
              label: Text(
                handle == null
                    ? strings.advancedToolsStartCapture
                    : strings.advancedToolsStopCapture,
              ),
            ),
          if (_lastCapture case final media?) ...[
            const SizedBox(height: 8),
            SelectableText(
              strings.advancedToolsCaptureSaved(media.displayName),
            ),
            SelectableText(media.localPath),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('tools-import-capture-button'),
              onPressed: _busy
                  ? null
                  : () => _importCapturedVideo(services, media),
              icon: const Icon(Icons.playlist_add_outlined),
              label: Text(strings.advancedToolsImportRecording),
            ),
          ],
        ],
      ),
    );
  }

  Widget _webCaptureCard(
    BuildContext context,
    AppLocalizations strings,
    PlatformServiceBundle services,
  ) {
    final available = services.supports(PlatformCapability.canCaptureWebPages);
    return _ToolCard(
      title: strings.advancedToolsWebTitle,
      message: strings.advancedToolsWebMessage,
      icon: Icons.language_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _webUrlController,
            enabled: available && !_busy,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: strings.advancedToolsWebUrlLabel,
              hintText: strings.advancedToolsWebUrlHint,
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              onPressed: !available || _busy
                  ? null
                  : () => _captureWebPage(services),
              icon: const Icon(Icons.camera_alt_outlined),
              label: Text(strings.advancedToolsCapturePage),
            ),
          ),
          if (!available)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(top: 8),
                child: Text(
                  strings.advancedToolsUnavailable(
                    strings.advancedToolsWebTitle,
                  ),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          if (_lastWebCapture case final media?)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(top: 8),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SelectableText(media.localPath),
                    OutlinedButton.icon(
                      key: const Key('tools-import-web-capture-button'),
                      onPressed: _busy
                          ? null
                          : () => _importWebCapture(services, media),
                      icon: const Icon(Icons.add_photo_alternate_outlined),
                      label: Text(strings.advancedToolsImportIntoStitcher),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _ocrCard(
    BuildContext context,
    AppLocalizations strings,
    PlatformServiceBundle services,
  ) {
    final available = services.supports(PlatformCapability.canOcr);
    final selectedLanguage = _ocrLanguages.contains(_selectedOcrLanguage)
        ? _selectedOcrLanguage
        : _ocrLanguages.first;
    return _ToolCard(
      title: strings.advancedToolsOcrTitle,
      message: strings.advancedToolsOcrMessage,
      icon: Icons.text_fields_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (available) ...[
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 260),
              child: KeyedSubtree(
                key: ValueKey('ocr-langs:${_ocrLanguages.join(',')}'),
                child: DropdownButtonFormField<String>(
                  key: const Key('ocr-language-selector'),
                  initialValue: selectedLanguage,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: strings.advancedToolsOcrLanguageLabel,
                  ),
                  items: [
                    for (final language in _ocrLanguages)
                      DropdownMenuItem<String>(
                        value: language,
                        child: Text(language),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) {
                          if (value != null) {
                            setState(() => _selectedOcrLanguage = value);
                          }
                        },
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          FilledButton.icon(
            onPressed: !available || _busy ? null : () => _runOcr(services),
            icon: const Icon(Icons.document_scanner_outlined),
            label: Text(strings.advancedToolsRunOcr),
          ),
          if (!available)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 8),
              child: Text(
                strings.advancedToolsUnavailable(strings.advancedToolsOcrTitle),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          if (_lastOcr case final result? when result.text.isNotEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    strings.advancedToolsOcrResultLine(
                      strings.advancedToolsOcrResult,
                      result.text,
                    ),
                  ),
                  const SizedBox(height: 4),
                  TextButton.icon(
                    onPressed: _busy
                        ? null
                        : () async {
                            await _copyOcrText(result.text);
                            if (mounted) {
                              _showMessage(strings.advancedToolsCopied);
                            }
                          },
                    icon: const Icon(Icons.copy_outlined),
                    label: Text(strings.advancedToolsCopyText),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _mockupCard(
    BuildContext context,
    AppLocalizations strings,
    PlatformServiceBundle services,
  ) {
    final catalog = services.deviceMockupCatalogService;
    final available = services.supports(PlatformCapability.canUseDeviceMockups);
    final project = ref.watch(currentProjectProvider);
    final engine = ref.watch(stitchEngineProvider);
    final colors = Theme.of(context).colorScheme;
    final destinationAvailable = services.exportDestinationService != null;
    final canPreview =
        project != null && engine.availability == EngineAvailability.ready;
    final canExport = canPreview && destinationAvailable && !_busy;
    final hint = project == null
        ? strings.advancedToolsMockupOpenProjectHint
        : engine.availability != EngineAvailability.ready
        ? strings.advancedToolsMockupRequiresEngine
        : !destinationAvailable
        ? strings.advancedToolsMockupDestinationUnavailable
        : null;
    return _ToolCard(
      title: strings.advancedToolsMockupsTitle,
      message: strings.advancedToolsMockupsMessage,
      icon: Icons.devices_other_outlined,
      child: !available || catalog == null
          ? Text(
              strings.advancedToolsUnavailable(
                strings.advancedToolsMockupsTitle,
              ),
              style: TextStyle(color: colors.onSurfaceVariant),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SegmentedButton<MockupFitMode>(
                  key: const Key('mockup-fit-mode-selector'),
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment<MockupFitMode>(
                      value: MockupFitMode.coverTop,
                      label: Text(strings.advancedToolsMockupFitCoverTop),
                    ),
                    ButtonSegment<MockupFitMode>(
                      value: MockupFitMode.cover,
                      label: Text(strings.advancedToolsMockupFitCover),
                    ),
                    ButtonSegment<MockupFitMode>(
                      value: MockupFitMode.contain,
                      label: Text(strings.advancedToolsMockupFitContain),
                    ),
                  ],
                  selected: {_mockupFitMode},
                  onSelectionChanged: _busy
                      ? null
                      : (selection) {
                          setState(() => _mockupFitMode = selection.first);
                        },
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    for (final definition in catalog.definitions)
                      SizedBox(
                        width: 210,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(
                              StitcherTokens.radiusControl,
                            ),
                            border: Border.all(color: colors.outline),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(
                              StitcherTokens.radiusControl,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                  height: 136,
                                  width: double.infinity,
                                  child: _MockupPreviewTile(
                                    definition: definition,
                                    projectId: canPreview ? project.id : null,
                                    fitMode: _mockupFitMode,
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        definition.label,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.titleSmall,
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        strings.advancedToolsMockupBounds(
                                          definition.screenWidth.round(),
                                          definition.screenHeight.round(),
                                        ),
                                        style: StitcherTypography.tabular(
                                          Theme.of(
                                            context,
                                          ).textTheme.bodySmall?.copyWith(
                                            color: colors.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      SizedBox(
                                        width: double.infinity,
                                        child: OutlinedButton.icon(
                                          key: Key(
                                            'mockup-export-${definition.id}',
                                          ),
                                          onPressed: canExport
                                              ? () => _exportMockup(
                                                  services,
                                                  project,
                                                  definition,
                                                )
                                              : null,
                                          icon: const Icon(
                                            Icons.download_outlined,
                                          ),
                                          label: Text(
                                            strings.advancedToolsMockupExport,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                if (_mockupExportStatus case final status?) ...[
                  const SizedBox(height: 12),
                  Semantics(
                    liveRegion: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                status.message.isEmpty
                                    ? strings.advancedToolsMockupExporting
                                    : status.message,
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton(
                              key: const Key('mockup-export-cancel-button'),
                              onPressed: _cancelMockupExport,
                              child: Text(
                                strings.advancedToolsMockupCancelExport,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        LinearProgressIndicator(value: status.progress),
                      ],
                    ),
                  ),
                ],
                if (hint != null) ...[
                  const SizedBox(height: 8),
                  Text(hint, style: TextStyle(color: colors.onSurfaceVariant)),
                ],
                if (_lastMockupExport case final receipt?) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SelectableText(
                        strings.advancedToolsMockupExported(
                          receipt.width,
                          receipt.height,
                          receipt.outputPath,
                        ),
                      ),
                      if (services.supports(
                            PlatformCapability.canOpenContainingFolder,
                          ) &&
                          services.openLocationService != null)
                        OutlinedButton.icon(
                          key: const Key('mockup-open-folder-button'),
                          onPressed: _busy
                              ? null
                              : () => _openMockupFolder(
                                  services,
                                  receipt.outputPath,
                                ),
                          icon: const Icon(Icons.folder_open_outlined),
                          label: Text(strings.advancedToolsOpenFolder),
                        ),
                    ],
                  ),
                ],
              ],
            ),
    );
  }

  Widget _syncCard(
    BuildContext context,
    AppLocalizations strings,
    PlatformServiceBundle services,
  ) {
    final available = services.supports(PlatformCapability.canCloudSync);
    final project = ref.watch(currentProjectProvider);
    final service = services.cloudSyncService;
    final configurable = service is ConfigurableProjectCloudSyncService
        ? service
        : null;
    final configuredEndpoint = configurable?.configuredEndpoint;
    final message = !available
        ? (configurable != null
              ? strings.advancedToolsCloudConfigureHint
              : strings.advancedToolsUnavailable(
                  strings.advancedToolsCloudTitle,
                ))
        : project != null
        ? project.displayName
        : strings.advancedToolsCloudNeedsProjectHint;
    return _ToolCard(
      title: strings.advancedToolsCloudTitle,
      message: message,
      icon: Icons.cloud_sync_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (configuredEndpoint != null) ...[
            SelectableText(
              strings.advancedToolsConfiguredEndpoint(
                _redactEndpoint(configuredEndpoint),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: !available || project == null || _busy
                    ? null
                    : () => _syncProject(services, project, upload: true),
                child: Text(strings.advancedToolsPush),
              ),
              OutlinedButton(
                onPressed: !available || project == null || _busy
                    ? null
                    : () => _syncProject(services, project, upload: false),
                child: Text(strings.advancedToolsPull),
              ),
              if (configurable != null)
                OutlinedButton(
                  key: const Key('cloud-sync-configure-button'),
                  onPressed: _busy
                      ? null
                      : () => _configureCloudSync(configurable),
                  child: Text(strings.advancedToolsConfigure),
                ),
              if (configurable != null && configurable.isConfigured)
                TextButton(
                  key: const Key('cloud-sync-clear-button'),
                  onPressed: _busy ? null : () => _clearCloudSync(configurable),
                  child: Text(strings.advancedToolsClearConfiguration),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pluginCard(
    BuildContext context,
    AppLocalizations strings,
    PlatformServiceBundle services,
  ) {
    final available = services.supports(PlatformCapability.canInstallPlugins);
    final service = services.pluginCatalogService;
    final configurable = service is ConfigurablePluginCatalogService
        ? service
        : null;
    final configuredUri = configurable?.configuredCatalogUri;
    final message = available
        ? strings.advancedToolsPluginsAvailable(_plugins.length)
        : configurable != null
        ? strings.advancedToolsPluginsConfigureHint
        : strings.advancedToolsUnavailable(strings.advancedToolsPluginsTitle);
    return _ToolCard(
      title: strings.advancedToolsPluginsTitle,
      message: message,
      icon: Icons.extension_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (configuredUri != null) ...[
            SelectableText(
              strings.advancedToolsConfiguredEndpoint(
                _redactEndpoint(configuredUri),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: !available || _busy
                    ? null
                    : () => _discoverPlugins(services),
                icon: const Icon(Icons.refresh),
                label: Text(strings.advancedToolsDiscover),
              ),
              if (configurable != null)
                OutlinedButton(
                  key: const Key('plugin-catalog-configure-button'),
                  onPressed: _busy
                      ? null
                      : () => _configurePluginCatalog(configurable),
                  child: Text(strings.advancedToolsConfigure),
                ),
              if (configurable != null && configurable.isConfigured)
                TextButton(
                  key: const Key('plugin-catalog-clear-button'),
                  onPressed: _busy
                      ? null
                      : () => _clearPluginCatalog(configurable),
                  child: Text(strings.advancedToolsClearConfiguration),
                ),
            ],
          ),
          if (_installedPlugins.isNotEmpty) ...[
            const SizedBox(height: 12),
            SectionHeading(
              title: strings.advancedToolsPluginsInstalledTitle,
              padding: const EdgeInsetsDirectional.fromSTEB(0, 4, 0, 4),
            ),
            for (final installed in _installedPlugins)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  '${installed.manifest.name} ${installed.manifest.version}',
                ),
                subtitle: Text(installed.manifest.id),
                trailing: IconButton(
                  key: Key('plugin-uninstall-${installed.manifest.id}'),
                  icon: const Icon(Icons.delete_outline),
                  color: Theme.of(context).colorScheme.error,
                  tooltip: strings.advancedToolsPluginUninstallTooltip(
                    installed.manifest.name,
                  ),
                  onPressed: _busy || service == null
                      ? null
                      : () => _uninstallPlugin(services, installed),
                ),
              ),
          ],
          for (final plugin in _plugins)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('${plugin.name} ${plugin.version}'),
              subtitle: Text(plugin.id),
              trailing: IconButton(
                icon: const Icon(Icons.download_outlined),
                tooltip: strings.advancedToolsInstall(plugin.name),
                onPressed: !available || _busy
                    ? null
                    : () => _installPlugin(services, plugin),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _startCapture(PlatformServiceBundle services) async {
    final service = services.liveCaptureService;
    if (service == null) return;
    await _whileBusy(() async {
      try {
        final handle = await service.start(
          options: const LiveCaptureOptions(
            maxDuration: Duration(minutes: 5),
            maxWidth: 1920,
            maxHeight: 1080,
          ),
        );
        if (mounted) setState(() => _captureHandle = handle);
      } on PlatformServiceException catch (error) {
        _showError(error);
      } catch (error) {
        _showErrorMessage(error.toString());
      }
    });
  }

  Future<void> _stopCapture(PlatformServiceBundle services) async {
    final handle = _captureHandle;
    if (handle == null) return;
    await _whileBusy(() async {
      try {
        final media = await handle.stop();
        if (!mounted) {
          await _releaseTemporaryMedia(services.temporaryAssetService, media);
          return;
        }
        await _releaseTemporaryMedia(
          services.temporaryAssetService,
          _lastCapture,
        );
        if (!mounted) return;
        setState(() {
          _captureHandle = null;
          _lastCapture = media;
        });
        _showMessage(
          AppLocalizations.of(
            context,
          ).advancedToolsCaptureSaved(media.displayName),
        );
      } on PlatformServiceException catch (error) {
        if (mounted) setState(() => _captureHandle = null);
        _showError(error);
      } catch (error) {
        if (mounted) setState(() => _captureHandle = null);
        _showErrorMessage(error.toString());
      }
    });
  }

  Future<void> _importCapturedVideo(
    PlatformServiceBundle services,
    CapturedMedia media,
  ) async {
    setState(() {
      _lastCapture = null;
      _handedOffPaths.add(media.localPath);
    });
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ManualImportScreen(
          initialVideoPath: media.localPath,
          initialVideoIsTemporary: media.isTemporary,
        ),
      ),
    );
  }

  Future<void> _captureWebPage(PlatformServiceBundle services) async {
    final service = services.webPageCaptureService;
    if (service == null) return;
    final rawUrl = _webUrlController.text.trim();
    final uri = Uri.tryParse(rawUrl);
    if (rawUrl.isEmpty || uri == null || !uri.hasScheme || uri.host.isEmpty) {
      _showErrorMessage(
        AppLocalizations.of(context).advancedToolsConfigInvalidUrl,
      );
      return;
    }
    await _whileBusy(() async {
      try {
        final media = await _withCancellationToken(
          (token) => service.capture(uri, cancellationToken: token),
        );
        if (!mounted) {
          await _releaseTemporaryMedia(services.temporaryAssetService, media);
          return;
        }
        await _releaseTemporaryMedia(
          services.temporaryAssetService,
          _lastWebCapture,
        );
        if (!mounted) return;
        setState(() => _lastWebCapture = media);
      } on PlatformServiceException catch (error) {
        _showError(error);
      } catch (error) {
        _showErrorMessage(error.toString());
      }
    });
  }

  Future<void> _importWebCapture(
    PlatformServiceBundle services,
    CapturedMedia media,
  ) async {
    int? byteLength;
    try {
      final file = File(media.localPath);
      if (file.existsSync()) {
        byteLength = file.lengthSync();
      }
    } on FileSystemException {
      byteLength = null;
    }
    final asset = PlatformAsset(
      id: 'web-capture-${media.capturedAtUtc.microsecondsSinceEpoch}-${_handoffCounter++}',
      displayName: media.displayName,
      localPath: media.localPath,
      originalReference: media.localPath,
      capturedAtUtc: media.capturedAtUtc,
      byteLength: byteLength,
      mimeType: media.mimeType,
      sourcePlatform: services.platform,
      isTemporary: media.isTemporary,
    );
    setState(() {
      _lastWebCapture = null;
      _handedOffPaths.add(media.localPath);
    });
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ManualImportScreen(initialAssets: [asset]),
      ),
    );
  }

  void _cancelMockupExport() {
    final consumer = _mockupExportConsumer;
    if (consumer == null) return;
    unawaited(consumer.cancel().catchError((Object _) {}));
  }

  Future<void> _exportMockup(
    PlatformServiceBundle services,
    ProjectSummary project,
    DeviceMockupDefinition definition,
  ) async {
    final destinationService = services.exportDestinationService;
    final engine = ref.read(stitchEngineProvider);
    if (destinationService == null ||
        engine.availability != EngineAvailability.ready) {
      return;
    }
    await _whileBusy(() async {
      try {
        final destination = await destinationService.selectExportPath(
          suggestedName: '${project.displayName}-${definition.id}',
          extension: 'png',
        );
        if (destination == null || !mounted) return;
        MockupExportReceipt? terminalReceipt;
        final consumer = OperationConsumer<MockupOperationUpdate>(
          stream: engine.exportProjectMockup(
            project.id,
            mockupId: definition.id,
            outputPath: destination,
            fitMode: _mockupFitMode,
            includeAnnotations: true,
            memoryBudgetMiB: ref.read(memoryBudgetMiBProvider),
          ),
          cancelOperation: engine.cancelOperation,
          statusOf: (update) => update.status,
          onValue: (update) {
            if (update.receipt != null) {
              terminalReceipt = update.receipt;
            }
          },
          onStatus: (status) {
            if (mounted) {
              setState(() => _mockupExportStatus = status);
            }
          },
          incompleteCode: 'mockup_export_incomplete',
          incompleteMessage: 'Mockup export ended without a result.',
          commitWins: true,
        );
        _mockupExportConsumer = consumer;
        if (mounted) {
          setState(
            () => _mockupExportStatus = const OperationStatus(
              phase: OperationPhase.queued,
            ),
          );
        }
        try {
          await consumer.future;
        } finally {
          if (identical(_mockupExportConsumer, consumer)) {
            _mockupExportConsumer = null;
          }
          if (mounted) {
            setState(() => _mockupExportStatus = null);
          }
        }
        var receipt = terminalReceipt;
        if (receipt == null) {
          throw const StitchEngineException(
            code: 'mockup_export_incomplete',
            message: 'Mockup export completed without a receipt.',
            recoverable: true,
          );
        }
        if (services.supports(PlatformCapability.requiresExportFinalization)) {
          final finalizedPath = await destinationService.finalizeEngineOutput(
            receipt.outputPath,
          );
          receipt = MockupExportReceipt(
            outputPath: finalizedPath,
            width: receipt.width,
            height: receipt.height,
            mockupId: receipt.mockupId,
          );
        }
        if (!mounted) return;
        setState(() => _lastMockupExport = receipt);
        _showMessage(
          AppLocalizations.of(context).advancedToolsMockupExported(
            receipt.width,
            receipt.height,
            receipt.outputPath,
          ),
        );
      } on PlatformServiceException catch (error) {
        _showError(error);
      } on StitchEngineException catch (error) {
        if (!mounted) return;
        if (error.code == 'operation_cancelled') {
          _showMessage(
            AppLocalizations.of(context).advancedToolsMockupExportCancelled,
          );
        } else {
          _showErrorMessage(error.message);
        }
      } on EngineUnavailableException catch (error) {
        _showErrorMessage(error.message);
      } catch (error) {
        _showErrorMessage(error.toString());
      }
    });
  }

  Future<void> _openMockupFolder(
    PlatformServiceBundle services,
    String path,
  ) async {
    final openLocation = services.openLocationService;
    if (openLocation == null) return;
    try {
      await openLocation.openContainingFolder(path);
    } on PlatformServiceException catch (error) {
      _showError(error);
    } catch (error) {
      _showErrorMessage(error.toString());
    }
  }

  Future<String?> _readSavedEndpoint(String settingKey) async {
    try {
      final saved = await ref
          .read(appIndexRepositoryProvider)
          .readSetting(settingKey);
      if (saved is String && saved.trim().isNotEmpty) {
        return saved.trim();
      }
    } catch (_) {
      // Saved endpoint prefill is best effort.
    }
    return null;
  }

  Future<void> _writeSavedEndpoint(String settingKey, String? endpoint) async {
    try {
      await ref
          .read(appIndexRepositoryProvider)
          .writeSetting(settingKey, endpoint);
    } catch (_) {
      // Endpoint persistence is best effort and never stores credentials.
    }
  }

  Future<void> _configureCloudSync(
    ConfigurableProjectCloudSyncService configurable,
  ) async {
    final initialEndpoint =
        configurable.configuredEndpoint?.toString() ??
        await _readSavedEndpoint(_cloudSyncEndpointSettingKey);
    if (!mounted) return;
    final strings = AppLocalizations.of(context);
    final configuredUri = await showToolsEndpointConfigDialog(
      context: context,
      title: strings.advancedToolsCloudConfigTitle,
      description: strings.advancedToolsCloudConfigDescription,
      endpointLabel: strings.advancedToolsCloudEndpointLabel,
      tokenLabel: strings.advancedToolsBearerTokenLabel,
      tokenHelper: strings.advancedToolsBearerTokenHelper,
      initialEndpoint: initialEndpoint,
      onConfigure: (uri, token) =>
          configurable.configure(endpoint: uri, bearerToken: token),
    );
    if (configuredUri == null || !mounted) return;
    setState(() => _errorMessage = null);
    await _writeSavedEndpoint(
      _cloudSyncEndpointSettingKey,
      configuredUri.toString(),
    );
  }

  Future<void> _clearCloudSync(
    ConfigurableProjectCloudSyncService configurable,
  ) async {
    configurable.clearConfiguration();
    setState(() => _errorMessage = null);
    await _writeSavedEndpoint(_cloudSyncEndpointSettingKey, null);
  }

  Future<void> _configurePluginCatalog(
    ConfigurablePluginCatalogService configurable,
  ) async {
    final initialEndpoint =
        configurable.configuredCatalogUri?.toString() ??
        await _readSavedEndpoint(_pluginCatalogEndpointSettingKey);
    if (!mounted) return;
    final strings = AppLocalizations.of(context);
    final configuredUri = await showToolsEndpointConfigDialog(
      context: context,
      title: strings.advancedToolsPluginsConfigTitle,
      description: strings.advancedToolsPluginsConfigDescription,
      endpointLabel: strings.advancedToolsPluginsEndpointLabel,
      tokenLabel: strings.advancedToolsBearerTokenLabel,
      tokenHelper: strings.advancedToolsBearerTokenHelper,
      initialEndpoint: initialEndpoint,
      onConfigure: (uri, token) =>
          configurable.configure(catalogUri: uri, bearerToken: token),
    );
    if (configuredUri == null || !mounted) return;
    setState(() => _errorMessage = null);
    await _writeSavedEndpoint(
      _pluginCatalogEndpointSettingKey,
      configuredUri.toString(),
    );
  }

  Future<void> _clearPluginCatalog(
    ConfigurablePluginCatalogService configurable,
  ) async {
    configurable.clearConfiguration();
    setState(() {
      _plugins = const [];
      _errorMessage = null;
    });
    await _writeSavedEndpoint(_pluginCatalogEndpointSettingKey, null);
  }

  Future<void> _runOcr(PlatformServiceBundle services) async {
    final picker = services.importService;
    final service = services.ocrService;
    if (picker == null || service == null) return;
    final language = _ocrLanguages.contains(_selectedOcrLanguage)
        ? _selectedOcrLanguage
        : _ocrLanguages.first;
    await _whileBusy(() async {
      var assets = const <PlatformAsset>[];
      try {
        assets = await picker.pickImages(allowMultiple: false);
        if (assets.isEmpty) return;
        final result = await _withCancellationToken(
          (token) => service.recognize(
            assets.first.localPath,
            language: language,
            cancellationToken: token,
          ),
        );
        if (mounted) setState(() => _lastOcr = result);
        if (mounted) {
          await showDialog<void>(
            context: context,
            builder: (dialogContext) {
              final dialogStrings = AppLocalizations.of(dialogContext);
              return AlertDialog(
                title: Text(dialogStrings.advancedToolsOcrResult),
                content: SelectableText(
                  result.text.isEmpty
                      ? dialogStrings.advancedToolsOcrNoText
                      : result.text,
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: Text(dialogStrings.advancedToolsOk),
                  ),
                ],
              );
            },
          );
        }
      } on PlatformServiceException catch (error) {
        _showError(error);
      } catch (error) {
        _showErrorMessage(error.toString());
      } finally {
        await _releaseTemporaryAssets(services, assets);
      }
    });
  }

  Future<void> _syncProject(
    PlatformServiceBundle services,
    ProjectSummary project, {
    required bool upload,
  }) async {
    final service = services.cloudSyncService;
    if (service == null) return;
    await _whileBusy(() async {
      try {
        final projectDirectory =
            await services.projectStorageService?.projectDirectoryForId(
              project.id,
            ) ??
            project.projectPath;
        final receipt = await _withCancellationToken(
          (token) => upload
              ? service.pushProject(
                  projectId: project.id,
                  projectDirectory: projectDirectory,
                  cancellationToken: token,
                )
              : service.pullProject(
                  projectId: project.id,
                  projectDirectory: projectDirectory,
                  cancellationToken: token,
                ),
        );
        if (!mounted) return;
        final strings = AppLocalizations.of(context);
        _showMessage(
          upload
              ? strings.advancedToolsCloudPushed(receipt.revision)
              : strings.advancedToolsCloudPulled(receipt.revision),
        );
      } on PlatformServiceException catch (error) {
        _showError(error);
      } catch (error) {
        _showErrorMessage(error.toString());
      }
    });
  }

  Future<void> _discoverPlugins(PlatformServiceBundle services) async {
    final service = services.pluginCatalogService;
    if (service == null) return;
    await _whileBusy(() async {
      try {
        final plugins = await _withCancellationToken(
          (token) => service.discover(cancellationToken: token),
        );
        if (mounted) setState(() => _plugins = plugins);
      } on PlatformServiceException catch (error) {
        _showError(error);
      } catch (error) {
        _showErrorMessage(error.toString());
      }
    });
  }

  Future<void> _installPlugin(
    PlatformServiceBundle services,
    PluginManifest plugin,
  ) async {
    final service = services.pluginCatalogService;
    if (service == null) return;
    if (!mounted || !await _confirmPluginInstall(plugin)) return;
    await _whileBusy(() async {
      try {
        await _withCancellationToken(
          (token) => service.install(plugin, cancellationToken: token),
        );
        await _loadInstalledPlugins(service);
        if (!mounted) return;
        _showMessage(
          AppLocalizations.of(
            context,
          ).advancedToolsPluginInstalled(plugin.name),
        );
      } on PlatformServiceException catch (error) {
        _showError(error);
      } catch (error) {
        _showErrorMessage(error.toString());
      }
    });
  }

  Future<void> _uninstallPlugin(
    PlatformServiceBundle services,
    InstalledPlugin installed,
  ) async {
    final service = services.pluginCatalogService;
    if (service == null) return;
    await _whileBusy(() async {
      try {
        await service.uninstall(installed.manifest.id);
        await _loadInstalledPlugins(service);
        if (!mounted) return;
        _showMessage(
          AppLocalizations.of(
            context,
          ).advancedToolsPluginUninstalled(installed.manifest.name),
        );
      } on PlatformServiceException catch (error) {
        _showError(error);
      } catch (error) {
        _showErrorMessage(error.toString());
      }
    });
  }

  Future<void> _copyOcrText(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
  }

  Future<void> _releaseTemporaryAssets(
    PlatformServiceBundle services,
    Iterable<PlatformAsset> assets,
  ) async {
    final service = services.temporaryAssetService;
    if (service == null) return;
    final paths = [
      for (final asset in assets)
        if (asset.isTemporary) asset.localPath,
    ];
    if (paths.isEmpty) return;
    try {
      await service.releaseTemporaryAssets(paths);
    } catch (_) {
      // OCR is complete; cache cleanup is best effort and retriable.
    }
  }

  Future<void> _releaseTemporaryMedia(
    TemporaryAssetService? service,
    CapturedMedia? media,
  ) async {
    if (service == null ||
        media?.isTemporary != true ||
        _handedOffPaths.contains(media!.localPath)) {
      return;
    }
    try {
      await service.releaseTemporaryAssets([media.localPath]);
    } catch (_) {
      // Temporary capture cleanup is best effort and retriable.
    }
  }

  String _redactEndpoint(Uri uri) {
    if (uri.userInfo.isEmpty) return uri.toString();
    try {
      return uri.replace(userInfo: 'REDACTED').toString();
    } catch (_) {
      return '${uri.scheme}://[REDACTED]';
    }
  }

  Future<bool> _confirmPluginInstall(PluginManifest plugin) async {
    final strings = AppLocalizations.of(context);
    final permissions = plugin.permissions.isEmpty
        ? strings.advancedToolsPluginNoPermissions
        : plugin.permissions.join(', ');
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(strings.advancedToolsPluginPermissionsTitle),
            content: Text(
              strings.advancedToolsPluginPermissionsMessage(permissions),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(strings.advancedToolsCancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(strings.advancedToolsPluginInstall),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _whileBusy(Future<void> Function() action) async {
    if (_busy) return;
    if (mounted) {
      setState(() {
        _busy = true;
        _errorMessage = null;
      });
    }
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _showError(PlatformServiceException error) {
    _showErrorMessage(error.message);
  }

  void _showErrorMessage(String message) {
    if (!mounted) return;
    setState(() => _errorMessage = message);
  }
}

class _MockupPreviewTile extends ConsumerWidget {
  final DeviceMockupDefinition definition;
  final String? projectId;
  final MockupFitMode fitMode;

  const _MockupPreviewTile({
    required this.definition,
    required this.projectId,
    required this.fitMode,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = AppLocalizations.of(context);
    final semantic = StitcherSemanticColors.of(context);
    final fallback = MockupThumbnailFrame(
      presetId: definition.id,
      frameWidth: definition.frameWidth,
      frameHeight: definition.frameHeight,
      screenLeft: definition.screenLeft,
      screenTop: definition.screenTop,
      screenWidth: definition.screenWidth,
      screenHeight: definition.screenHeight,
      cornerRadius: definition.cornerRadius,
    );

    if (projectId == null) {
      return ColoredBox(color: semantic.canvasMat, child: fallback);
    }

    final preview = ref.watch(
      mockupPreviewProvider(
        MockupPreviewRequest(
          projectId: projectId!,
          presetId: definition.id,
          fitMode: fitMode,
        ),
      ),
    );
    return ColoredBox(
      color: semantic.canvasMat,
      child: preview.when(
        data: (receipt) => Image.file(
          File(receipt.outputPath),
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => fallback,
        ),
        loading: () => Stack(
          fit: StackFit.expand,
          children: [
            Opacity(opacity: 0.45, child: fallback),
            Center(
              child: Semantics(
                label: strings.advancedToolsMockupPreviewLoading,
                child: const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
          ],
        ),
        error: (_, _) => Tooltip(
          message: strings.advancedToolsMockupPreviewUnavailable,
          child: fallback,
        ),
      ),
    );
  }
}

class _ToolCard extends StatelessWidget {
  final String title;
  final String message;
  final IconData icon;
  final Widget child;

  const _ToolCard({
    required this.title,
    required this.message,
    required this.icon,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ExcludeSemantics(child: Icon(icon, color: colors.primary)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(
                          title,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        message,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}
