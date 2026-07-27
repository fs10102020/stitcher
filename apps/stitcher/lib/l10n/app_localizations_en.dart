// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'Stitcher';

  @override
  String get projects => 'Projects';

  @override
  String get recent => 'Recent';

  @override
  String get settings => 'Settings';

  @override
  String get importImages => 'Import images';

  @override
  String get newProject => 'New project';

  @override
  String get recentScreenshotsTitle => 'Recent screenshots';

  @override
  String get refreshRecentScreenshots => 'Refresh recent screenshots';

  @override
  String get scanningRecentScreenshots => 'Scanning recent screenshots';

  @override
  String get noRecentScreenshots => 'No recent screenshots found';

  @override
  String recentScreenshotCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count recent screenshots',
      one: '1 recent screenshot',
      zero: 'No recent screenshots',
    );
    return '$_temp0';
  }

  @override
  String get loadingSettings => 'Loading Stitcher settings';

  @override
  String get onboardingStitchTitle => 'Stitch Screenshots';

  @override
  String get onboardingStitchDescription =>
      'Automatically combine scrolling screenshots into one seamless image.';

  @override
  String get onboardingAlignmentTitle => 'Smart Alignment';

  @override
  String get onboardingAlignmentDescription =>
      'Phase correlation and local motion detection find the best overlap.';

  @override
  String get onboardingExportTitle => 'Edit & Export';

  @override
  String get onboardingExportSlicedDescription =>
      'Adjust seams, add annotations, and export to PNG, JPEG, PDF, or sliced images.';

  @override
  String get onboardingExportDescription =>
      'Adjust seams, add annotations, and export to the formats supported by this platform.';

  @override
  String get next => 'Next';

  @override
  String get getStarted => 'Get Started';

  @override
  String get skip => 'Skip';

  @override
  String pageOfPages(int page, int pageCount) {
    return 'Page $page of $pageCount';
  }

  @override
  String get projectBrowserSettingsTooltip => 'Settings';

  @override
  String get projectBrowserCreateFirstTitle => 'Create your first stitch';

  @override
  String get projectBrowserIconLabel => 'Screenshot stitching';

  @override
  String get projectBrowserCreateFirstDescription =>
      'Import screenshots, review their order, then let the shared Rust engine align them.';

  @override
  String get projectBrowserEngineUnavailableTitle => 'Image engine unavailable';

  @override
  String get projectBrowserProjectRecoveryFailedTitle =>
      'Project recovery failed';

  @override
  String get projectBrowserOpenFailedMessage =>
      'The project could not be opened or recovered.';

  @override
  String get projectBrowserRecoveredTitle => 'Recovered project';

  @override
  String get projectBrowserRecoveredMessage =>
      'Opened from the latest recovery copy.';

  @override
  String projectBrowserOpenProjectLabel(Object name) {
    return 'Open project $name';
  }

  @override
  String projectBrowserProjectMeta(int count, String opened) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count sources',
      one: '1 source',
    );
    return '$_temp0 · $opened';
  }

  @override
  String get settingsSavedTitle => 'Saved on this device';

  @override
  String get settingsSessionOnlyTitle => 'Settings are session-only';

  @override
  String get settingsSavedMessage =>
      'Drift stores app preferences, recent projects, and watched folders. Editable project data remains in project.json.';

  @override
  String get settingsSessionOnlyMessage =>
      'Persistent storage is unavailable on this platform. Values reset when the application closes.';

  @override
  String get settingsPersistenceProblemTitle => 'Settings persistence problem';

  @override
  String get settingsProblemTitle => 'Settings problem';

  @override
  String get settingsStorageSection => 'Storage';

  @override
  String get settingsCopySourcesTitle => 'Copy sources into project';

  @override
  String get settingsCopySourcesRequired =>
      'Required on this platform so the Rust engine receives portable local files.';

  @override
  String get settingsCopySourcesOptional =>
      'Safer and portable. Turn off later to reference desktop files in place.';

  @override
  String get settingsWatchedFoldersSection => 'Watched folders';

  @override
  String get settingsWatchingUnavailableTitle =>
      'Folder watching is not available';

  @override
  String get settingsWatchingUnavailableMessage =>
      'Use recent screenshot discovery or the system image picker.';

  @override
  String settingsStopWatchingTooltip(String folder) {
    return 'Stop watching $folder';
  }

  @override
  String get settingsAddWatchedFolderTitle => 'Add watched folder';

  @override
  String get settingsAddWatchedFolderMessage =>
      'Access is requested through the system folder picker.';

  @override
  String get settingsProcessingSection => 'Processing';

  @override
  String get settingsMemoryBudgetTitle => 'Memory budget';

  @override
  String settingsMemoryBudgetMessage(int memory) {
    return '$memory MiB maximum working set target';
  }

  @override
  String settingsMemoryOption(int memory) {
    return '$memory MiB';
  }

  @override
  String get settingsMemoryOptionGiB => '1 GiB';

  @override
  String get settingsAutomaticDiscoveryTitle =>
      'Automatic screenshot discovery';

  @override
  String get settingsAutomaticDiscoveryMessage =>
      'Check recent screenshots on launch or foreground.';

  @override
  String get settingsFloatingUiTitle => 'Floating UI removal';

  @override
  String get settingsFloatingUiMessage =>
      'Detect repeated fixed overlays during alignment.';

  @override
  String get settingsPrivacySection => 'Privacy and about';

  @override
  String get settingsOfflineTitle => 'Offline by design';

  @override
  String settingsOfflineMessage(String platform) {
    return 'No account, ads, telemetry, cloud upload, or added watermark. Platform: $platform.';
  }

  @override
  String get settingsVersion => 'Version 0.1.0 foundation build';

  @override
  String get settingsRestoreFailed =>
      'Saved watched folders could not be restored.';

  @override
  String get settingsFolderSelectionFailed =>
      'The selected folder could not be watched.';

  @override
  String get settingsFolderListUpdateFailed =>
      'The watched-folder list could not be updated.';

  @override
  String get settingsSaveFailed => 'A settings change could not be saved.';

  @override
  String get importChooseTitle => 'Choose screenshots in document order';

  @override
  String get importChooseDescription =>
      'You can reorder the selection before asking the image engine to create a project.';

  @override
  String get importUntitledProject => 'Untitled stitch';

  @override
  String get importProjectNameLabel => 'Project name';

  @override
  String get importProjectNameHelper =>
      'Stored in project.json after the Rust bridge is connected.';

  @override
  String get importProjectUnavailableTitle => 'Project creation unavailable';

  @override
  String get importProblemTitle => 'Import problem';

  @override
  String get importSelectImagesLabel => 'Select screenshot images';

  @override
  String get importOpeningPicker => 'Opening image picker…';

  @override
  String get importSelectImages => 'Select images';

  @override
  String get importPickerHint => 'PNG or JPEG from the system picker';

  @override
  String get importPasteImage => 'Paste image';

  @override
  String get importScreenRecording => 'Import screen recording';

  @override
  String get importVideoReadyTitle => 'Recording ready';

  @override
  String get importAddImages => 'Add images';

  @override
  String get importReviewSelection => 'Review selection';

  @override
  String get importCreateProject => 'Create project';

  @override
  String get importRequiresRustBridge => 'Requires the Rust bridge';

  @override
  String get importWorking => 'Working…';

  @override
  String get importCancel => 'Cancel';

  @override
  String get importCancelFailed =>
      'The active operation could not be cancelled.';

  @override
  String get importWaitOrCancel =>
      'Wait for the current import to finish, or cancel it before leaving.';

  @override
  String get importUnavailableMessage =>
      'Image import is not available on this platform.';

  @override
  String get importSelecting => 'Selecting images…';

  @override
  String get importSelectionFailed => 'Image selection failed';

  @override
  String get importSelectionRetry => 'Images could not be selected. Try again.';

  @override
  String get importClipboardReading => 'Reading clipboard image…';

  @override
  String get importClipboardMissing => 'No image found on the clipboard';

  @override
  String get importClipboardHint => 'Copy a PNG or JPEG image, then try again.';

  @override
  String get importClipboardFailed => 'Clipboard import failed';

  @override
  String get importCreating => 'Creating project…';

  @override
  String get importAnalyzing => 'Analyzing project…';

  @override
  String get importAnalysisComplete => 'Analysis complete';

  @override
  String get importCreationFailed => 'Project creation failed';

  @override
  String get importCreationNoFilesChanged =>
      'The project could not be created. No source files were changed.';

  @override
  String get importAnalysisFailed => 'Project analysis did not complete.';

  @override
  String get importDropHint => 'Drop PNG or JPEG image files to import them.';

  @override
  String get importDimensionsPending => 'Dimensions read during analysis';

  @override
  String importAssetMeta(String dimensions, String size) {
    return '$dimensions · $size MB';
  }

  @override
  String importRemoveTooltip(String name) {
    return 'Remove $name';
  }

  @override
  String get discoveryUnavailableTitle => 'Discovery unavailable';

  @override
  String get discoveryLoadFailed => 'Recent screenshots could not be loaded.';

  @override
  String get discoveryRetry => 'Retry';

  @override
  String get discoveryRefresh => 'Refresh';

  @override
  String get discoveryPullToRefresh =>
      'Pull to refresh or use New project to choose images manually.';

  @override
  String get discoveryCreateProject => 'Create project';

  @override
  String get discoveryReview => 'Review';

  @override
  String discoveryScreenshotLabel(int number, String name) {
    return 'Screenshot $number: $name';
  }

  @override
  String get homePlatformActionFailed =>
      'The platform action could not be completed.';

  @override
  String get commonCancel => 'Cancel';

  @override
  String get commonRetry => 'Retry';

  @override
  String commonPercent(int value) {
    return '$value%';
  }

  @override
  String commonPercentSemantics(int value) {
    return '$value percent';
  }

  @override
  String commonPixelValue(int value) {
    final intl.NumberFormat valueNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String valueString = valueNumberFormat.format(value);

    return '$valueString px';
  }

  @override
  String commonNumber(int value) {
    final intl.NumberFormat valueNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String valueString = valueNumberFormat.format(value);

    return '$valueString';
  }

  @override
  String get composerCreateBeforeCropping =>
      'Create and analyze a project before cropping.';

  @override
  String get composerCreateBeforeReordering =>
      'Create the project before changing source order.';

  @override
  String get composerNeedTwoSourcesToReorder =>
      'Add at least two sources before changing their order.';

  @override
  String get composerReorderAnalysisFailed =>
      'The source order was saved, but its joins could not be analyzed.';

  @override
  String get composerReorderCropReset =>
      'Source order saved. The crop was reset because document geometry changed.';

  @override
  String get composerReorderSaveFailed =>
      'The source order could not be saved. The project was left unchanged.';

  @override
  String get composerAddedImagesAnalysisFailed =>
      'The added images could not be analyzed.';

  @override
  String get composerDropImportFailed =>
      'The dropped images could not be imported.';

  @override
  String composerOperationFailedWithDetail(String detail) {
    return 'The image engine reported: $detail';
  }

  @override
  String composerPlatformActionFailedWithDetail(String detail) {
    return 'The platform service reported: $detail';
  }

  @override
  String get composerFileMenu => 'File';

  @override
  String get composerSaveAsMenu => 'Save As…';

  @override
  String get composerExportMenu => 'Export…';

  @override
  String get composerCloseProjectMenu => 'Close Project';

  @override
  String get composerCompositionLayoutTooltip => 'Composition layout';

  @override
  String get composerModeSmartVertical => 'Smart vertical';

  @override
  String get composerModeVertical => 'Plain vertical';

  @override
  String get composerModeHorizontal => 'Plain horizontal';

  @override
  String get composerImportingDroppedImagesSemantics =>
      'Importing dropped images';

  @override
  String get composerUpdatingSourceOrderSemantics =>
      'Updating project source order';

  @override
  String get composerSourceOrderProblemTitle => 'Source order problem';

  @override
  String get composerDropImportProblemTitle => 'Drop import problem';

  @override
  String get composerRecoveredBackupTitle => 'Recovered project backup';

  @override
  String get composerRecoveredBackupMessage =>
      'The primary project file was damaged; this session uses the latest recovery copy.';

  @override
  String get composerCropWholeNumberError => 'Enter whole-number crop bounds.';

  @override
  String get composerCropInsideCanvasError =>
      'Crop must stay inside the project canvas.';

  @override
  String get composerCropDocumentTitle => 'Crop document';

  @override
  String composerCanvasDimensions(int width, int height) {
    final intl.NumberFormat widthNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String widthString = widthNumberFormat.format(width);
    final intl.NumberFormat heightNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String heightString = heightNumberFormat.format(height);

    return 'Canvas: $widthString × $heightString px';
  }

  @override
  String get composerCropXLabel => 'X';

  @override
  String get composerCropYLabel => 'Y';

  @override
  String get composerCropWidthLabel => 'Width';

  @override
  String get composerCropHeightLabel => 'Height';

  @override
  String get composerUseFullCanvas => 'Use full canvas';

  @override
  String get composerApplyCrop => 'Apply crop';

  @override
  String composerSourcesCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count sources',
      one: '1 source',
      zero: 'No sources',
    );
    return '$_temp0';
  }

  @override
  String get composerNoSourcesLoaded => 'No sources loaded';

  @override
  String composerSourceNumber(int number) {
    return 'Source $number';
  }

  @override
  String get composerInspectAndReorderSources =>
      'Tap to inspect and reorder the saved project.';

  @override
  String get composerOrderEditableAfterCreation =>
      'Source order becomes editable after project creation.';

  @override
  String get composerReorderSourcesTitle => 'Reorder project sources';

  @override
  String get composerSaveOrder => 'Save order';

  @override
  String composerSourceDimensions(int width, int height) {
    final intl.NumberFormat widthNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String widthString = widthNumberFormat.format(width);
    final intl.NumberFormat heightNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String heightString = heightNumberFormat.format(height);

    return '$widthString × $heightString px';
  }

  @override
  String get composerPreviewUnavailableSemantics =>
      'Stitched document preview unavailable';

  @override
  String get composerPreviewSemantics => 'Stitched document preview';

  @override
  String get composerCollapsePreviewTooltip => 'Collapse preview';

  @override
  String get composerExpandPreviewTooltip => 'Expand preview';

  @override
  String composerZoom(int value) {
    return 'Zoom $value%';
  }

  @override
  String get composerCreateForPreview =>
      'Create this reviewed selection to render a bounded preview.';

  @override
  String get composerPreviewUnavailableTitle => 'Preview unavailable';

  @override
  String get composerRenderingPreviewSemantics => 'Rendering bounded preview';

  @override
  String get composerPreviewRenderFailed =>
      'The bounded preview could not be rendered.';

  @override
  String get composerPreviewFailedTitle => 'Preview failed';

  @override
  String get composerPreviewFileOpenFailed =>
      'The rendered preview file could not be opened.';

  @override
  String get composerRefreshPreview => 'Refresh preview';

  @override
  String get composerUpdateFailedTitle => 'Composer update failed';

  @override
  String get composerLayoutTitle => 'Layout';

  @override
  String get composerSetCrop => 'Set crop';

  @override
  String get composerEditCrop => 'Edit crop';

  @override
  String get composerEngineStatusTitle => 'Engine status';

  @override
  String get composerEngineReady => 'Image engine ready.';

  @override
  String get composerEngineConnecting => 'Connecting to the image engine…';

  @override
  String get composerEngineUnavailable => 'The image engine is unavailable.';

  @override
  String get composerJoinAnalysisTitle => 'Join analysis';

  @override
  String composerAcceptedJoins(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count accepted',
      one: '1 accepted',
      zero: '0 accepted',
    );
    return '$_temp0';
  }

  @override
  String composerReviewJoins(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count to review',
      one: '1 to review',
      zero: '0 to review',
    );
    return '$_temp0';
  }

  @override
  String composerRejectedJoins(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count rejected',
      one: '1 rejected',
      zero: '0 rejected',
    );
    return '$_temp0';
  }

  @override
  String composerJoinNumber(int number) {
    return 'Join $number';
  }

  @override
  String get composerJoinAccepted => 'Accepted';

  @override
  String get composerJoinReviewRecommended => 'Review recommended';

  @override
  String get composerJoinRejectedInsufficientOverlap =>
      'Rejected: insufficient overlap';

  @override
  String get composerJoinRejectedAmbiguous => 'Rejected: ambiguous alignment';

  @override
  String get composerJoinRejectedUnrelated => 'Rejected: unrelated images';

  @override
  String get composerJoinRejectedUnsupportedGeometry =>
      'Rejected: unsupported geometry';

  @override
  String get composerSeams => 'Seams';

  @override
  String get composerAnnotate => 'Annotate';

  @override
  String get composerCrop => 'Crop';

  @override
  String get composerExport => 'Export';

  @override
  String get composerCropBoundsShortcut => 'Crop bounds';

  @override
  String get composerSeamsShortcut => 'Ctrl+1';

  @override
  String get composerAnnotationsShortcut => 'Ctrl+2';

  @override
  String get composerExportShortcut => 'Ctrl+E';

  @override
  String composerToolbarTooltip(String label, String shortcut) {
    return '$label · $shortcut';
  }

  @override
  String get exportTitle => 'Export';

  @override
  String get exportPreparing => 'Preparing export…';

  @override
  String get exportUnavailable => 'Export unavailable';

  @override
  String get exportDestinationFailed => 'Export destination failed';

  @override
  String get exportFailed => 'Export failed';

  @override
  String get exportDestinationNotReplaced =>
      'The export failed. The destination was not replaced.';

  @override
  String get exportPreviewLoadFailed =>
      'The bounded preview could not be loaded.';

  @override
  String get exportCreateProjectBeforeExporting =>
      'Create a project before exporting';

  @override
  String get exportReviewedSelectionNotProject =>
      'A reviewed selection is not an editable project. Connect the Rust bridge and create the project first.';

  @override
  String get exportProblemTitle => 'Export problem';

  @override
  String get exportShowInFolder => 'Show in folder';

  @override
  String get exportShare => 'Share';

  @override
  String get exportChooseDestinationTooltip => 'Choose destination and export';

  @override
  String get exportUnavailableTooltip => 'Export is unavailable';

  @override
  String get exportAction => 'Export';

  @override
  String get exportPreviewFileUnavailable => 'Preview file unavailable.';

  @override
  String get exportRenderingPreview => 'Rendering bounded preview…';

  @override
  String get exportBoundedPreviewUnavailable => 'Bounded preview unavailable';

  @override
  String get exportPreviewTitle => 'Preview';

  @override
  String get exportFormatTitle => 'Format';

  @override
  String get exportOutputFormatLabel => 'Output format';

  @override
  String get exportFormatPng => 'PNG';

  @override
  String get exportFormatJpeg => 'JPEG';

  @override
  String get exportFormatPdf => 'PDF';

  @override
  String get exportFormatSlicedPng => 'Sliced PNG';

  @override
  String exportJpegQuality(int quality) {
    return 'JPEG quality: $quality%';
  }

  @override
  String get exportPdfDescription =>
      'Long results are exported as a multi-page PDF.';

  @override
  String get exportSlicedPngDescription =>
      'Long results will be split into viewer-friendly PNG slices.';

  @override
  String get exportMaximumDimensionLabel => 'Maximum output dimension';

  @override
  String get exportMaximumDimensionHelper =>
      'Leave at original size unless a bounded export is needed.';

  @override
  String get exportOriginalDimensions => 'Original dimensions';

  @override
  String get exportSliceHeightLabel => 'Slice height';

  @override
  String get exportSliceHeightHelper =>
      'Used for sliced PNG output; also limits PDF page height.';

  @override
  String get exportEngineDefault => 'Engine default';

  @override
  String exportMemoryBudgetFromSettings(int memory) {
    return '$memory MiB (from Settings)';
  }

  @override
  String get exportBackgroundTitle => 'Background';

  @override
  String get exportWhiteBackgroundDescription =>
      'White (engine default; no bridge override is available).';

  @override
  String get exportIncludeBorders => 'Include borders';

  @override
  String get exportFlattenAnnotations => 'Flatten annotations';

  @override
  String get exportFlattenAnnotationsDescription =>
      'Render annotations into the output pixels.';

  @override
  String get exportPhaseIdle => 'Idle';

  @override
  String get exportPhaseQueued => 'Queued';

  @override
  String get exportPhaseRunning => 'Exporting';

  @override
  String get exportPhaseSucceeded => 'Export complete';

  @override
  String get exportPhaseFailed => 'Export failed';

  @override
  String get exportPhaseCancelled => 'Export cancelled';

  @override
  String get exportOperationQueued => 'Preparing export…';

  @override
  String get exportOperationRunning => 'Rendering export…';

  @override
  String get exportOperationSucceeded => 'Export complete';

  @override
  String get exportOperationFailed => 'Export failed';

  @override
  String get exportOperationCancelled => 'Export cancelled';

  @override
  String exportEngineErrorWithDetail(String detail) {
    return 'The image engine reported: $detail';
  }

  @override
  String exportDestinationErrorWithDetail(String detail) {
    return 'The export destination reported: $detail';
  }
}
