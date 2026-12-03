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
  String get appLogoLabel => 'Stitcher';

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
  String discoverySkippedTitle(int count) {
    return '$count screenshot could not be read';
  }

  @override
  String discoverySkippedDetail(String name, String reason) {
    return '“$name” was skipped: $reason';
  }

  @override
  String discoverySkippedSemantics(int count) {
    return '$count screenshots could not be read';
  }

  @override
  String get discoverySkippedUnsupportedFormat => 'unsupported image format';

  @override
  String get discoverySkippedTooLarge => 'the image is too large';

  @override
  String get discoverySkippedUnreadable => 'the image could not be decoded';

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
  String get projectBrowserDeleteTitle => 'Delete project?';

  @override
  String projectBrowserDeleteMessage(String name) {
    return 'Delete \"$name\" and all managed project files? This cannot be undone.';
  }

  @override
  String get projectBrowserDeleteAction => 'Delete';

  @override
  String get projectBrowserDeleteTooltip => 'Delete project';

  @override
  String get projectBrowserDeleteFailedTitle => 'Project deletion failed';

  @override
  String get projectBrowserDeleteFailedMessage =>
      'The project could not be deleted.';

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
  String get tools => 'Tools';

  @override
  String get advancedToolsTitle => 'Capture and tools';

  @override
  String get advancedToolsDescription =>
      'Use bounded platform services without sending full-resolution pixels through Flutter.';

  @override
  String get advancedToolsCaptureTitle => 'Live screen capture';

  @override
  String get advancedToolsCaptureMessage =>
      'Capture a bounded recording through the platform permission flow.';

  @override
  String get advancedToolsStartCapture => 'Start capture';

  @override
  String get advancedToolsStopCapture => 'Stop and keep recording';

  @override
  String advancedToolsCaptureSaved(Object name) {
    return 'Recording saved: $name';
  }

  @override
  String get advancedToolsWebTitle => 'Web-page capture';

  @override
  String get advancedToolsWebMessage =>
      'Capture an HTTPS page in a bounded browser viewport.';

  @override
  String get advancedToolsWebUrlLabel => 'HTTPS URL';

  @override
  String get advancedToolsCapturePage => 'Capture page';

  @override
  String get advancedToolsOcrTitle => 'OCR';

  @override
  String get advancedToolsOcrMessage =>
      'Read text and word boxes from a selected image.';

  @override
  String get advancedToolsRunOcr => 'Choose an image and read text';

  @override
  String get advancedToolsOcrResult => 'Recognized text';

  @override
  String get advancedToolsCopyText => 'Copy text';

  @override
  String get advancedToolsCopied => 'OCR text copied';

  @override
  String get advancedToolsMockupsTitle => 'Device mockups';

  @override
  String get advancedToolsMockupsMessage =>
      'Place bounded content inside checked-in device frames.';

  @override
  String advancedToolsMockupBounds(Object height, Object width) {
    return 'Screen area: $width × $height';
  }

  @override
  String get advancedToolsCloudTitle => 'Cloud synchronization';

  @override
  String get advancedToolsPush => 'Push';

  @override
  String get advancedToolsPull => 'Pull';

  @override
  String get advancedToolsPluginsTitle => 'Plugin catalog';

  @override
  String advancedToolsPluginsAvailable(int count) {
    return '$count available';
  }

  @override
  String get advancedToolsDiscover => 'Discover';

  @override
  String advancedToolsInstall(String name) {
    return 'Install $name';
  }

  @override
  String get advancedToolsPluginPermissionsTitle => 'Review plugin permissions';

  @override
  String advancedToolsPluginPermissionsMessage(String permissions) {
    return 'This plugin declares these permissions: $permissions. The artifact is stored in an isolated version directory and Stitcher will not run it automatically.';
  }

  @override
  String get advancedToolsPluginNoPermissions =>
      'No additional permissions declared.';

  @override
  String get advancedToolsPluginInstall => 'Install';

  @override
  String get advancedToolsCancel => 'Cancel';

  @override
  String get advancedToolsOk => 'OK';

  @override
  String advancedToolsUnavailable(Object name) {
    return '$name is unavailable or not configured on this platform.';
  }

  @override
  String advancedToolsOperationFailed(Object name, Object reason) {
    return '$name failed: $reason';
  }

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
  String get settingsOperationFailed =>
      'The settings operation could not be completed.';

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
  String get importOperationFailed =>
      'The import operation could not be completed.';

  @override
  String get importDropHint => 'Drop PNG or JPEG image files to import them.';

  @override
  String get importDimensionsPending => 'Dimensions read during analysis';

  @override
  String get importSelectingVideo => 'Selecting a screen recording…';

  @override
  String get importExtractingVideoFrames => 'Extracting recording frames…';

  @override
  String get importVideoCancelled => 'Video frame extraction was cancelled.';

  @override
  String get importVideoFramesInsufficient =>
      'The recording did not contain enough readable frames.';

  @override
  String get importVideoSelectionFailed =>
      'Recording analysis did not complete.';

  @override
  String get importVideoSelectionResultMissing =>
      'Recording analysis returned no selected frames.';

  @override
  String get importVideoSelectionInsufficient =>
      'No stitchable scrolling sequence was found.';

  @override
  String get importVideoImportFailed =>
      'The screen recording could not be imported.';

  @override
  String importVideoRunsDetected(int count, int frames) {
    return 'Detected $count scroll runs. Added the longest run ($frames keyframes); direction changes remain separate so unrelated frames are not stitched.';
  }

  @override
  String importVideoKeyframesAdded(int count) {
    return 'Added $count stitchable keyframes from the recording.';
  }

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
  String get discoveryPermissionRequired =>
      'Photo access is required to discover recent screenshots.';

  @override
  String get discoveryPlatformActionFailed =>
      'Recent screenshot discovery could not be completed.';

  @override
  String get discoveryEngineUnavailable =>
      'The image engine is unavailable for screenshot grouping.';

  @override
  String get discoveryGroupingCancelled => 'Screenshot grouping was cancelled.';

  @override
  String get discoveryGroupingIncomplete =>
      'Recent screenshot grouping did not return a result.';

  @override
  String discoveryEngineErrorWithDetail(String detail) {
    return 'The image engine reported: $detail';
  }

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
  String sharedImagesPartial(int rejected, int overflow) {
    return 'Some shared images could not be imported ($rejected rejected, $overflow over the native limit).';
  }

  @override
  String sharedImagesRejectedOnly(int count) {
    return 'Some shared images could not be imported ($count rejected).';
  }

  @override
  String sharedImagesOverflowOnly(int count) {
    return 'Some shared images could not be imported ($count over the native limit).';
  }

  @override
  String get sharedImagesReceiveFailed =>
      'Shared images could not be imported.';

  @override
  String get sharedImagesEventFailed =>
      'Shared-image notifications could not be read.';

  @override
  String get sharedImagesCouldNotImport =>
      'Shared images could not be imported.';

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
  String commonPixelsSemantics(int value) {
    final intl.NumberFormat valueNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String valueString = valueNumberFormat.format(value);

    return '$valueString pixels';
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
  String get exportFinalizing => 'Finishing export…';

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
  String get exportPresetsHint => 'Presets';

  @override
  String get exportPresetSaveTitle => 'Save export preset';

  @override
  String get exportPresetNameLabel => 'Preset name';

  @override
  String get exportPresetSave => 'Save preset';

  @override
  String get exportPresetSaveTooltip => 'Save current settings as a preset';

  @override
  String get exportPresetDeleteTooltip => 'Delete the selected preset';

  @override
  String get exportPresetSaveFailed => 'The export preset could not be saved.';

  @override
  String get exportShowInFolder => 'Show in folder';

  @override
  String get exportShare => 'Share';

  @override
  String exportMoveOriginalsToTrash(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Move $count originals to trash',
      one: 'Move original to trash',
    );
    return '$_temp0';
  }

  @override
  String exportOriginalsMovedToTrash(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count originals moved to trash.',
      one: '1 original moved to trash.',
    );
    return '$_temp0';
  }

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
  String get exportJpegDimensionLimitTitle => 'Too wide for JPEG';

  @override
  String exportJpegDimensionLimitMessage(int width, int height) {
    return 'JPEG supports at most 65,535 pixels per side, and this project is $width × $height px. Choose a different format or scale the export down.';
  }

  @override
  String get exportJpegRecommendSlices => 'Export as sliced PNGs';

  @override
  String get exportJpegRecommendPdf => 'Export as PDF pages';

  @override
  String get exportJpegRecommendScale => 'Scale to a smaller size';

  @override
  String exportJpegScaledTo(int dimension) {
    return 'Export dimension set to $dimension px so the JPEG limit is satisfied.';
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

  @override
  String get exportDestinationUnavailable =>
      'Export destinations are unavailable on this device; choose images or a destination that supports saving.';

  @override
  String get commonAccept => 'Accept';

  @override
  String get commonReject => 'Reject';

  @override
  String get commonUndo => 'Undo';

  @override
  String get commonReset => 'Reset';

  @override
  String get seamEditorTitle => 'Seam editor';

  @override
  String get seamEditorUnavailable => 'Seam editor unavailable';

  @override
  String get seamEditorNoJoins => 'No joins found';

  @override
  String get seamEditorOperationFailed => 'Seam operation failed';

  @override
  String get seamEditorPreviewFileUnavailable => 'Preview file unavailable.';

  @override
  String get seamEditorJoinControls => 'Join controls';

  @override
  String get seamEditorJoinDropdownLabel => 'Join';

  @override
  String get seamEditorAnalyzeToCreateJoins =>
      'Analyze a project to create joins.';

  @override
  String seamEditorJoinDropdownItem(Object number, Object status) {
    return 'Join $number · $status';
  }

  @override
  String seamEditorConfidenceEnabled(String confidence) {
    return 'Confidence $confidence% · enabled';
  }

  @override
  String seamEditorConfidenceDisabled(String confidence) {
    return 'Confidence $confidence% · disabled';
  }

  @override
  String seamEditorPairCropLabel(int width, int height, int x, int y) {
    return 'Pair crop $width×$height · source ($x, $y)';
  }

  @override
  String get seamEditorReRunAlignment => 'Re-run alignment';

  @override
  String get seamEditorSeamPath => 'Seam path';

  @override
  String get seamEditorSeamLoading => 'Loading source-local seam geometry…';

  @override
  String get seamEditorSeamDrawGuide =>
      'Draw from anywhere in the overlap. The editor extends the polyline exactly to both horizontal edges.';

  @override
  String get seamEditorSeamPathDisabled =>
      'This overlap is wider than the bounded preview; path editing is disabled for this crop.';

  @override
  String get seamEditorStopEditingSeam => 'Stop editing seam';

  @override
  String get seamEditorEditSeamPath => 'Edit seam path';

  @override
  String get seamEditorResetToAutomatic => 'Reset to Automatic';

  @override
  String get seamEditorPixelNudge => 'Pixel nudge';

  @override
  String seamEditorOffsetLabel(String x, String y) {
    return 'Offset: $x, $y px';
  }

  @override
  String get seamEditorFloatingControls => 'Floating controls';

  @override
  String get seamEditorReconstructionMode => 'Reconstruction mode';

  @override
  String get seamEditorReconstructionRemoveRepeated =>
      'Remove repeated controls';

  @override
  String get seamEditorReconstructionKeepOne => 'Keep one representative';

  @override
  String get seamEditorReconstructionPreserve => 'Preserve everything';

  @override
  String get seamEditorReconstructionManual => 'Manual masks';

  @override
  String get seamEditorPaintMaskType => 'Paint mask type';

  @override
  String get seamEditorMaskTypeKeep => 'Keep';

  @override
  String get seamEditorMaskTypeIgnore => 'Ignore';

  @override
  String get seamEditorMaskTypeFloating => 'Floating control';

  @override
  String get seamEditorStopPainting => 'Stop painting';

  @override
  String get seamEditorPaintMaskButton => 'Paint keep / ignore mask';

  @override
  String seamEditorMasksLabel(int count) {
    return 'Masks ($count)';
  }

  @override
  String get seamEditorClearAll => 'Clear all';

  @override
  String get seamEditorMaskListFloating => 'Floating';

  @override
  String seamEditorMaskPosition(
    String type,
    int x,
    int y,
    int width,
    int height,
  ) {
    return '$type ($x,$y) ${width}x$height';
  }

  @override
  String get seamEditorDeleteMask => 'Delete this mask';

  @override
  String seamEditorNudgeBy(String label, int amount) {
    return '$label by $amount';
  }

  @override
  String get seamEditorNudgeUp => 'Nudge up';

  @override
  String get seamEditorNudgeDown => 'Nudge down';

  @override
  String get seamEditorNudgeLeft => 'Nudge left';

  @override
  String get seamEditorNudgeRight => 'Nudge right';

  @override
  String get seamEditorNoticePreviewUpdated => 'Selected-pair preview updated.';

  @override
  String get seamEditorNoticeJoinAccepted => 'Join accepted.';

  @override
  String get seamEditorNoticeJoinRejected => 'Join rejected.';

  @override
  String get seamEditorNoticeFloatingModeSaved =>
      'Floating-control mode saved.';

  @override
  String get seamEditorNoticeAlignmentRerun =>
      'Alignment re-run for this join.';

  @override
  String get seamEditorNoticeSeamReset => 'Seam reset to automatic alignment.';

  @override
  String get seamEditorNoticeMaskDeleted => 'Mask deleted.';

  @override
  String get seamEditorNoticeAllMasksCleared => 'All masks cleared.';

  @override
  String get seamEditorErrorMissingEdges =>
      'This preview does not include both overlap edges.';

  @override
  String get seamEditorResetSeamTitle => 'Reset seam?';

  @override
  String get seamEditorResetSeamMessage =>
      'This will discard all manual edits and restore the automatically computed seam path and alignment for this join.';

  @override
  String get seamEditorEnableRejectedTitle => 'Enable rejected join?';

  @override
  String get seamEditorEnableRejectedMessage =>
      'The engine rejected this alignment. Enabling it is a manual override and may produce an incorrect stitch.';

  @override
  String get seamEditorEnableRejectedButton => 'Enable rejected join';

  @override
  String get seamEditorJoinStatusAccepted => 'Accepted';

  @override
  String get seamEditorJoinStatusReview => 'Review';

  @override
  String get seamEditorJoinStatusRejectedOverlap => 'Rejected: overlap';

  @override
  String get seamEditorJoinStatusRejectedAmbiguous => 'Rejected: ambiguous';

  @override
  String get seamEditorJoinStatusRejectedUnrelated => 'Rejected: unrelated';

  @override
  String get seamEditorJoinStatusRejectedGeometry => 'Rejected: geometry';

  @override
  String get annotationEditorTitle => 'Annotation editor';

  @override
  String get annotationUndo => 'Undo';

  @override
  String get annotationRedo => 'Redo';

  @override
  String get annotationSave => 'Save annotations';

  @override
  String get annotationSaveSuccess => 'Annotations saved to the project.';

  @override
  String get annotationSaveFailed => 'Annotations could not be saved.';

  @override
  String get annotationImageOverlayUnavailable =>
      'Image overlays are unavailable on this platform.';

  @override
  String get annotationImageOverlayCopyFailed =>
      'The image overlay could not be copied into the project.';

  @override
  String get annotationImageOverlayAddFailed =>
      'The selected image could not be added to this project.';

  @override
  String get annotationCanvasCreateFirst =>
      'Create a project before annotating';

  @override
  String get annotationCanvasUnavailable => 'Annotation canvas unavailable';

  @override
  String get annotationCanvasCreateFirstHint =>
      'Review and create the project before editing bounded annotation geometry.';

  @override
  String get annotationPreviewUnavailable => 'Preview image unavailable';

  @override
  String get annotationPreviewLoadFailed =>
      'The project preview could not be loaded. Annotation geometry remains editable.';

  @override
  String get annotationPreviewLoadError =>
      'The project preview could not be loaded.';

  @override
  String get annotationToolSelect => 'Select';

  @override
  String get annotationToolText => 'Text';

  @override
  String get annotationToolLine => 'Line';

  @override
  String get annotationToolArrow => 'Arrow';

  @override
  String get annotationToolRectangle => 'Rectangle';

  @override
  String get annotationToolEllipse => 'Ellipse';

  @override
  String get annotationToolFreehand => 'Freehand';

  @override
  String get annotationToolHighlight => 'Highlight';

  @override
  String get annotationToolBlur => 'Blur';

  @override
  String get annotationToolPixelate => 'Pixelate';

  @override
  String get annotationToolRedact => 'Redact';

  @override
  String get annotationToolImageOverlay => 'Image';

  @override
  String get annotationToolWatermark => 'Watermark';

  @override
  String get annotationToolGenerativeRemoval => 'Remove content';

  @override
  String annotationToolDisabled(String tool) {
    return '$tool requires a loaded project';
  }

  @override
  String annotationColorButton(String color) {
    return '$color annotation color';
  }

  @override
  String annotationFillColorLabel(String color) {
    return '$color fill';
  }

  @override
  String get annotationColorRed => 'Red';

  @override
  String get annotationColorBlue => 'Blue';

  @override
  String get annotationColorGreen => 'Green';

  @override
  String get annotationColorOrange => 'Orange';

  @override
  String get annotationColorBlack => 'Black';

  @override
  String get annotationColorWhite => 'White';

  @override
  String get annotationPropertiesTitle => 'Properties';

  @override
  String annotationPropertiesSelected(String tool) {
    return 'Selected: $tool';
  }

  @override
  String annotationPropertiesTool(String tool) {
    return 'Tool: $tool';
  }

  @override
  String get annotationWatermarkTextLabel => 'Watermark text';

  @override
  String get annotationTextContentLabel => 'Text content';

  @override
  String get annotationTextHint => 'Enter the words to render';

  @override
  String annotationFontSizeLabel(int size) {
    return 'Font size: $size px';
  }

  @override
  String annotationBlurRadiusLabel(int radius) {
    return 'Blur radius: $radius px';
  }

  @override
  String annotationBlockSizeLabel(int size) {
    return 'Block size: $size px';
  }

  @override
  String get annotationNoOverlayImage => 'No overlay image selected.';

  @override
  String annotationProjectAsset(String path) {
    return 'Project asset: $path';
  }

  @override
  String get annotationChooseImage => 'Choose image';

  @override
  String get annotationReplaceImage => 'Replace image';

  @override
  String get annotationFillShape => 'Fill shape';

  @override
  String get annotationFillShapeDescription => 'Uses the selected fill color.';

  @override
  String annotationStrokeWidthLabel(int width) {
    return 'Stroke width: $width px';
  }

  @override
  String annotationOpacityLabel(int percent) {
    return 'Opacity: $percent%';
  }

  @override
  String get annotationDragCreateHint =>
      'Drag on the bounded preview to create. Select an annotation to drag it or pull its corner handle to resize.';

  @override
  String get annotationLoadProjectHint =>
      'Load a created project to edit annotation geometry.';

  @override
  String get annotationGeometryHelp =>
      'Geometry is stored in document pixels and rendered authoritatively by Rust.';

  @override
  String get annotationPropertiesToggle => 'Annotation properties';

  @override
  String get annotationImageUnsupportedFormat =>
      'Image overlays support PNG, JPEG, and WebP project assets. AVIF requires an available decoder.';

  @override
  String get annotationImageNoLongerAvailable =>
      'The selected image is no longer available.';

  @override
  String get annotationProjectDirectoryUnavailable =>
      'The project directory is unavailable.';

  @override
  String get annotationAssetDirectoryEscapes =>
      'The annotation asset directory escapes the project.';

  @override
  String get annotationCopiedAssetEscapes =>
      'The copied annotation asset escapes the project.';

  @override
  String get discoveryNoConfidentSequences => 'No confident sequences found';

  @override
  String get discoveryNoConfidentSequencesMessage =>
      'Rust left these screenshots ungrouped so unrelated images are never combined automatically.';

  @override
  String get discoverySuggestedSequences => 'Suggested sequences';

  @override
  String get discoverySuggestedSequencesHint =>
      'Select one visually ordered sequence to create or review.';

  @override
  String discoverySequenceCardTitle(int number, int count) {
    return 'Sequence $number · $count screenshots';
  }

  @override
  String discoveryConfidenceLabel(int value) {
    return '$value% confidence';
  }

  @override
  String discoveryPositionLabel(int order, String name) {
    return 'Position $order: $name';
  }

  @override
  String discoveryNeedsManualReview(int count) {
    return 'Needs manual review · $count';
  }

  @override
  String get discoveryUngroupedDescription =>
      'These images were ambiguous or unrelated. They are excluded from every automatic project.';

  @override
  String get discoveryReviewManually => 'Review manually';

  @override
  String get discoveryAutomaticSuggestionTitle =>
      'Automatic sequence suggested';

  @override
  String get discoveryAutomaticSuggestionMessage =>
      'This sequence meets the confidence threshold. Create a project to keep the detected order, or review it first.';

  @override
  String discoverySequenceSemantics(int number, int count, int confidence) {
    return 'Sequence $number, $count screenshots, $confidence percent confidence';
  }

  @override
  String discoveryAssetDimensions(int width, int height) {
    final intl.NumberFormat widthNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String widthString = widthNumberFormat.format(width);
    final intl.NumberFormat heightNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String heightString = heightNumberFormat.format(height);

    return '$widthString × $heightString px';
  }

  @override
  String get projectBrowserIndexStatusFailedTitle =>
      'Recent projects need attention';

  @override
  String get projectBrowserIndexStatusFailedMessage =>
      'The recent-project index could not be restored.';

  @override
  String get projectBrowserIndexStatusRebuildingTitle =>
      'Rebuilding recent projects';

  @override
  String get projectBrowserIndexStatusRebuildingMessage =>
      'The auxiliary index is being recreated from portable project folders. Project data remains unchanged.';

  @override
  String get projectBrowserIndexStatusLoadingTitle => 'Loading recent projects';

  @override
  String get projectBrowserIndexStatusLoadingMessage =>
      'Checking the application index before projects are restored.';

  @override
  String get dropImagesToImport => 'Drop images to import';

  @override
  String get advancedToolsImportIntoStitcher => 'Import into Stitcher';

  @override
  String get advancedToolsImportRecording => 'Import recording into Stitcher';

  @override
  String get importVideoStagingUnavailable =>
      'Recording staging is unavailable on this platform. Install the media tools or select screenshots manually.';

  @override
  String get importVideoDirectStagingUnsupported =>
      'Direct import of captured recordings is unavailable on this platform. Use \"Import screen recording\" or choose images manually.';

  @override
  String get importVideoBackendUnavailable =>
      'Desktop video import requires FFmpeg and FFprobe. Install both tools or configure STITCHER_FFMPEG and STITCHER_FFPROBE.';

  @override
  String get importVideoSourceMissing =>
      'The screen recording file is no longer available.';

  @override
  String get advancedToolsMockupFitCoverTop => 'Cover top';

  @override
  String get advancedToolsMockupFitCover => 'Cover';

  @override
  String get advancedToolsMockupFitContain => 'Contain';

  @override
  String get advancedToolsMockupExport => 'Export mockup';

  @override
  String get advancedToolsMockupOpenProjectHint =>
      'Open or create a project to export a device mockup.';

  @override
  String get advancedToolsMockupRequiresEngine =>
      'Connect the Rust image engine to export a device mockup.';

  @override
  String get advancedToolsMockupDestinationUnavailable =>
      'File export destination selection is unavailable on this platform.';

  @override
  String advancedToolsMockupExported(int width, int height, String path) {
    return 'Exported mockup ($width × $height) to $path';
  }

  @override
  String get advancedToolsOpenFolder => 'Open folder';

  @override
  String get advancedToolsConfigure => 'Configure…';

  @override
  String get advancedToolsClearConfiguration => 'Clear';

  @override
  String get advancedToolsSave => 'Save';

  @override
  String get advancedToolsCloudConfigureHint =>
      'Configure an HTTPS sync endpoint and session token.';

  @override
  String get advancedToolsCloudNeedsProjectHint =>
      'Open or create a project to push or pull sync data.';

  @override
  String get advancedToolsCloudEndpointLabel => 'HTTPS sync endpoint URL';

  @override
  String get advancedToolsCloudConfigTitle => 'Configure cloud synchronization';

  @override
  String get advancedToolsCloudConfigDescription =>
      'Enter your sync server URL and a session bearer token.';

  @override
  String get advancedToolsPluginsConfigureHint =>
      'Configure an HTTPS plugin catalog URL and session token.';

  @override
  String get advancedToolsPluginsEndpointLabel => 'HTTPS plugin catalog URL';

  @override
  String get advancedToolsPluginsConfigTitle => 'Configure plugin catalog';

  @override
  String get advancedToolsPluginsConfigDescription =>
      'Enter your plugin catalog JSON URL and a session bearer token.';

  @override
  String advancedToolsConfiguredEndpoint(String endpoint) {
    return 'Endpoint: $endpoint';
  }

  @override
  String get advancedToolsBearerTokenLabel => 'Bearer token';

  @override
  String get advancedToolsBearerTokenHelper =>
      'Kept in memory for this session only and never written to disk.';

  @override
  String get advancedToolsConfigInvalidUrl =>
      'Enter a valid HTTPS URL without embedded credentials.';

  @override
  String get advancedToolsConfigEmptyToken => 'Enter a non-empty bearer token.';
}
