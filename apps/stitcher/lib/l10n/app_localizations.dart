import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_es.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('es'),
  ];

  /// No description provided for @appTitle.
  ///
  /// In en, this message translates to:
  /// **'Stitcher'**
  String get appTitle;

  /// No description provided for @projects.
  ///
  /// In en, this message translates to:
  /// **'Projects'**
  String get projects;

  /// No description provided for @recent.
  ///
  /// In en, this message translates to:
  /// **'Recent'**
  String get recent;

  /// No description provided for @settings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settings;

  /// No description provided for @importImages.
  ///
  /// In en, this message translates to:
  /// **'Import images'**
  String get importImages;

  /// No description provided for @newProject.
  ///
  /// In en, this message translates to:
  /// **'New project'**
  String get newProject;

  /// No description provided for @recentScreenshotsTitle.
  ///
  /// In en, this message translates to:
  /// **'Recent screenshots'**
  String get recentScreenshotsTitle;

  /// No description provided for @refreshRecentScreenshots.
  ///
  /// In en, this message translates to:
  /// **'Refresh recent screenshots'**
  String get refreshRecentScreenshots;

  /// No description provided for @scanningRecentScreenshots.
  ///
  /// In en, this message translates to:
  /// **'Scanning recent screenshots'**
  String get scanningRecentScreenshots;

  /// No description provided for @noRecentScreenshots.
  ///
  /// In en, this message translates to:
  /// **'No recent screenshots found'**
  String get noRecentScreenshots;

  /// No description provided for @recentScreenshotCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No recent screenshots} =1{1 recent screenshot} other{{count} recent screenshots}}'**
  String recentScreenshotCount(int count);

  /// No description provided for @loadingSettings.
  ///
  /// In en, this message translates to:
  /// **'Loading Stitcher settings'**
  String get loadingSettings;

  /// No description provided for @onboardingStitchTitle.
  ///
  /// In en, this message translates to:
  /// **'Stitch Screenshots'**
  String get onboardingStitchTitle;

  /// No description provided for @onboardingStitchDescription.
  ///
  /// In en, this message translates to:
  /// **'Automatically combine scrolling screenshots into one seamless image.'**
  String get onboardingStitchDescription;

  /// No description provided for @onboardingAlignmentTitle.
  ///
  /// In en, this message translates to:
  /// **'Smart Alignment'**
  String get onboardingAlignmentTitle;

  /// No description provided for @onboardingAlignmentDescription.
  ///
  /// In en, this message translates to:
  /// **'Phase correlation and local motion detection find the best overlap.'**
  String get onboardingAlignmentDescription;

  /// No description provided for @onboardingExportTitle.
  ///
  /// In en, this message translates to:
  /// **'Edit & Export'**
  String get onboardingExportTitle;

  /// No description provided for @onboardingExportSlicedDescription.
  ///
  /// In en, this message translates to:
  /// **'Adjust seams, add annotations, and export to PNG, JPEG, PDF, or sliced images.'**
  String get onboardingExportSlicedDescription;

  /// No description provided for @onboardingExportDescription.
  ///
  /// In en, this message translates to:
  /// **'Adjust seams, add annotations, and export to the formats supported by this platform.'**
  String get onboardingExportDescription;

  /// No description provided for @next.
  ///
  /// In en, this message translates to:
  /// **'Next'**
  String get next;

  /// No description provided for @getStarted.
  ///
  /// In en, this message translates to:
  /// **'Get Started'**
  String get getStarted;

  /// No description provided for @skip.
  ///
  /// In en, this message translates to:
  /// **'Skip'**
  String get skip;

  /// No description provided for @pageOfPages.
  ///
  /// In en, this message translates to:
  /// **'Page {page} of {pageCount}'**
  String pageOfPages(int page, int pageCount);

  /// No description provided for @projectBrowserSettingsTooltip.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get projectBrowserSettingsTooltip;

  /// No description provided for @projectBrowserCreateFirstTitle.
  ///
  /// In en, this message translates to:
  /// **'Create your first stitch'**
  String get projectBrowserCreateFirstTitle;

  /// No description provided for @projectBrowserIconLabel.
  ///
  /// In en, this message translates to:
  /// **'Screenshot stitching'**
  String get projectBrowserIconLabel;

  /// No description provided for @projectBrowserCreateFirstDescription.
  ///
  /// In en, this message translates to:
  /// **'Import screenshots, review their order, then let the shared Rust engine align them.'**
  String get projectBrowserCreateFirstDescription;

  /// No description provided for @projectBrowserEngineUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Image engine unavailable'**
  String get projectBrowserEngineUnavailableTitle;

  /// No description provided for @projectBrowserProjectRecoveryFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Project recovery failed'**
  String get projectBrowserProjectRecoveryFailedTitle;

  /// No description provided for @projectBrowserOpenFailedMessage.
  ///
  /// In en, this message translates to:
  /// **'The project could not be opened or recovered.'**
  String get projectBrowserOpenFailedMessage;

  /// No description provided for @projectBrowserRecoveredTitle.
  ///
  /// In en, this message translates to:
  /// **'Recovered project'**
  String get projectBrowserRecoveredTitle;

  /// No description provided for @projectBrowserRecoveredMessage.
  ///
  /// In en, this message translates to:
  /// **'Opened from the latest recovery copy.'**
  String get projectBrowserRecoveredMessage;

  /// No description provided for @projectBrowserOpenProjectLabel.
  ///
  /// In en, this message translates to:
  /// **'Open project {name}'**
  String projectBrowserOpenProjectLabel(Object name);

  /// No description provided for @projectBrowserProjectMeta.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 source} other{{count} sources}} · {opened}'**
  String projectBrowserProjectMeta(int count, String opened);

  /// No description provided for @settingsSavedTitle.
  ///
  /// In en, this message translates to:
  /// **'Saved on this device'**
  String get settingsSavedTitle;

  /// No description provided for @settingsSessionOnlyTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings are session-only'**
  String get settingsSessionOnlyTitle;

  /// No description provided for @settingsSavedMessage.
  ///
  /// In en, this message translates to:
  /// **'Drift stores app preferences, recent projects, and watched folders. Editable project data remains in project.json.'**
  String get settingsSavedMessage;

  /// No description provided for @settingsSessionOnlyMessage.
  ///
  /// In en, this message translates to:
  /// **'Persistent storage is unavailable on this platform. Values reset when the application closes.'**
  String get settingsSessionOnlyMessage;

  /// No description provided for @settingsPersistenceProblemTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings persistence problem'**
  String get settingsPersistenceProblemTitle;

  /// No description provided for @settingsProblemTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings problem'**
  String get settingsProblemTitle;

  /// No description provided for @settingsStorageSection.
  ///
  /// In en, this message translates to:
  /// **'Storage'**
  String get settingsStorageSection;

  /// No description provided for @settingsCopySourcesTitle.
  ///
  /// In en, this message translates to:
  /// **'Copy sources into project'**
  String get settingsCopySourcesTitle;

  /// No description provided for @settingsCopySourcesRequired.
  ///
  /// In en, this message translates to:
  /// **'Required on this platform so the Rust engine receives portable local files.'**
  String get settingsCopySourcesRequired;

  /// No description provided for @settingsCopySourcesOptional.
  ///
  /// In en, this message translates to:
  /// **'Safer and portable. Turn off later to reference desktop files in place.'**
  String get settingsCopySourcesOptional;

  /// No description provided for @settingsWatchedFoldersSection.
  ///
  /// In en, this message translates to:
  /// **'Watched folders'**
  String get settingsWatchedFoldersSection;

  /// No description provided for @settingsWatchingUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Folder watching is not available'**
  String get settingsWatchingUnavailableTitle;

  /// No description provided for @settingsWatchingUnavailableMessage.
  ///
  /// In en, this message translates to:
  /// **'Use recent screenshot discovery or the system image picker.'**
  String get settingsWatchingUnavailableMessage;

  /// No description provided for @settingsStopWatchingTooltip.
  ///
  /// In en, this message translates to:
  /// **'Stop watching {folder}'**
  String settingsStopWatchingTooltip(String folder);

  /// No description provided for @settingsAddWatchedFolderTitle.
  ///
  /// In en, this message translates to:
  /// **'Add watched folder'**
  String get settingsAddWatchedFolderTitle;

  /// No description provided for @settingsAddWatchedFolderMessage.
  ///
  /// In en, this message translates to:
  /// **'Access is requested through the system folder picker.'**
  String get settingsAddWatchedFolderMessage;

  /// No description provided for @settingsProcessingSection.
  ///
  /// In en, this message translates to:
  /// **'Processing'**
  String get settingsProcessingSection;

  /// No description provided for @settingsMemoryBudgetTitle.
  ///
  /// In en, this message translates to:
  /// **'Memory budget'**
  String get settingsMemoryBudgetTitle;

  /// No description provided for @settingsMemoryBudgetMessage.
  ///
  /// In en, this message translates to:
  /// **'{memory} MiB maximum working set target'**
  String settingsMemoryBudgetMessage(int memory);

  /// No description provided for @settingsMemoryOption.
  ///
  /// In en, this message translates to:
  /// **'{memory} MiB'**
  String settingsMemoryOption(int memory);

  /// No description provided for @settingsMemoryOptionGiB.
  ///
  /// In en, this message translates to:
  /// **'1 GiB'**
  String get settingsMemoryOptionGiB;

  /// No description provided for @settingsAutomaticDiscoveryTitle.
  ///
  /// In en, this message translates to:
  /// **'Automatic screenshot discovery'**
  String get settingsAutomaticDiscoveryTitle;

  /// No description provided for @settingsAutomaticDiscoveryMessage.
  ///
  /// In en, this message translates to:
  /// **'Check recent screenshots on launch or foreground.'**
  String get settingsAutomaticDiscoveryMessage;

  /// No description provided for @settingsFloatingUiTitle.
  ///
  /// In en, this message translates to:
  /// **'Floating UI removal'**
  String get settingsFloatingUiTitle;

  /// No description provided for @settingsFloatingUiMessage.
  ///
  /// In en, this message translates to:
  /// **'Detect repeated fixed overlays during alignment.'**
  String get settingsFloatingUiMessage;

  /// No description provided for @settingsPrivacySection.
  ///
  /// In en, this message translates to:
  /// **'Privacy and about'**
  String get settingsPrivacySection;

  /// No description provided for @settingsOfflineTitle.
  ///
  /// In en, this message translates to:
  /// **'Offline by design'**
  String get settingsOfflineTitle;

  /// No description provided for @settingsOfflineMessage.
  ///
  /// In en, this message translates to:
  /// **'No account, ads, telemetry, cloud upload, or added watermark. Platform: {platform}.'**
  String settingsOfflineMessage(String platform);

  /// No description provided for @settingsVersion.
  ///
  /// In en, this message translates to:
  /// **'Version 0.1.0 foundation build'**
  String get settingsVersion;

  /// No description provided for @settingsRestoreFailed.
  ///
  /// In en, this message translates to:
  /// **'Saved watched folders could not be restored.'**
  String get settingsRestoreFailed;

  /// No description provided for @settingsFolderSelectionFailed.
  ///
  /// In en, this message translates to:
  /// **'The selected folder could not be watched.'**
  String get settingsFolderSelectionFailed;

  /// No description provided for @settingsFolderListUpdateFailed.
  ///
  /// In en, this message translates to:
  /// **'The watched-folder list could not be updated.'**
  String get settingsFolderListUpdateFailed;

  /// No description provided for @settingsSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'A settings change could not be saved.'**
  String get settingsSaveFailed;

  /// No description provided for @importChooseTitle.
  ///
  /// In en, this message translates to:
  /// **'Choose screenshots in document order'**
  String get importChooseTitle;

  /// No description provided for @importChooseDescription.
  ///
  /// In en, this message translates to:
  /// **'You can reorder the selection before asking the image engine to create a project.'**
  String get importChooseDescription;

  /// No description provided for @importUntitledProject.
  ///
  /// In en, this message translates to:
  /// **'Untitled stitch'**
  String get importUntitledProject;

  /// No description provided for @importProjectNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Project name'**
  String get importProjectNameLabel;

  /// No description provided for @importProjectNameHelper.
  ///
  /// In en, this message translates to:
  /// **'Stored in project.json after the Rust bridge is connected.'**
  String get importProjectNameHelper;

  /// No description provided for @importProjectUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Project creation unavailable'**
  String get importProjectUnavailableTitle;

  /// No description provided for @importProblemTitle.
  ///
  /// In en, this message translates to:
  /// **'Import problem'**
  String get importProblemTitle;

  /// No description provided for @importSelectImagesLabel.
  ///
  /// In en, this message translates to:
  /// **'Select screenshot images'**
  String get importSelectImagesLabel;

  /// No description provided for @importOpeningPicker.
  ///
  /// In en, this message translates to:
  /// **'Opening image picker…'**
  String get importOpeningPicker;

  /// No description provided for @importSelectImages.
  ///
  /// In en, this message translates to:
  /// **'Select images'**
  String get importSelectImages;

  /// No description provided for @importPickerHint.
  ///
  /// In en, this message translates to:
  /// **'PNG or JPEG from the system picker'**
  String get importPickerHint;

  /// No description provided for @importPasteImage.
  ///
  /// In en, this message translates to:
  /// **'Paste image'**
  String get importPasteImage;

  /// No description provided for @importScreenRecording.
  ///
  /// In en, this message translates to:
  /// **'Import screen recording'**
  String get importScreenRecording;

  /// No description provided for @importVideoReadyTitle.
  ///
  /// In en, this message translates to:
  /// **'Recording ready'**
  String get importVideoReadyTitle;

  /// No description provided for @importAddImages.
  ///
  /// In en, this message translates to:
  /// **'Add images'**
  String get importAddImages;

  /// No description provided for @importReviewSelection.
  ///
  /// In en, this message translates to:
  /// **'Review selection'**
  String get importReviewSelection;

  /// No description provided for @importCreateProject.
  ///
  /// In en, this message translates to:
  /// **'Create project'**
  String get importCreateProject;

  /// No description provided for @importRequiresRustBridge.
  ///
  /// In en, this message translates to:
  /// **'Requires the Rust bridge'**
  String get importRequiresRustBridge;

  /// No description provided for @importWorking.
  ///
  /// In en, this message translates to:
  /// **'Working…'**
  String get importWorking;

  /// No description provided for @importCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get importCancel;

  /// No description provided for @importCancelFailed.
  ///
  /// In en, this message translates to:
  /// **'The active operation could not be cancelled.'**
  String get importCancelFailed;

  /// No description provided for @importWaitOrCancel.
  ///
  /// In en, this message translates to:
  /// **'Wait for the current import to finish, or cancel it before leaving.'**
  String get importWaitOrCancel;

  /// No description provided for @importUnavailableMessage.
  ///
  /// In en, this message translates to:
  /// **'Image import is not available on this platform.'**
  String get importUnavailableMessage;

  /// No description provided for @importSelecting.
  ///
  /// In en, this message translates to:
  /// **'Selecting images…'**
  String get importSelecting;

  /// No description provided for @importSelectionFailed.
  ///
  /// In en, this message translates to:
  /// **'Image selection failed'**
  String get importSelectionFailed;

  /// No description provided for @importSelectionRetry.
  ///
  /// In en, this message translates to:
  /// **'Images could not be selected. Try again.'**
  String get importSelectionRetry;

  /// No description provided for @importClipboardReading.
  ///
  /// In en, this message translates to:
  /// **'Reading clipboard image…'**
  String get importClipboardReading;

  /// No description provided for @importClipboardMissing.
  ///
  /// In en, this message translates to:
  /// **'No image found on the clipboard'**
  String get importClipboardMissing;

  /// No description provided for @importClipboardHint.
  ///
  /// In en, this message translates to:
  /// **'Copy a PNG or JPEG image, then try again.'**
  String get importClipboardHint;

  /// No description provided for @importClipboardFailed.
  ///
  /// In en, this message translates to:
  /// **'Clipboard import failed'**
  String get importClipboardFailed;

  /// No description provided for @importCreating.
  ///
  /// In en, this message translates to:
  /// **'Creating project…'**
  String get importCreating;

  /// No description provided for @importAnalyzing.
  ///
  /// In en, this message translates to:
  /// **'Analyzing project…'**
  String get importAnalyzing;

  /// No description provided for @importAnalysisComplete.
  ///
  /// In en, this message translates to:
  /// **'Analysis complete'**
  String get importAnalysisComplete;

  /// No description provided for @importCreationFailed.
  ///
  /// In en, this message translates to:
  /// **'Project creation failed'**
  String get importCreationFailed;

  /// No description provided for @importCreationNoFilesChanged.
  ///
  /// In en, this message translates to:
  /// **'The project could not be created. No source files were changed.'**
  String get importCreationNoFilesChanged;

  /// No description provided for @importAnalysisFailed.
  ///
  /// In en, this message translates to:
  /// **'Project analysis did not complete.'**
  String get importAnalysisFailed;

  /// No description provided for @importDropHint.
  ///
  /// In en, this message translates to:
  /// **'Drop PNG or JPEG image files to import them.'**
  String get importDropHint;

  /// No description provided for @importDimensionsPending.
  ///
  /// In en, this message translates to:
  /// **'Dimensions read during analysis'**
  String get importDimensionsPending;

  /// No description provided for @importAssetMeta.
  ///
  /// In en, this message translates to:
  /// **'{dimensions} · {size} MB'**
  String importAssetMeta(String dimensions, String size);

  /// No description provided for @importRemoveTooltip.
  ///
  /// In en, this message translates to:
  /// **'Remove {name}'**
  String importRemoveTooltip(String name);

  /// No description provided for @discoveryUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Discovery unavailable'**
  String get discoveryUnavailableTitle;

  /// No description provided for @discoveryLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Recent screenshots could not be loaded.'**
  String get discoveryLoadFailed;

  /// No description provided for @discoveryRetry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get discoveryRetry;

  /// No description provided for @discoveryRefresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get discoveryRefresh;

  /// No description provided for @discoveryPullToRefresh.
  ///
  /// In en, this message translates to:
  /// **'Pull to refresh or use New project to choose images manually.'**
  String get discoveryPullToRefresh;

  /// No description provided for @discoveryCreateProject.
  ///
  /// In en, this message translates to:
  /// **'Create project'**
  String get discoveryCreateProject;

  /// No description provided for @discoveryReview.
  ///
  /// In en, this message translates to:
  /// **'Review'**
  String get discoveryReview;

  /// No description provided for @discoveryScreenshotLabel.
  ///
  /// In en, this message translates to:
  /// **'Screenshot {number}: {name}'**
  String discoveryScreenshotLabel(int number, String name);

  /// No description provided for @homePlatformActionFailed.
  ///
  /// In en, this message translates to:
  /// **'The platform action could not be completed.'**
  String get homePlatformActionFailed;

  /// No description provided for @commonCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get commonCancel;

  /// No description provided for @commonRetry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get commonRetry;

  /// No description provided for @commonPercent.
  ///
  /// In en, this message translates to:
  /// **'{value}%'**
  String commonPercent(int value);

  /// No description provided for @commonPercentSemantics.
  ///
  /// In en, this message translates to:
  /// **'{value} percent'**
  String commonPercentSemantics(int value);

  /// No description provided for @commonPixelValue.
  ///
  /// In en, this message translates to:
  /// **'{value} px'**
  String commonPixelValue(int value);

  /// No description provided for @commonNumber.
  ///
  /// In en, this message translates to:
  /// **'{value}'**
  String commonNumber(int value);

  /// No description provided for @composerCreateBeforeCropping.
  ///
  /// In en, this message translates to:
  /// **'Create and analyze a project before cropping.'**
  String get composerCreateBeforeCropping;

  /// No description provided for @composerCreateBeforeReordering.
  ///
  /// In en, this message translates to:
  /// **'Create the project before changing source order.'**
  String get composerCreateBeforeReordering;

  /// No description provided for @composerNeedTwoSourcesToReorder.
  ///
  /// In en, this message translates to:
  /// **'Add at least two sources before changing their order.'**
  String get composerNeedTwoSourcesToReorder;

  /// No description provided for @composerReorderAnalysisFailed.
  ///
  /// In en, this message translates to:
  /// **'The source order was saved, but its joins could not be analyzed.'**
  String get composerReorderAnalysisFailed;

  /// No description provided for @composerReorderCropReset.
  ///
  /// In en, this message translates to:
  /// **'Source order saved. The crop was reset because document geometry changed.'**
  String get composerReorderCropReset;

  /// No description provided for @composerReorderSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'The source order could not be saved. The project was left unchanged.'**
  String get composerReorderSaveFailed;

  /// No description provided for @composerAddedImagesAnalysisFailed.
  ///
  /// In en, this message translates to:
  /// **'The added images could not be analyzed.'**
  String get composerAddedImagesAnalysisFailed;

  /// No description provided for @composerDropImportFailed.
  ///
  /// In en, this message translates to:
  /// **'The dropped images could not be imported.'**
  String get composerDropImportFailed;

  /// No description provided for @composerOperationFailedWithDetail.
  ///
  /// In en, this message translates to:
  /// **'The image engine reported: {detail}'**
  String composerOperationFailedWithDetail(String detail);

  /// No description provided for @composerPlatformActionFailedWithDetail.
  ///
  /// In en, this message translates to:
  /// **'The platform service reported: {detail}'**
  String composerPlatformActionFailedWithDetail(String detail);

  /// No description provided for @composerFileMenu.
  ///
  /// In en, this message translates to:
  /// **'File'**
  String get composerFileMenu;

  /// No description provided for @composerSaveAsMenu.
  ///
  /// In en, this message translates to:
  /// **'Save As…'**
  String get composerSaveAsMenu;

  /// No description provided for @composerExportMenu.
  ///
  /// In en, this message translates to:
  /// **'Export…'**
  String get composerExportMenu;

  /// No description provided for @composerCloseProjectMenu.
  ///
  /// In en, this message translates to:
  /// **'Close Project'**
  String get composerCloseProjectMenu;

  /// No description provided for @composerCompositionLayoutTooltip.
  ///
  /// In en, this message translates to:
  /// **'Composition layout'**
  String get composerCompositionLayoutTooltip;

  /// No description provided for @composerModeSmartVertical.
  ///
  /// In en, this message translates to:
  /// **'Smart vertical'**
  String get composerModeSmartVertical;

  /// No description provided for @composerModeVertical.
  ///
  /// In en, this message translates to:
  /// **'Plain vertical'**
  String get composerModeVertical;

  /// No description provided for @composerModeHorizontal.
  ///
  /// In en, this message translates to:
  /// **'Plain horizontal'**
  String get composerModeHorizontal;

  /// No description provided for @composerImportingDroppedImagesSemantics.
  ///
  /// In en, this message translates to:
  /// **'Importing dropped images'**
  String get composerImportingDroppedImagesSemantics;

  /// No description provided for @composerUpdatingSourceOrderSemantics.
  ///
  /// In en, this message translates to:
  /// **'Updating project source order'**
  String get composerUpdatingSourceOrderSemantics;

  /// No description provided for @composerSourceOrderProblemTitle.
  ///
  /// In en, this message translates to:
  /// **'Source order problem'**
  String get composerSourceOrderProblemTitle;

  /// No description provided for @composerDropImportProblemTitle.
  ///
  /// In en, this message translates to:
  /// **'Drop import problem'**
  String get composerDropImportProblemTitle;

  /// No description provided for @composerRecoveredBackupTitle.
  ///
  /// In en, this message translates to:
  /// **'Recovered project backup'**
  String get composerRecoveredBackupTitle;

  /// No description provided for @composerRecoveredBackupMessage.
  ///
  /// In en, this message translates to:
  /// **'The primary project file was damaged; this session uses the latest recovery copy.'**
  String get composerRecoveredBackupMessage;

  /// No description provided for @composerCropWholeNumberError.
  ///
  /// In en, this message translates to:
  /// **'Enter whole-number crop bounds.'**
  String get composerCropWholeNumberError;

  /// No description provided for @composerCropInsideCanvasError.
  ///
  /// In en, this message translates to:
  /// **'Crop must stay inside the project canvas.'**
  String get composerCropInsideCanvasError;

  /// No description provided for @composerCropDocumentTitle.
  ///
  /// In en, this message translates to:
  /// **'Crop document'**
  String get composerCropDocumentTitle;

  /// No description provided for @composerCanvasDimensions.
  ///
  /// In en, this message translates to:
  /// **'Canvas: {width} × {height} px'**
  String composerCanvasDimensions(int width, int height);

  /// No description provided for @composerCropXLabel.
  ///
  /// In en, this message translates to:
  /// **'X'**
  String get composerCropXLabel;

  /// No description provided for @composerCropYLabel.
  ///
  /// In en, this message translates to:
  /// **'Y'**
  String get composerCropYLabel;

  /// No description provided for @composerCropWidthLabel.
  ///
  /// In en, this message translates to:
  /// **'Width'**
  String get composerCropWidthLabel;

  /// No description provided for @composerCropHeightLabel.
  ///
  /// In en, this message translates to:
  /// **'Height'**
  String get composerCropHeightLabel;

  /// No description provided for @composerUseFullCanvas.
  ///
  /// In en, this message translates to:
  /// **'Use full canvas'**
  String get composerUseFullCanvas;

  /// No description provided for @composerApplyCrop.
  ///
  /// In en, this message translates to:
  /// **'Apply crop'**
  String get composerApplyCrop;

  /// No description provided for @composerSourcesCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No sources} =1{1 source} other{{count} sources}}'**
  String composerSourcesCount(int count);

  /// No description provided for @composerNoSourcesLoaded.
  ///
  /// In en, this message translates to:
  /// **'No sources loaded'**
  String get composerNoSourcesLoaded;

  /// No description provided for @composerSourceNumber.
  ///
  /// In en, this message translates to:
  /// **'Source {number}'**
  String composerSourceNumber(int number);

  /// No description provided for @composerInspectAndReorderSources.
  ///
  /// In en, this message translates to:
  /// **'Tap to inspect and reorder the saved project.'**
  String get composerInspectAndReorderSources;

  /// No description provided for @composerOrderEditableAfterCreation.
  ///
  /// In en, this message translates to:
  /// **'Source order becomes editable after project creation.'**
  String get composerOrderEditableAfterCreation;

  /// No description provided for @composerReorderSourcesTitle.
  ///
  /// In en, this message translates to:
  /// **'Reorder project sources'**
  String get composerReorderSourcesTitle;

  /// No description provided for @composerSaveOrder.
  ///
  /// In en, this message translates to:
  /// **'Save order'**
  String get composerSaveOrder;

  /// No description provided for @composerSourceDimensions.
  ///
  /// In en, this message translates to:
  /// **'{width} × {height} px'**
  String composerSourceDimensions(int width, int height);

  /// No description provided for @composerPreviewUnavailableSemantics.
  ///
  /// In en, this message translates to:
  /// **'Stitched document preview unavailable'**
  String get composerPreviewUnavailableSemantics;

  /// No description provided for @composerPreviewSemantics.
  ///
  /// In en, this message translates to:
  /// **'Stitched document preview'**
  String get composerPreviewSemantics;

  /// No description provided for @composerCollapsePreviewTooltip.
  ///
  /// In en, this message translates to:
  /// **'Collapse preview'**
  String get composerCollapsePreviewTooltip;

  /// No description provided for @composerExpandPreviewTooltip.
  ///
  /// In en, this message translates to:
  /// **'Expand preview'**
  String get composerExpandPreviewTooltip;

  /// No description provided for @composerZoom.
  ///
  /// In en, this message translates to:
  /// **'Zoom {value}%'**
  String composerZoom(int value);

  /// No description provided for @composerCreateForPreview.
  ///
  /// In en, this message translates to:
  /// **'Create this reviewed selection to render a bounded preview.'**
  String get composerCreateForPreview;

  /// No description provided for @composerPreviewUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Preview unavailable'**
  String get composerPreviewUnavailableTitle;

  /// No description provided for @composerRenderingPreviewSemantics.
  ///
  /// In en, this message translates to:
  /// **'Rendering bounded preview'**
  String get composerRenderingPreviewSemantics;

  /// No description provided for @composerPreviewRenderFailed.
  ///
  /// In en, this message translates to:
  /// **'The bounded preview could not be rendered.'**
  String get composerPreviewRenderFailed;

  /// No description provided for @composerPreviewFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Preview failed'**
  String get composerPreviewFailedTitle;

  /// No description provided for @composerPreviewFileOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'The rendered preview file could not be opened.'**
  String get composerPreviewFileOpenFailed;

  /// No description provided for @composerRefreshPreview.
  ///
  /// In en, this message translates to:
  /// **'Refresh preview'**
  String get composerRefreshPreview;

  /// No description provided for @composerUpdateFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Composer update failed'**
  String get composerUpdateFailedTitle;

  /// No description provided for @composerLayoutTitle.
  ///
  /// In en, this message translates to:
  /// **'Layout'**
  String get composerLayoutTitle;

  /// No description provided for @composerSetCrop.
  ///
  /// In en, this message translates to:
  /// **'Set crop'**
  String get composerSetCrop;

  /// No description provided for @composerEditCrop.
  ///
  /// In en, this message translates to:
  /// **'Edit crop'**
  String get composerEditCrop;

  /// No description provided for @composerEngineStatusTitle.
  ///
  /// In en, this message translates to:
  /// **'Engine status'**
  String get composerEngineStatusTitle;

  /// No description provided for @composerEngineReady.
  ///
  /// In en, this message translates to:
  /// **'Image engine ready.'**
  String get composerEngineReady;

  /// No description provided for @composerEngineConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting to the image engine…'**
  String get composerEngineConnecting;

  /// No description provided for @composerEngineUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The image engine is unavailable.'**
  String get composerEngineUnavailable;

  /// No description provided for @composerJoinAnalysisTitle.
  ///
  /// In en, this message translates to:
  /// **'Join analysis'**
  String get composerJoinAnalysisTitle;

  /// No description provided for @composerAcceptedJoins.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{0 accepted} =1{1 accepted} other{{count} accepted}}'**
  String composerAcceptedJoins(int count);

  /// No description provided for @composerReviewJoins.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{0 to review} =1{1 to review} other{{count} to review}}'**
  String composerReviewJoins(int count);

  /// No description provided for @composerRejectedJoins.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{0 rejected} =1{1 rejected} other{{count} rejected}}'**
  String composerRejectedJoins(int count);

  /// No description provided for @composerJoinNumber.
  ///
  /// In en, this message translates to:
  /// **'Join {number}'**
  String composerJoinNumber(int number);

  /// No description provided for @composerJoinAccepted.
  ///
  /// In en, this message translates to:
  /// **'Accepted'**
  String get composerJoinAccepted;

  /// No description provided for @composerJoinReviewRecommended.
  ///
  /// In en, this message translates to:
  /// **'Review recommended'**
  String get composerJoinReviewRecommended;

  /// No description provided for @composerJoinRejectedInsufficientOverlap.
  ///
  /// In en, this message translates to:
  /// **'Rejected: insufficient overlap'**
  String get composerJoinRejectedInsufficientOverlap;

  /// No description provided for @composerJoinRejectedAmbiguous.
  ///
  /// In en, this message translates to:
  /// **'Rejected: ambiguous alignment'**
  String get composerJoinRejectedAmbiguous;

  /// No description provided for @composerJoinRejectedUnrelated.
  ///
  /// In en, this message translates to:
  /// **'Rejected: unrelated images'**
  String get composerJoinRejectedUnrelated;

  /// No description provided for @composerJoinRejectedUnsupportedGeometry.
  ///
  /// In en, this message translates to:
  /// **'Rejected: unsupported geometry'**
  String get composerJoinRejectedUnsupportedGeometry;

  /// No description provided for @composerSeams.
  ///
  /// In en, this message translates to:
  /// **'Seams'**
  String get composerSeams;

  /// No description provided for @composerAnnotate.
  ///
  /// In en, this message translates to:
  /// **'Annotate'**
  String get composerAnnotate;

  /// No description provided for @composerCrop.
  ///
  /// In en, this message translates to:
  /// **'Crop'**
  String get composerCrop;

  /// No description provided for @composerExport.
  ///
  /// In en, this message translates to:
  /// **'Export'**
  String get composerExport;

  /// No description provided for @composerCropBoundsShortcut.
  ///
  /// In en, this message translates to:
  /// **'Crop bounds'**
  String get composerCropBoundsShortcut;

  /// No description provided for @composerSeamsShortcut.
  ///
  /// In en, this message translates to:
  /// **'Ctrl+1'**
  String get composerSeamsShortcut;

  /// No description provided for @composerAnnotationsShortcut.
  ///
  /// In en, this message translates to:
  /// **'Ctrl+2'**
  String get composerAnnotationsShortcut;

  /// No description provided for @composerExportShortcut.
  ///
  /// In en, this message translates to:
  /// **'Ctrl+E'**
  String get composerExportShortcut;

  /// No description provided for @composerToolbarTooltip.
  ///
  /// In en, this message translates to:
  /// **'{label} · {shortcut}'**
  String composerToolbarTooltip(String label, String shortcut);

  /// No description provided for @exportTitle.
  ///
  /// In en, this message translates to:
  /// **'Export'**
  String get exportTitle;

  /// No description provided for @exportPreparing.
  ///
  /// In en, this message translates to:
  /// **'Preparing export…'**
  String get exportPreparing;

  /// No description provided for @exportUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Export unavailable'**
  String get exportUnavailable;

  /// No description provided for @exportDestinationFailed.
  ///
  /// In en, this message translates to:
  /// **'Export destination failed'**
  String get exportDestinationFailed;

  /// No description provided for @exportFailed.
  ///
  /// In en, this message translates to:
  /// **'Export failed'**
  String get exportFailed;

  /// No description provided for @exportDestinationNotReplaced.
  ///
  /// In en, this message translates to:
  /// **'The export failed. The destination was not replaced.'**
  String get exportDestinationNotReplaced;

  /// No description provided for @exportPreviewLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'The bounded preview could not be loaded.'**
  String get exportPreviewLoadFailed;

  /// No description provided for @exportCreateProjectBeforeExporting.
  ///
  /// In en, this message translates to:
  /// **'Create a project before exporting'**
  String get exportCreateProjectBeforeExporting;

  /// No description provided for @exportReviewedSelectionNotProject.
  ///
  /// In en, this message translates to:
  /// **'A reviewed selection is not an editable project. Connect the Rust bridge and create the project first.'**
  String get exportReviewedSelectionNotProject;

  /// No description provided for @exportProblemTitle.
  ///
  /// In en, this message translates to:
  /// **'Export problem'**
  String get exportProblemTitle;

  /// No description provided for @exportShowInFolder.
  ///
  /// In en, this message translates to:
  /// **'Show in folder'**
  String get exportShowInFolder;

  /// No description provided for @exportShare.
  ///
  /// In en, this message translates to:
  /// **'Share'**
  String get exportShare;

  /// No description provided for @exportChooseDestinationTooltip.
  ///
  /// In en, this message translates to:
  /// **'Choose destination and export'**
  String get exportChooseDestinationTooltip;

  /// No description provided for @exportUnavailableTooltip.
  ///
  /// In en, this message translates to:
  /// **'Export is unavailable'**
  String get exportUnavailableTooltip;

  /// No description provided for @exportAction.
  ///
  /// In en, this message translates to:
  /// **'Export'**
  String get exportAction;

  /// No description provided for @exportPreviewFileUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Preview file unavailable.'**
  String get exportPreviewFileUnavailable;

  /// No description provided for @exportRenderingPreview.
  ///
  /// In en, this message translates to:
  /// **'Rendering bounded preview…'**
  String get exportRenderingPreview;

  /// No description provided for @exportBoundedPreviewUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Bounded preview unavailable'**
  String get exportBoundedPreviewUnavailable;

  /// No description provided for @exportPreviewTitle.
  ///
  /// In en, this message translates to:
  /// **'Preview'**
  String get exportPreviewTitle;

  /// No description provided for @exportFormatTitle.
  ///
  /// In en, this message translates to:
  /// **'Format'**
  String get exportFormatTitle;

  /// No description provided for @exportOutputFormatLabel.
  ///
  /// In en, this message translates to:
  /// **'Output format'**
  String get exportOutputFormatLabel;

  /// No description provided for @exportFormatPng.
  ///
  /// In en, this message translates to:
  /// **'PNG'**
  String get exportFormatPng;

  /// No description provided for @exportFormatJpeg.
  ///
  /// In en, this message translates to:
  /// **'JPEG'**
  String get exportFormatJpeg;

  /// No description provided for @exportFormatPdf.
  ///
  /// In en, this message translates to:
  /// **'PDF'**
  String get exportFormatPdf;

  /// No description provided for @exportFormatSlicedPng.
  ///
  /// In en, this message translates to:
  /// **'Sliced PNG'**
  String get exportFormatSlicedPng;

  /// No description provided for @exportJpegQuality.
  ///
  /// In en, this message translates to:
  /// **'JPEG quality: {quality}%'**
  String exportJpegQuality(int quality);

  /// No description provided for @exportPdfDescription.
  ///
  /// In en, this message translates to:
  /// **'Long results are exported as a multi-page PDF.'**
  String get exportPdfDescription;

  /// No description provided for @exportSlicedPngDescription.
  ///
  /// In en, this message translates to:
  /// **'Long results will be split into viewer-friendly PNG slices.'**
  String get exportSlicedPngDescription;

  /// No description provided for @exportMaximumDimensionLabel.
  ///
  /// In en, this message translates to:
  /// **'Maximum output dimension'**
  String get exportMaximumDimensionLabel;

  /// No description provided for @exportMaximumDimensionHelper.
  ///
  /// In en, this message translates to:
  /// **'Leave at original size unless a bounded export is needed.'**
  String get exportMaximumDimensionHelper;

  /// No description provided for @exportOriginalDimensions.
  ///
  /// In en, this message translates to:
  /// **'Original dimensions'**
  String get exportOriginalDimensions;

  /// No description provided for @exportSliceHeightLabel.
  ///
  /// In en, this message translates to:
  /// **'Slice height'**
  String get exportSliceHeightLabel;

  /// No description provided for @exportSliceHeightHelper.
  ///
  /// In en, this message translates to:
  /// **'Used for sliced PNG output; also limits PDF page height.'**
  String get exportSliceHeightHelper;

  /// No description provided for @exportEngineDefault.
  ///
  /// In en, this message translates to:
  /// **'Engine default'**
  String get exportEngineDefault;

  /// No description provided for @exportMemoryBudgetFromSettings.
  ///
  /// In en, this message translates to:
  /// **'{memory} MiB (from Settings)'**
  String exportMemoryBudgetFromSettings(int memory);

  /// No description provided for @exportBackgroundTitle.
  ///
  /// In en, this message translates to:
  /// **'Background'**
  String get exportBackgroundTitle;

  /// No description provided for @exportWhiteBackgroundDescription.
  ///
  /// In en, this message translates to:
  /// **'White (engine default; no bridge override is available).'**
  String get exportWhiteBackgroundDescription;

  /// No description provided for @exportIncludeBorders.
  ///
  /// In en, this message translates to:
  /// **'Include borders'**
  String get exportIncludeBorders;

  /// No description provided for @exportFlattenAnnotations.
  ///
  /// In en, this message translates to:
  /// **'Flatten annotations'**
  String get exportFlattenAnnotations;

  /// No description provided for @exportFlattenAnnotationsDescription.
  ///
  /// In en, this message translates to:
  /// **'Render annotations into the output pixels.'**
  String get exportFlattenAnnotationsDescription;

  /// No description provided for @exportPhaseIdle.
  ///
  /// In en, this message translates to:
  /// **'Idle'**
  String get exportPhaseIdle;

  /// No description provided for @exportPhaseQueued.
  ///
  /// In en, this message translates to:
  /// **'Queued'**
  String get exportPhaseQueued;

  /// No description provided for @exportPhaseRunning.
  ///
  /// In en, this message translates to:
  /// **'Exporting'**
  String get exportPhaseRunning;

  /// No description provided for @exportPhaseSucceeded.
  ///
  /// In en, this message translates to:
  /// **'Export complete'**
  String get exportPhaseSucceeded;

  /// No description provided for @exportPhaseFailed.
  ///
  /// In en, this message translates to:
  /// **'Export failed'**
  String get exportPhaseFailed;

  /// No description provided for @exportPhaseCancelled.
  ///
  /// In en, this message translates to:
  /// **'Export cancelled'**
  String get exportPhaseCancelled;

  /// No description provided for @exportOperationQueued.
  ///
  /// In en, this message translates to:
  /// **'Preparing export…'**
  String get exportOperationQueued;

  /// No description provided for @exportOperationRunning.
  ///
  /// In en, this message translates to:
  /// **'Rendering export…'**
  String get exportOperationRunning;

  /// No description provided for @exportOperationSucceeded.
  ///
  /// In en, this message translates to:
  /// **'Export complete'**
  String get exportOperationSucceeded;

  /// No description provided for @exportOperationFailed.
  ///
  /// In en, this message translates to:
  /// **'Export failed'**
  String get exportOperationFailed;

  /// No description provided for @exportOperationCancelled.
  ///
  /// In en, this message translates to:
  /// **'Export cancelled'**
  String get exportOperationCancelled;

  /// No description provided for @exportEngineErrorWithDetail.
  ///
  /// In en, this message translates to:
  /// **'The image engine reported: {detail}'**
  String exportEngineErrorWithDetail(String detail);

  /// No description provided for @exportDestinationErrorWithDetail.
  ///
  /// In en, this message translates to:
  /// **'The export destination reported: {detail}'**
  String exportDestinationErrorWithDetail(String detail);
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'es'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'es':
      return AppLocalizationsEs();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
