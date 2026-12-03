import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

import '../../application/providers.dart';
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
  LiveCaptureHandle? _captureHandle;
  CapturedMedia? _lastCapture;
  CapturedMedia? _lastWebCapture;
  TemporaryAssetService? _temporaryAssetService;
  OcrResult? _lastOcr;
  MockupFitMode _mockupFitMode = MockupFitMode.coverTop;
  MockupExportReceipt? _lastMockupExport;
  List<PluginManifest> _plugins = const [];
  int _handoffCounter = 0;
  bool _busy = false;

  @override
  void dispose() {
    _webUrlController.dispose();
    final handle = _captureHandle;
    if (handle != null) unawaited(handle.cancel());
    final temporaryService = _temporaryAssetService;
    if (temporaryService != null) {
      unawaited(_releaseTemporaryMedia(temporaryService, _lastCapture));
      unawaited(_releaseTemporaryMedia(temporaryService, _lastWebCapture));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final services = ref.watch(platformServicesProvider);
    _temporaryAssetService = services.temporaryAssetService;
    final body = ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Text(
          strings.advancedToolsTitle,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 8),
        Text(strings.advancedToolsDescription),
        const SizedBox(height: 20),
        _captureCard(context, strings, services),
        const SizedBox(height: 12),
        _webCaptureCard(context, strings, services),
        const SizedBox(height: 12),
        _ocrCard(context, strings, services),
        const SizedBox(height: 12),
        _mockupCard(context, strings, services),
        const SizedBox(height: 12),
        _syncCard(context, strings, services),
        const SizedBox(height: 12),
        _pluginCard(context, strings, services),
      ],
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
        children: [
          TextField(
            controller: _webUrlController,
            enabled: available && !_busy,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: strings.advancedToolsWebUrlLabel,
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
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
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  strings.advancedToolsUnavailable(
                    strings.advancedToolsWebTitle,
                  ),
                ),
              ),
            ),
          if (_lastWebCapture case final media?)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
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
    return _ToolCard(
      title: strings.advancedToolsOcrTitle,
      message: strings.advancedToolsOcrMessage,
      icon: Icons.text_fields_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FilledButton.icon(
            onPressed: !available || _busy ? null : () => _runOcr(services),
            icon: const Icon(Icons.document_scanner_outlined),
            label: Text(strings.advancedToolsRunOcr),
          ),
          if (!available)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                strings.advancedToolsUnavailable(strings.advancedToolsOcrTitle),
              ),
            ),
          if (_lastOcr case final result? when result.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${strings.advancedToolsOcrResult}: ${result.text}'),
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
    final destinationAvailable = services.exportDestinationService != null;
    final canExport =
        project != null &&
        engine.availability == EngineAvailability.ready &&
        destinationAvailable &&
        !_busy;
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
                        width: 180,
                        child: Card(
                          clipBehavior: Clip.antiAlias,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                height: 120,
                                width: double.infinity,
                                child: Image.asset(
                                  definition.assetPath,
                                  package: 'stitcher_desktop',
                                  fit: BoxFit.contain,
                                  errorBuilder: (_, __, ___) =>
                                      const Icon(Icons.devices),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(8),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '${definition.label}\n${strings.advancedToolsMockupBounds(definition.screenWidth.round(), definition.screenHeight.round())}',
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
                  ],
                ),
                if (hint != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    hint,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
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
              : strings.advancedToolsUnavailable(strings.advancedToolsCloudTitle))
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
          for (final plugin in _plugins)
            ListTile(
              dense: true,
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
      final handle = await service.start(
        options: const LiveCaptureOptions(
          maxDuration: Duration(minutes: 5),
          maxWidth: 1920,
          maxHeight: 1080,
        ),
      );
      if (mounted) setState(() => _captureHandle = handle);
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
        builder: (_) => ManualImportScreen(initialVideoPath: media.localPath),
      ),
    );
  }

  Future<void> _captureWebPage(PlatformServiceBundle services) async {
    final service = services.webPageCaptureService;
    final uri = Uri.tryParse(_webUrlController.text.trim());
    if (service == null || uri == null) return;
    await _whileBusy(() async {
      try {
        final media = await service.capture(uri);
        if (!mounted) {
          await _releaseTemporaryMedia(services.temporaryAssetService, media);
          return;
        }
        await _releaseTemporaryMedia(
          services.temporaryAssetService,
          _lastWebCapture,
        );
        setState(() => _lastWebCapture = media);
      } on PlatformServiceException catch (error) {
        _showError(error);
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
        var receipt = await engine.exportProjectMockup(
          project.id,
          mockupId: definition.id,
          outputPath: destination,
          fitMode: _mockupFitMode,
          includeAnnotations: true,
          memoryBudgetMiB: ref.read(memoryBudgetMiBProvider),
        );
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
        _showMessage(error.message);
      } on EngineUnavailableException catch (error) {
        _showMessage(error.message);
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
      await ref.read(appIndexRepositoryProvider).writeSetting(settingKey, endpoint);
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
    setState(() {});
    await _writeSavedEndpoint(
      _cloudSyncEndpointSettingKey,
      configuredUri.toString(),
    );
  }

  Future<void> _clearCloudSync(
    ConfigurableProjectCloudSyncService configurable,
  ) async {
    configurable.clearConfiguration();
    setState(() {});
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
    setState(() {});
    await _writeSavedEndpoint(
      _pluginCatalogEndpointSettingKey,
      configuredUri.toString(),
    );
  }

  Future<void> _clearPluginCatalog(
    ConfigurablePluginCatalogService configurable,
  ) async {
    configurable.clearConfiguration();
    setState(() => _plugins = const []);
    await _writeSavedEndpoint(_pluginCatalogEndpointSettingKey, null);
  }

  Future<void> _runOcr(PlatformServiceBundle services) async {
    final picker = services.importService;
    final service = services.ocrService;
    if (picker == null || service == null) return;
    await _whileBusy(() async {
      var assets = const <PlatformAsset>[];
      try {
        assets = await picker.pickImages(allowMultiple: false);
        if (assets.isEmpty) return;
        final result = await service.recognize(assets.first.localPath);
        if (mounted) setState(() => _lastOcr = result);
        if (mounted) {
          await showDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: Text(
                AppLocalizations.of(dialogContext).advancedToolsOcrResult,
              ),
              content: SelectableText(result.text.isEmpty ? '—' : result.text),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text(
                    AppLocalizations.of(dialogContext).advancedToolsOk,
                  ),
                ),
              ],
            ),
          );
        }
      } on PlatformServiceException catch (error) {
        _showError(error);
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
        final receipt = upload
            ? await service.pushProject(
                projectId: project.id,
                projectDirectory: project.projectPath,
              )
            : await service.pullProject(
                projectId: project.id,
                projectDirectory: project.projectPath,
              );
        _showMessage(receipt.revision);
      } on PlatformServiceException catch (error) {
        _showError(error);
      }
    });
  }

  Future<void> _discoverPlugins(PlatformServiceBundle services) async {
    final service = services.pluginCatalogService;
    if (service == null) return;
    await _whileBusy(() async {
      try {
        final plugins = await service.discover();
        if (mounted) setState(() => _plugins = plugins);
      } on PlatformServiceException catch (error) {
        _showError(error);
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
        final installed = await service.install(plugin);
        _showMessage(installed.localPath);
      } on PlatformServiceException catch (error) {
        _showError(error);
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
    if (mounted) setState(() => _busy = true);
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
    _showMessage('${error.code}: ${error.message}');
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
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 2),
                      Text(message),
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
