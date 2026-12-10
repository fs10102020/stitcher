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

  /// No description provided for @appLogoLabel.
  ///
  /// In en, this message translates to:
  /// **'Stitcher'**
  String get appLogoLabel;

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

  /// No description provided for @homeImportShortcutTooltip.
  ///
  /// In en, this message translates to:
  /// **'Import images (Ctrl+N)'**
  String get homeImportShortcutTooltip;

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

  /// No description provided for @discoveryScanningStatus.
  ///
  /// In en, this message translates to:
  /// **'Scanning recent screenshots…'**
  String get discoveryScanningStatus;

  /// No description provided for @noRecentScreenshots.
  ///
  /// In en, this message translates to:
  /// **'No recent screenshots found'**
  String get noRecentScreenshots;

  /// No description provided for @discoverySkippedTitle.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 screenshot could not be read} other{{count} screenshots could not be read}}'**
  String discoverySkippedTitle(int count);

  /// No description provided for @discoverySkippedDetail.
  ///
  /// In en, this message translates to:
  /// **'“{name}” was skipped: {reason}'**
  String discoverySkippedDetail(String name, String reason);

  /// No description provided for @discoverySkippedSemantics.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 screenshot could not be read} other{{count} screenshots could not be read}}'**
  String discoverySkippedSemantics(int count);

  /// No description provided for @discoverySkippedUnsupportedFormat.
  ///
  /// In en, this message translates to:
  /// **'unsupported image format'**
  String get discoverySkippedUnsupportedFormat;

  /// No description provided for @discoverySkippedTooLarge.
  ///
  /// In en, this message translates to:
  /// **'the image is too large'**
  String get discoverySkippedTooLarge;

  /// No description provided for @discoverySkippedUnreadable.
  ///
  /// In en, this message translates to:
  /// **'the image could not be decoded'**
  String get discoverySkippedUnreadable;

  /// No description provided for @recentScreenshotCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No recent screenshots} one{1 recent screenshot} other{{count} recent screenshots}}'**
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
  /// **'Combine scrolling screenshots automatically into a single continuous image.'**
  String get onboardingStitchDescription;

  /// No description provided for @onboardingAlignmentTitle.
  ///
  /// In en, this message translates to:
  /// **'Smart Alignment'**
  String get onboardingAlignmentTitle;

  /// No description provided for @onboardingAlignmentDescription.
  ///
  /// In en, this message translates to:
  /// **'Automatic overlap matching aligns scrolling content and keeps fixed bars out of the way.'**
  String get onboardingAlignmentDescription;

  /// No description provided for @onboardingExportTitle.
  ///
  /// In en, this message translates to:
  /// **'Edit & Export'**
  String get onboardingExportTitle;

  /// No description provided for @onboardingExportSlicedDescription.
  ///
  /// In en, this message translates to:
  /// **'Fine-tune seams, add annotations, and export to PNG, JPEG, WebP, PDF, or sliced images.'**
  String get onboardingExportSlicedDescription;

  /// No description provided for @onboardingExportDescription.
  ///
  /// In en, this message translates to:
  /// **'Fine-tune seams, add annotations, and export to the formats supported on this device.'**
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

  /// No description provided for @onboardingPageIndicatorLabel.
  ///
  /// In en, this message translates to:
  /// **'Go to page {page} of {pageCount}'**
  String onboardingPageIndicatorLabel(int page, int pageCount);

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
  /// **'Import screenshots, confirm their order, and Stitcher will align them automatically.'**
  String get projectBrowserCreateFirstDescription;

  /// No description provided for @projectBrowserEngineUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Image processing unavailable'**
  String get projectBrowserEngineUnavailableTitle;

  /// No description provided for @projectBrowserEngineUnavailableMessage.
  ///
  /// In en, this message translates to:
  /// **'Image processing is unavailable in this build. You can still browse existing projects.'**
  String get projectBrowserEngineUnavailableMessage;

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
  String projectBrowserOpenProjectLabel(String name);

  /// No description provided for @projectBrowserProjectMeta.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 source} other{{count} sources}}, {opened}'**
  String projectBrowserProjectMeta(int count, String opened);

  /// No description provided for @projectBrowserDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete project?'**
  String get projectBrowserDeleteTitle;

  /// No description provided for @projectBrowserDeleteMessage.
  ///
  /// In en, this message translates to:
  /// **'Delete \"{name}\" and all managed project files? This cannot be undone.'**
  String projectBrowserDeleteMessage(String name);

  /// No description provided for @projectBrowserDeleteAction.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get projectBrowserDeleteAction;

  /// No description provided for @projectBrowserDeleteTooltip.
  ///
  /// In en, this message translates to:
  /// **'Delete project'**
  String get projectBrowserDeleteTooltip;

  /// No description provided for @projectBrowserDeleteFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Project deletion failed'**
  String get projectBrowserDeleteFailedTitle;

  /// No description provided for @projectBrowserDeleteFailedMessage.
  ///
  /// In en, this message translates to:
  /// **'The project could not be deleted.'**
  String get projectBrowserDeleteFailedMessage;

  /// No description provided for @settingsSessionOnlyTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings are session-only'**
  String get settingsSessionOnlyTitle;

  /// No description provided for @settingsSessionOnlyMessage.
  ///
  /// In en, this message translates to:
  /// **'Persistent storage is unavailable on this device. Preferences reset when Stitcher closes.'**
  String get settingsSessionOnlyMessage;

  /// No description provided for @settingsPersistenceProblemTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings could not be saved'**
  String get settingsPersistenceProblemTitle;

  /// No description provided for @settingsProblemTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings problem'**
  String get settingsProblemTitle;

  /// No description provided for @settingsAppearanceSection.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get settingsAppearanceSection;

  /// No description provided for @settingsThemeTitle.
  ///
  /// In en, this message translates to:
  /// **'Theme'**
  String get settingsThemeTitle;

  /// No description provided for @settingsThemeSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get settingsThemeSystem;

  /// No description provided for @settingsThemeLight.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get settingsThemeLight;

  /// No description provided for @settingsThemeDark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get settingsThemeDark;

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
  /// **'Always enabled on this platform so projects remain editable if original images move.'**
  String get settingsCopySourcesRequired;

  /// No description provided for @settingsCopySourcesOptional.
  ///
  /// In en, this message translates to:
  /// **'Keeps projects self-contained. Turn off to reference desktop files in place.'**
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
  /// **'Choose a folder to scan automatically for new screenshots.'**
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
  /// **'{memory} MiB maximum working memory target'**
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
  /// **'Check recent screenshots on launch or when returning to the app.'**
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
  /// **'Version 0.1.0'**
  String get settingsVersion;

  /// No description provided for @tools.
  ///
  /// In en, this message translates to:
  /// **'Tools'**
  String get tools;

  /// No description provided for @advancedToolsTitle.
  ///
  /// In en, this message translates to:
  /// **'Capture and tools'**
  String get advancedToolsTitle;

  /// No description provided for @advancedToolsDescription.
  ///
  /// In en, this message translates to:
  /// **'Capture screens or web pages, extract text, frame mockups, and manage optional sync or plugins.'**
  String get advancedToolsDescription;

  /// No description provided for @advancedToolsCaptureTitle.
  ///
  /// In en, this message translates to:
  /// **'Live screen capture'**
  String get advancedToolsCaptureTitle;

  /// No description provided for @advancedToolsCaptureMessage.
  ///
  /// In en, this message translates to:
  /// **'Record a scrolling screen session using the system capture prompt.'**
  String get advancedToolsCaptureMessage;

  /// No description provided for @advancedToolsStartCapture.
  ///
  /// In en, this message translates to:
  /// **'Start capture'**
  String get advancedToolsStartCapture;

  /// No description provided for @advancedToolsStopCapture.
  ///
  /// In en, this message translates to:
  /// **'Stop and keep recording'**
  String get advancedToolsStopCapture;

  /// No description provided for @advancedToolsCaptureSaved.
  ///
  /// In en, this message translates to:
  /// **'Recording saved: {name}'**
  String advancedToolsCaptureSaved(String name);

  /// No description provided for @advancedToolsWebTitle.
  ///
  /// In en, this message translates to:
  /// **'Web-page capture'**
  String get advancedToolsWebTitle;

  /// No description provided for @advancedToolsWebMessage.
  ///
  /// In en, this message translates to:
  /// **'Capture a full scrolling HTTPS web page into an image.'**
  String get advancedToolsWebMessage;

  /// No description provided for @advancedToolsWebUrlLabel.
  ///
  /// In en, this message translates to:
  /// **'HTTPS URL'**
  String get advancedToolsWebUrlLabel;

  /// No description provided for @advancedToolsWebUrlHint.
  ///
  /// In en, this message translates to:
  /// **'https://example.com'**
  String get advancedToolsWebUrlHint;

  /// No description provided for @advancedToolsCapturePage.
  ///
  /// In en, this message translates to:
  /// **'Capture page'**
  String get advancedToolsCapturePage;

  /// No description provided for @advancedToolsOcrTitle.
  ///
  /// In en, this message translates to:
  /// **'Text recognition (OCR)'**
  String get advancedToolsOcrTitle;

  /// No description provided for @advancedToolsOcrMessage.
  ///
  /// In en, this message translates to:
  /// **'Extract selectable text from any screenshot or image.'**
  String get advancedToolsOcrMessage;

  /// No description provided for @advancedToolsOcrLanguageLabel.
  ///
  /// In en, this message translates to:
  /// **'Recognition language'**
  String get advancedToolsOcrLanguageLabel;

  /// No description provided for @advancedToolsRunOcr.
  ///
  /// In en, this message translates to:
  /// **'Choose image and read text'**
  String get advancedToolsRunOcr;

  /// No description provided for @advancedToolsOcrResult.
  ///
  /// In en, this message translates to:
  /// **'Recognized text'**
  String get advancedToolsOcrResult;

  /// No description provided for @advancedToolsOcrResultLine.
  ///
  /// In en, this message translates to:
  /// **'{label}: {text}'**
  String advancedToolsOcrResultLine(String label, String text);

  /// No description provided for @advancedToolsOcrNoText.
  ///
  /// In en, this message translates to:
  /// **'No readable text was detected in the selected image.'**
  String get advancedToolsOcrNoText;

  /// No description provided for @advancedToolsCopyText.
  ///
  /// In en, this message translates to:
  /// **'Copy text'**
  String get advancedToolsCopyText;

  /// No description provided for @advancedToolsCopied.
  ///
  /// In en, this message translates to:
  /// **'Recognized text copied'**
  String get advancedToolsCopied;

  /// No description provided for @advancedToolsMockupsTitle.
  ///
  /// In en, this message translates to:
  /// **'Device mockups'**
  String get advancedToolsMockupsTitle;

  /// No description provided for @advancedToolsMockupsMessage.
  ///
  /// In en, this message translates to:
  /// **'Frame your current project inside phone, tablet, browser, or laptop mockups.'**
  String get advancedToolsMockupsMessage;

  /// No description provided for @advancedToolsMockupBounds.
  ///
  /// In en, this message translates to:
  /// **'Screen area: {width} × {height}'**
  String advancedToolsMockupBounds(int width, int height);

  /// No description provided for @advancedToolsMockupPreviewLoading.
  ///
  /// In en, this message translates to:
  /// **'Rendering preview…'**
  String get advancedToolsMockupPreviewLoading;

  /// No description provided for @advancedToolsMockupPreviewUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Live preview unavailable'**
  String get advancedToolsMockupPreviewUnavailable;

  /// No description provided for @advancedToolsMockupExporting.
  ///
  /// In en, this message translates to:
  /// **'Exporting device mockup…'**
  String get advancedToolsMockupExporting;

  /// No description provided for @advancedToolsMockupCancelExport.
  ///
  /// In en, this message translates to:
  /// **'Cancel export'**
  String get advancedToolsMockupCancelExport;

  /// No description provided for @advancedToolsMockupExportCancelled.
  ///
  /// In en, this message translates to:
  /// **'Mockup export cancelled.'**
  String get advancedToolsMockupExportCancelled;

  /// No description provided for @advancedToolsCloudTitle.
  ///
  /// In en, this message translates to:
  /// **'Cloud synchronization'**
  String get advancedToolsCloudTitle;

  /// No description provided for @advancedToolsPush.
  ///
  /// In en, this message translates to:
  /// **'Upload'**
  String get advancedToolsPush;

  /// No description provided for @advancedToolsPull.
  ///
  /// In en, this message translates to:
  /// **'Download'**
  String get advancedToolsPull;

  /// No description provided for @advancedToolsCloudPushed.
  ///
  /// In en, this message translates to:
  /// **'Project uploaded (revision {revision}).'**
  String advancedToolsCloudPushed(String revision);

  /// No description provided for @advancedToolsCloudPulled.
  ///
  /// In en, this message translates to:
  /// **'Project downloaded (revision {revision}).'**
  String advancedToolsCloudPulled(String revision);

  /// No description provided for @advancedToolsPluginsTitle.
  ///
  /// In en, this message translates to:
  /// **'Plugin catalog'**
  String get advancedToolsPluginsTitle;

  /// No description provided for @advancedToolsPluginsAvailable.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No plugins discovered} one{1 plugin available} other{{count} plugins available}}'**
  String advancedToolsPluginsAvailable(int count);

  /// No description provided for @advancedToolsPluginsInstalledTitle.
  ///
  /// In en, this message translates to:
  /// **'Installed plugins'**
  String get advancedToolsPluginsInstalledTitle;

  /// No description provided for @advancedToolsPluginUninstall.
  ///
  /// In en, this message translates to:
  /// **'Uninstall'**
  String get advancedToolsPluginUninstall;

  /// No description provided for @advancedToolsPluginUninstallTooltip.
  ///
  /// In en, this message translates to:
  /// **'Uninstall {name}'**
  String advancedToolsPluginUninstallTooltip(String name);

  /// No description provided for @advancedToolsPluginInstalled.
  ///
  /// In en, this message translates to:
  /// **'Installed {name}.'**
  String advancedToolsPluginInstalled(String name);

  /// No description provided for @advancedToolsPluginUninstalled.
  ///
  /// In en, this message translates to:
  /// **'Uninstalled {name}.'**
  String advancedToolsPluginUninstalled(String name);

  /// No description provided for @advancedToolsDiscover.
  ///
  /// In en, this message translates to:
  /// **'Discover'**
  String get advancedToolsDiscover;

  /// No description provided for @advancedToolsInstall.
  ///
  /// In en, this message translates to:
  /// **'Install {name}'**
  String advancedToolsInstall(String name);

  /// No description provided for @advancedToolsPluginPermissionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Review plugin permissions'**
  String get advancedToolsPluginPermissionsTitle;

  /// No description provided for @advancedToolsPluginPermissionsMessage.
  ///
  /// In en, this message translates to:
  /// **'This plugin declares these permissions: {permissions}. It is stored in an isolated folder and Stitcher will not run it automatically.'**
  String advancedToolsPluginPermissionsMessage(String permissions);

  /// No description provided for @advancedToolsPluginNoPermissions.
  ///
  /// In en, this message translates to:
  /// **'No additional permissions declared.'**
  String get advancedToolsPluginNoPermissions;

  /// No description provided for @advancedToolsPluginInstall.
  ///
  /// In en, this message translates to:
  /// **'Install'**
  String get advancedToolsPluginInstall;

  /// No description provided for @advancedToolsCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get advancedToolsCancel;

  /// No description provided for @advancedToolsOk.
  ///
  /// In en, this message translates to:
  /// **'OK'**
  String get advancedToolsOk;

  /// No description provided for @advancedToolsShowToken.
  ///
  /// In en, this message translates to:
  /// **'Show token'**
  String get advancedToolsShowToken;

  /// No description provided for @advancedToolsHideToken.
  ///
  /// In en, this message translates to:
  /// **'Hide token'**
  String get advancedToolsHideToken;

  /// No description provided for @advancedToolsErrorBannerTitle.
  ///
  /// In en, this message translates to:
  /// **'Tool action failed'**
  String get advancedToolsErrorBannerTitle;

  /// No description provided for @advancedToolsUnavailable.
  ///
  /// In en, this message translates to:
  /// **'{name} is unavailable or not configured on this device.'**
  String advancedToolsUnavailable(String name);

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

  /// No description provided for @settingsOperationFailed.
  ///
  /// In en, this message translates to:
  /// **'The settings operation could not be completed.'**
  String get settingsOperationFailed;

  /// No description provided for @importChooseTitle.
  ///
  /// In en, this message translates to:
  /// **'Choose screenshots in document order'**
  String get importChooseTitle;

  /// No description provided for @importChooseDescription.
  ///
  /// In en, this message translates to:
  /// **'Reorder your selection before creating the stitched project.'**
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
  /// **'Used as the saved project title and default export filename.'**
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
  /// **'PNG, JPEG, or WebP from the system picker'**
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

  /// No description provided for @importRequiresEngine.
  ///
  /// In en, this message translates to:
  /// **'Image processing is unavailable'**
  String get importRequiresEngine;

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
  /// **'Image import is not available on this device.'**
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
  /// **'Copy a PNG, JPEG, or WebP image, then try again.'**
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

  /// No description provided for @importOperationFailed.
  ///
  /// In en, this message translates to:
  /// **'The import operation could not be completed.'**
  String get importOperationFailed;

  /// No description provided for @importDropHint.
  ///
  /// In en, this message translates to:
  /// **'Drop PNG, JPEG, or WebP image files to import them.'**
  String get importDropHint;

  /// No description provided for @importDimensionsPending.
  ///
  /// In en, this message translates to:
  /// **'Dimensions read during analysis'**
  String get importDimensionsPending;

  /// No description provided for @importSelectingVideo.
  ///
  /// In en, this message translates to:
  /// **'Selecting a screen recording…'**
  String get importSelectingVideo;

  /// No description provided for @importExtractingVideoFrames.
  ///
  /// In en, this message translates to:
  /// **'Extracting recording frames…'**
  String get importExtractingVideoFrames;

  /// No description provided for @importVideoCancelled.
  ///
  /// In en, this message translates to:
  /// **'Video frame extraction was cancelled.'**
  String get importVideoCancelled;

  /// No description provided for @importVideoFramesInsufficient.
  ///
  /// In en, this message translates to:
  /// **'The recording did not contain enough readable frames.'**
  String get importVideoFramesInsufficient;

  /// No description provided for @importVideoSelectionFailed.
  ///
  /// In en, this message translates to:
  /// **'Recording analysis did not complete.'**
  String get importVideoSelectionFailed;

  /// No description provided for @importVideoSelectionResultMissing.
  ///
  /// In en, this message translates to:
  /// **'Recording analysis returned no selected frames.'**
  String get importVideoSelectionResultMissing;

  /// No description provided for @importVideoSelectionInsufficient.
  ///
  /// In en, this message translates to:
  /// **'No stitchable scrolling sequence was found.'**
  String get importVideoSelectionInsufficient;

  /// No description provided for @importVideoImportFailed.
  ///
  /// In en, this message translates to:
  /// **'The screen recording could not be imported.'**
  String get importVideoImportFailed;

  /// No description provided for @importVideoRunsDetected.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{Detected 1 scroll run} other{Detected {count} scroll runs}}. {frames, plural, one{Added 1 keyframe} other{Added {frames} keyframes}} from the longest run; direction changes remain separate.'**
  String importVideoRunsDetected(int count, int frames);

  /// No description provided for @importVideoKeyframesAdded.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{Added 1 stitchable keyframe from the recording.} other{Added {count} stitchable keyframes from the recording.}}'**
  String importVideoKeyframesAdded(int count);

  /// No description provided for @importAssetMeta.
  ///
  /// In en, this message translates to:
  /// **'{dimensions}, {size} MB'**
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

  /// No description provided for @discoveryPermissionRequired.
  ///
  /// In en, this message translates to:
  /// **'Photo access is required to discover recent screenshots.'**
  String get discoveryPermissionRequired;

  /// No description provided for @discoveryPlatformActionFailed.
  ///
  /// In en, this message translates to:
  /// **'Recent screenshot discovery could not be completed.'**
  String get discoveryPlatformActionFailed;

  /// No description provided for @discoveryEngineUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Image processing is unavailable for screenshot grouping.'**
  String get discoveryEngineUnavailable;

  /// No description provided for @discoveryGroupingCancelled.
  ///
  /// In en, this message translates to:
  /// **'Screenshot grouping was cancelled.'**
  String get discoveryGroupingCancelled;

  /// No description provided for @discoveryGroupingIncomplete.
  ///
  /// In en, this message translates to:
  /// **'Recent screenshot grouping did not return a result.'**
  String get discoveryGroupingIncomplete;

  /// No description provided for @discoveryEngineErrorWithDetail.
  ///
  /// In en, this message translates to:
  /// **'Image processing reported: {detail}'**
  String discoveryEngineErrorWithDetail(String detail);

  /// No description provided for @discoveryRetry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get discoveryRetry;

  /// No description provided for @discoveryPullToRefresh.
  ///
  /// In en, this message translates to:
  /// **'Pull to refresh or choose New project to pick images manually.'**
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

  /// No description provided for @homePlatformActionFailed.
  ///
  /// In en, this message translates to:
  /// **'The action could not be completed.'**
  String get homePlatformActionFailed;

  /// No description provided for @sharedImagesPartial.
  ///
  /// In en, this message translates to:
  /// **'Some shared images could not be imported ({rejected, plural, one{1 rejected} other{{rejected} rejected}}, {overflow, plural, one{1 over the limit} other{{overflow} over the limit}}).'**
  String sharedImagesPartial(int rejected, int overflow);

  /// No description provided for @sharedImagesRejectedOnly.
  ///
  /// In en, this message translates to:
  /// **'Some shared images could not be imported ({count, plural, one{1 rejected} other{{count} rejected}}).'**
  String sharedImagesRejectedOnly(int count);

  /// No description provided for @sharedImagesOverflowOnly.
  ///
  /// In en, this message translates to:
  /// **'Some shared images could not be imported ({count, plural, one{1 over the limit} other{{count} over the limit}}).'**
  String sharedImagesOverflowOnly(int count);

  /// No description provided for @sharedImagesReceiveFailed.
  ///
  /// In en, this message translates to:
  /// **'Shared images could not be imported.'**
  String get sharedImagesReceiveFailed;

  /// No description provided for @sharedImagesEventFailed.
  ///
  /// In en, this message translates to:
  /// **'Shared-image notifications could not be read.'**
  String get sharedImagesEventFailed;

  /// No description provided for @sharedImagesCouldNotImport.
  ///
  /// In en, this message translates to:
  /// **'Shared images could not be imported.'**
  String get sharedImagesCouldNotImport;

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

  /// No description provided for @commonPixelsSemantics.
  ///
  /// In en, this message translates to:
  /// **'{value, plural, one{1 pixel} other{{value} pixels}}'**
  String commonPixelsSemantics(int value);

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
  /// **'Image processing reported: {detail}'**
  String composerOperationFailedWithDetail(String detail);

  /// No description provided for @composerPlatformActionFailedWithDetail.
  ///
  /// In en, this message translates to:
  /// **'Action failed: {detail}'**
  String composerPlatformActionFailedWithDetail(String detail);

  /// No description provided for @composerFileMenu.
  ///
  /// In en, this message translates to:
  /// **'File'**
  String get composerFileMenu;

  /// No description provided for @composerEditMenu.
  ///
  /// In en, this message translates to:
  /// **'Edit'**
  String get composerEditMenu;

  /// No description provided for @composerViewMenu.
  ///
  /// In en, this message translates to:
  /// **'View'**
  String get composerViewMenu;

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

  /// No description provided for @composerZoomIn.
  ///
  /// In en, this message translates to:
  /// **'Zoom in'**
  String get composerZoomIn;

  /// No description provided for @composerZoomOut.
  ///
  /// In en, this message translates to:
  /// **'Zoom out'**
  String get composerZoomOut;

  /// No description provided for @composerZoomReset.
  ///
  /// In en, this message translates to:
  /// **'Actual size (100%)'**
  String get composerZoomReset;

  /// No description provided for @composerZoomFit.
  ///
  /// In en, this message translates to:
  /// **'Fit to view'**
  String get composerZoomFit;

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
  /// **'{count, plural, =0{No sources} one{1 source} other{{count} sources}}'**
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
  /// **'Tap to inspect and reorder sources.'**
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

  /// No description provided for @composerZoom.
  ///
  /// In en, this message translates to:
  /// **'{value}%'**
  String composerZoom(int value);

  /// No description provided for @composerCreateForPreview.
  ///
  /// In en, this message translates to:
  /// **'Create this project to render a stitched preview.'**
  String get composerCreateForPreview;

  /// No description provided for @composerPreviewUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Preview unavailable'**
  String get composerPreviewUnavailableTitle;

  /// No description provided for @composerRenderingPreviewSemantics.
  ///
  /// In en, this message translates to:
  /// **'Rendering document preview'**
  String get composerRenderingPreviewSemantics;

  /// No description provided for @composerPreviewRenderFailed.
  ///
  /// In en, this message translates to:
  /// **'The document preview could not be rendered.'**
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
  /// **'Processing status'**
  String get composerEngineStatusTitle;

  /// No description provided for @composerEngineReady.
  ///
  /// In en, this message translates to:
  /// **'Image processing ready.'**
  String get composerEngineReady;

  /// No description provided for @composerEngineUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Image processing is unavailable.'**
  String get composerEngineUnavailable;

  /// No description provided for @composerJoinAnalysisTitle.
  ///
  /// In en, this message translates to:
  /// **'Join analysis'**
  String get composerJoinAnalysisTitle;

  /// No description provided for @composerAcceptedJoins.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{0 accepted} one{1 accepted} other{{count} accepted}}'**
  String composerAcceptedJoins(int count);

  /// No description provided for @composerReviewJoins.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{0 to review} one{1 to review} other{{count} to review}}'**
  String composerReviewJoins(int count);

  /// No description provided for @composerRejectedJoins.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{0 rejected} one{1 rejected} other{{count} rejected}}'**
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

  /// No description provided for @composerCropShortcut.
  ///
  /// In en, this message translates to:
  /// **'Ctrl+3'**
  String get composerCropShortcut;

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
  /// **'{label} ({shortcut})'**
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

  /// No description provided for @exportFinalizing.
  ///
  /// In en, this message translates to:
  /// **'Finishing export…'**
  String get exportFinalizing;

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
  /// **'The export preview could not be loaded.'**
  String get exportPreviewLoadFailed;

  /// No description provided for @exportCreateProjectBeforeExporting.
  ///
  /// In en, this message translates to:
  /// **'Create a project before exporting'**
  String get exportCreateProjectBeforeExporting;

  /// No description provided for @exportReviewedSelectionNotProject.
  ///
  /// In en, this message translates to:
  /// **'Create the project from this selection before exporting.'**
  String get exportReviewedSelectionNotProject;

  /// No description provided for @exportProblemTitle.
  ///
  /// In en, this message translates to:
  /// **'Export problem'**
  String get exportProblemTitle;

  /// No description provided for @exportPresetsHint.
  ///
  /// In en, this message translates to:
  /// **'Presets'**
  String get exportPresetsHint;

  /// No description provided for @exportPresetSaveTitle.
  ///
  /// In en, this message translates to:
  /// **'Save export preset'**
  String get exportPresetSaveTitle;

  /// No description provided for @exportPresetNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Preset name'**
  String get exportPresetNameLabel;

  /// No description provided for @exportPresetSave.
  ///
  /// In en, this message translates to:
  /// **'Save preset'**
  String get exportPresetSave;

  /// No description provided for @exportPresetSaveTooltip.
  ///
  /// In en, this message translates to:
  /// **'Save current settings as a preset'**
  String get exportPresetSaveTooltip;

  /// No description provided for @exportPresetDeleteTooltip.
  ///
  /// In en, this message translates to:
  /// **'Delete the selected preset'**
  String get exportPresetDeleteTooltip;

  /// No description provided for @exportPresetSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'The export preset could not be saved.'**
  String get exportPresetSaveFailed;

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

  /// No description provided for @exportMoveOriginalsToTrash.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{Move original to trash} other{Move {count} originals to trash}}'**
  String exportMoveOriginalsToTrash(int count);

  /// No description provided for @exportOriginalsMovedToTrash.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 original moved to trash.} other{{count} originals moved to trash.}}'**
  String exportOriginalsMovedToTrash(int count);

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
  /// **'Rendering preview…'**
  String get exportRenderingPreview;

  /// No description provided for @exportPreviewUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Preview unavailable'**
  String get exportPreviewUnavailable;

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

  /// No description provided for @exportFormatWebp.
  ///
  /// In en, this message translates to:
  /// **'WebP'**
  String get exportFormatWebp;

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

  /// No description provided for @exportJpegDimensionLimitTitle.
  ///
  /// In en, this message translates to:
  /// **'Too large for JPEG'**
  String get exportJpegDimensionLimitTitle;

  /// No description provided for @exportJpegDimensionLimitMessage.
  ///
  /// In en, this message translates to:
  /// **'JPEG supports at most 65,535 pixels per side, and this project is {width} × {height} px. Choose another format or scale the export down.'**
  String exportJpegDimensionLimitMessage(int width, int height);

  /// No description provided for @exportWebpDescription.
  ///
  /// In en, this message translates to:
  /// **'Lossless WebP keeps screenshot text crisp with smaller file sizes.'**
  String get exportWebpDescription;

  /// No description provided for @exportWebpDimensionLimitTitle.
  ///
  /// In en, this message translates to:
  /// **'Too large for WebP'**
  String get exportWebpDimensionLimitTitle;

  /// No description provided for @exportWebpDimensionLimitMessage.
  ///
  /// In en, this message translates to:
  /// **'WebP supports at most 16,383 pixels per side, and this project is {width} × {height} px. Choose another format or scale the export down.'**
  String exportWebpDimensionLimitMessage(int width, int height);

  /// No description provided for @exportWebpScaledTo.
  ///
  /// In en, this message translates to:
  /// **'Export dimension set to {dimension} px to fit WebP limits.'**
  String exportWebpScaledTo(int dimension);

  /// No description provided for @exportJpegRecommendSlices.
  ///
  /// In en, this message translates to:
  /// **'Export as sliced PNGs'**
  String get exportJpegRecommendSlices;

  /// No description provided for @exportJpegRecommendPdf.
  ///
  /// In en, this message translates to:
  /// **'Export as PDF pages'**
  String get exportJpegRecommendPdf;

  /// No description provided for @exportJpegRecommendScale.
  ///
  /// In en, this message translates to:
  /// **'Scale to a smaller size'**
  String get exportJpegRecommendScale;

  /// No description provided for @exportJpegScaledTo.
  ///
  /// In en, this message translates to:
  /// **'Export dimension set to {dimension} px to fit JPEG limits.'**
  String exportJpegScaledTo(int dimension);

  /// No description provided for @exportPdfDescription.
  ///
  /// In en, this message translates to:
  /// **'Long results are exported as a multi-page PDF.'**
  String get exportPdfDescription;

  /// No description provided for @exportSlicedPngDescription.
  ///
  /// In en, this message translates to:
  /// **'Long results are split into viewer-friendly PNG slices.'**
  String get exportSlicedPngDescription;

  /// No description provided for @exportMaximumDimensionLabel.
  ///
  /// In en, this message translates to:
  /// **'Maximum output dimension'**
  String get exportMaximumDimensionLabel;

  /// No description provided for @exportMaximumDimensionHelper.
  ///
  /// In en, this message translates to:
  /// **'Leave at original size unless you want to scale the output down.'**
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
  /// **'Automatic'**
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
  /// **'Solid white canvas fill.'**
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
  /// **'Render annotations directly into the exported image.'**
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
  /// **'Export error: {detail}'**
  String exportEngineErrorWithDetail(String detail);

  /// No description provided for @exportDestinationErrorWithDetail.
  ///
  /// In en, this message translates to:
  /// **'Destination error: {detail}'**
  String exportDestinationErrorWithDetail(String detail);

  /// No description provided for @exportDestinationUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Export destinations are unavailable on this device.'**
  String get exportDestinationUnavailable;

  /// No description provided for @commonAccept.
  ///
  /// In en, this message translates to:
  /// **'Accept'**
  String get commonAccept;

  /// No description provided for @commonReject.
  ///
  /// In en, this message translates to:
  /// **'Reject'**
  String get commonReject;

  /// No description provided for @commonUndo.
  ///
  /// In en, this message translates to:
  /// **'Undo'**
  String get commonUndo;

  /// No description provided for @commonReset.
  ///
  /// In en, this message translates to:
  /// **'Reset'**
  String get commonReset;

  /// No description provided for @seamEditorTitle.
  ///
  /// In en, this message translates to:
  /// **'Seam editor'**
  String get seamEditorTitle;

  /// No description provided for @seamEditorUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Seam editor unavailable'**
  String get seamEditorUnavailable;

  /// No description provided for @seamEditorNoJoins.
  ///
  /// In en, this message translates to:
  /// **'No joins found'**
  String get seamEditorNoJoins;

  /// No description provided for @seamEditorOperationFailed.
  ///
  /// In en, this message translates to:
  /// **'Seam operation failed'**
  String get seamEditorOperationFailed;

  /// No description provided for @seamEditorPreviewFileUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Preview file unavailable.'**
  String get seamEditorPreviewFileUnavailable;

  /// No description provided for @seamEditorJoinControls.
  ///
  /// In en, this message translates to:
  /// **'Join controls'**
  String get seamEditorJoinControls;

  /// No description provided for @seamEditorJoinDropdownLabel.
  ///
  /// In en, this message translates to:
  /// **'Join'**
  String get seamEditorJoinDropdownLabel;

  /// No description provided for @seamEditorAnalyzeToCreateJoins.
  ///
  /// In en, this message translates to:
  /// **'Analyze a project to create joins.'**
  String get seamEditorAnalyzeToCreateJoins;

  /// No description provided for @seamEditorJoinDropdownItem.
  ///
  /// In en, this message translates to:
  /// **'Join {number} ({status})'**
  String seamEditorJoinDropdownItem(int number, String status);

  /// No description provided for @seamEditorConfidenceEnabled.
  ///
  /// In en, this message translates to:
  /// **'Confidence {confidence}% (enabled)'**
  String seamEditorConfidenceEnabled(String confidence);

  /// No description provided for @seamEditorConfidenceDisabled.
  ///
  /// In en, this message translates to:
  /// **'Confidence {confidence}% (disabled)'**
  String seamEditorConfidenceDisabled(String confidence);

  /// No description provided for @seamEditorPairCropLabel.
  ///
  /// In en, this message translates to:
  /// **'Pair crop {width}×{height}, origin ({x}, {y})'**
  String seamEditorPairCropLabel(int width, int height, int x, int y);

  /// No description provided for @seamEditorReRunAlignment.
  ///
  /// In en, this message translates to:
  /// **'Re-run alignment'**
  String get seamEditorReRunAlignment;

  /// No description provided for @seamEditorSeamPath.
  ///
  /// In en, this message translates to:
  /// **'Seam path'**
  String get seamEditorSeamPath;

  /// No description provided for @seamEditorSeamLoading.
  ///
  /// In en, this message translates to:
  /// **'Loading seam geometry…'**
  String get seamEditorSeamLoading;

  /// No description provided for @seamEditorSeamDrawGuide.
  ///
  /// In en, this message translates to:
  /// **'Draw anywhere across the overlap. The seam extends automatically to both horizontal edges.'**
  String get seamEditorSeamDrawGuide;

  /// No description provided for @seamEditorSeamPathDisabled.
  ///
  /// In en, this message translates to:
  /// **'This overlap is wider than the preview crop; path editing is unavailable for this join.'**
  String get seamEditorSeamPathDisabled;

  /// No description provided for @seamEditorStopEditingSeam.
  ///
  /// In en, this message translates to:
  /// **'Stop editing seam'**
  String get seamEditorStopEditingSeam;

  /// No description provided for @seamEditorEditSeamPath.
  ///
  /// In en, this message translates to:
  /// **'Edit seam path'**
  String get seamEditorEditSeamPath;

  /// No description provided for @seamEditorResetToAutomatic.
  ///
  /// In en, this message translates to:
  /// **'Reset to automatic'**
  String get seamEditorResetToAutomatic;

  /// No description provided for @seamEditorPixelNudge.
  ///
  /// In en, this message translates to:
  /// **'Pixel nudge'**
  String get seamEditorPixelNudge;

  /// No description provided for @seamEditorNudgeHint.
  ///
  /// In en, this message translates to:
  /// **'Use arrow keys to nudge by 1 px, or Shift + arrow keys for 10 px.'**
  String get seamEditorNudgeHint;

  /// No description provided for @seamEditorOffsetLabel.
  ///
  /// In en, this message translates to:
  /// **'Offset: {x}, {y} px'**
  String seamEditorOffsetLabel(String x, String y);

  /// No description provided for @seamEditorFloatingControls.
  ///
  /// In en, this message translates to:
  /// **'Floating controls'**
  String get seamEditorFloatingControls;

  /// No description provided for @seamEditorReconstructionMode.
  ///
  /// In en, this message translates to:
  /// **'Reconstruction mode'**
  String get seamEditorReconstructionMode;

  /// No description provided for @seamEditorReconstructionRemoveRepeated.
  ///
  /// In en, this message translates to:
  /// **'Remove repeated controls'**
  String get seamEditorReconstructionRemoveRepeated;

  /// No description provided for @seamEditorReconstructionKeepOne.
  ///
  /// In en, this message translates to:
  /// **'Keep one representative'**
  String get seamEditorReconstructionKeepOne;

  /// No description provided for @seamEditorReconstructionPreserve.
  ///
  /// In en, this message translates to:
  /// **'Preserve everything'**
  String get seamEditorReconstructionPreserve;

  /// No description provided for @seamEditorReconstructionManual.
  ///
  /// In en, this message translates to:
  /// **'Manual masks'**
  String get seamEditorReconstructionManual;

  /// No description provided for @seamEditorPaintMaskType.
  ///
  /// In en, this message translates to:
  /// **'Paint mask type'**
  String get seamEditorPaintMaskType;

  /// No description provided for @seamEditorMaskTypeKeep.
  ///
  /// In en, this message translates to:
  /// **'Keep'**
  String get seamEditorMaskTypeKeep;

  /// No description provided for @seamEditorMaskTypeIgnore.
  ///
  /// In en, this message translates to:
  /// **'Ignore'**
  String get seamEditorMaskTypeIgnore;

  /// No description provided for @seamEditorMaskTypeFloating.
  ///
  /// In en, this message translates to:
  /// **'Floating control'**
  String get seamEditorMaskTypeFloating;

  /// No description provided for @seamEditorStopPainting.
  ///
  /// In en, this message translates to:
  /// **'Stop painting'**
  String get seamEditorStopPainting;

  /// No description provided for @seamEditorPaintMaskButton.
  ///
  /// In en, this message translates to:
  /// **'Paint keep / ignore mask'**
  String get seamEditorPaintMaskButton;

  /// No description provided for @seamEditorMasksLabel.
  ///
  /// In en, this message translates to:
  /// **'Masks ({count})'**
  String seamEditorMasksLabel(int count);

  /// No description provided for @seamEditorUndoMaskTooltip.
  ///
  /// In en, this message translates to:
  /// **'Undo mask edit (Ctrl+Z)'**
  String get seamEditorUndoMaskTooltip;

  /// No description provided for @seamEditorClearAll.
  ///
  /// In en, this message translates to:
  /// **'Clear all'**
  String get seamEditorClearAll;

  /// No description provided for @seamEditorMaskListFloating.
  ///
  /// In en, this message translates to:
  /// **'Floating'**
  String get seamEditorMaskListFloating;

  /// No description provided for @seamEditorMaskPosition.
  ///
  /// In en, this message translates to:
  /// **'{type} ({x}, {y}) {width}×{height}'**
  String seamEditorMaskPosition(
    String type,
    int x,
    int y,
    int width,
    int height,
  );

  /// No description provided for @seamEditorDeleteMask.
  ///
  /// In en, this message translates to:
  /// **'Delete this mask'**
  String get seamEditorDeleteMask;

  /// No description provided for @seamEditorNudgeBy.
  ///
  /// In en, this message translates to:
  /// **'{label} by {amount, plural, one{1 pixel} other{{amount} pixels}}'**
  String seamEditorNudgeBy(String label, int amount);

  /// No description provided for @seamEditorNudgeUp.
  ///
  /// In en, this message translates to:
  /// **'Nudge up'**
  String get seamEditorNudgeUp;

  /// No description provided for @seamEditorNudgeDown.
  ///
  /// In en, this message translates to:
  /// **'Nudge down'**
  String get seamEditorNudgeDown;

  /// No description provided for @seamEditorNudgeLeft.
  ///
  /// In en, this message translates to:
  /// **'Nudge left'**
  String get seamEditorNudgeLeft;

  /// No description provided for @seamEditorNudgeRight.
  ///
  /// In en, this message translates to:
  /// **'Nudge right'**
  String get seamEditorNudgeRight;

  /// No description provided for @seamEditorNoticePreviewUpdated.
  ///
  /// In en, this message translates to:
  /// **'Seam preview updated.'**
  String get seamEditorNoticePreviewUpdated;

  /// No description provided for @seamEditorNoticeJoinAccepted.
  ///
  /// In en, this message translates to:
  /// **'Join accepted.'**
  String get seamEditorNoticeJoinAccepted;

  /// No description provided for @seamEditorNoticeJoinRejected.
  ///
  /// In en, this message translates to:
  /// **'Join rejected.'**
  String get seamEditorNoticeJoinRejected;

  /// No description provided for @seamEditorNoticeFloatingModeSaved.
  ///
  /// In en, this message translates to:
  /// **'Floating-control mode saved.'**
  String get seamEditorNoticeFloatingModeSaved;

  /// No description provided for @seamEditorNoticeAlignmentRerun.
  ///
  /// In en, this message translates to:
  /// **'Alignment re-run for this join.'**
  String get seamEditorNoticeAlignmentRerun;

  /// No description provided for @seamEditorNoticeSeamReset.
  ///
  /// In en, this message translates to:
  /// **'Seam reset to automatic alignment.'**
  String get seamEditorNoticeSeamReset;

  /// No description provided for @seamEditorNoticeMaskDeleted.
  ///
  /// In en, this message translates to:
  /// **'Mask deleted.'**
  String get seamEditorNoticeMaskDeleted;

  /// No description provided for @seamEditorNoticeAllMasksCleared.
  ///
  /// In en, this message translates to:
  /// **'All masks cleared.'**
  String get seamEditorNoticeAllMasksCleared;

  /// No description provided for @seamEditorErrorMissingEdges.
  ///
  /// In en, this message translates to:
  /// **'This preview does not include both overlap edges.'**
  String get seamEditorErrorMissingEdges;

  /// No description provided for @seamEditorResetSeamTitle.
  ///
  /// In en, this message translates to:
  /// **'Reset seam?'**
  String get seamEditorResetSeamTitle;

  /// No description provided for @seamEditorResetSeamMessage.
  ///
  /// In en, this message translates to:
  /// **'This will discard all manual edits and restore the automatically computed seam path and alignment for this join.'**
  String get seamEditorResetSeamMessage;

  /// No description provided for @seamEditorEnableRejectedTitle.
  ///
  /// In en, this message translates to:
  /// **'Enable rejected join?'**
  String get seamEditorEnableRejectedTitle;

  /// No description provided for @seamEditorEnableRejectedMessage.
  ///
  /// In en, this message translates to:
  /// **'Automatic alignment rejected this pair. Enabling it is a manual override and may produce a misaligned stitch.'**
  String get seamEditorEnableRejectedMessage;

  /// No description provided for @seamEditorEnableRejectedButton.
  ///
  /// In en, this message translates to:
  /// **'Enable rejected join'**
  String get seamEditorEnableRejectedButton;

  /// No description provided for @seamEditorJoinStatusAccepted.
  ///
  /// In en, this message translates to:
  /// **'Accepted'**
  String get seamEditorJoinStatusAccepted;

  /// No description provided for @seamEditorJoinStatusReview.
  ///
  /// In en, this message translates to:
  /// **'Review'**
  String get seamEditorJoinStatusReview;

  /// No description provided for @seamEditorJoinStatusRejectedOverlap.
  ///
  /// In en, this message translates to:
  /// **'Rejected: overlap'**
  String get seamEditorJoinStatusRejectedOverlap;

  /// No description provided for @seamEditorJoinStatusRejectedAmbiguous.
  ///
  /// In en, this message translates to:
  /// **'Rejected: ambiguous'**
  String get seamEditorJoinStatusRejectedAmbiguous;

  /// No description provided for @seamEditorJoinStatusRejectedUnrelated.
  ///
  /// In en, this message translates to:
  /// **'Rejected: unrelated'**
  String get seamEditorJoinStatusRejectedUnrelated;

  /// No description provided for @seamEditorJoinStatusRejectedGeometry.
  ///
  /// In en, this message translates to:
  /// **'Rejected: geometry'**
  String get seamEditorJoinStatusRejectedGeometry;

  /// No description provided for @annotationEditorTitle.
  ///
  /// In en, this message translates to:
  /// **'Annotation editor'**
  String get annotationEditorTitle;

  /// No description provided for @annotationUndo.
  ///
  /// In en, this message translates to:
  /// **'Undo'**
  String get annotationUndo;

  /// No description provided for @annotationUndoShortcut.
  ///
  /// In en, this message translates to:
  /// **'Undo (Ctrl+Z)'**
  String get annotationUndoShortcut;

  /// No description provided for @annotationRedo.
  ///
  /// In en, this message translates to:
  /// **'Redo'**
  String get annotationRedo;

  /// No description provided for @annotationRedoShortcut.
  ///
  /// In en, this message translates to:
  /// **'Redo (Ctrl+Shift+Z)'**
  String get annotationRedoShortcut;

  /// No description provided for @annotationSave.
  ///
  /// In en, this message translates to:
  /// **'Save annotations'**
  String get annotationSave;

  /// No description provided for @annotationSaveShortcut.
  ///
  /// In en, this message translates to:
  /// **'Save annotations (Ctrl+S)'**
  String get annotationSaveShortcut;

  /// No description provided for @annotationDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete selected annotation'**
  String get annotationDelete;

  /// No description provided for @annotationZoomResetTooltip.
  ///
  /// In en, this message translates to:
  /// **'Reset zoom'**
  String get annotationZoomResetTooltip;

  /// No description provided for @annotationSaveSuccess.
  ///
  /// In en, this message translates to:
  /// **'Annotations saved to the project.'**
  String get annotationSaveSuccess;

  /// No description provided for @annotationSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Annotations could not be saved.'**
  String get annotationSaveFailed;

  /// No description provided for @annotationImageOverlayUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Image overlays are unavailable on this device.'**
  String get annotationImageOverlayUnavailable;

  /// No description provided for @annotationImageOverlayCopyFailed.
  ///
  /// In en, this message translates to:
  /// **'The image overlay could not be copied into the project.'**
  String get annotationImageOverlayCopyFailed;

  /// No description provided for @annotationImageOverlayAddFailed.
  ///
  /// In en, this message translates to:
  /// **'The selected image could not be added to this project.'**
  String get annotationImageOverlayAddFailed;

  /// No description provided for @annotationCanvasCreateFirst.
  ///
  /// In en, this message translates to:
  /// **'Create a project before annotating'**
  String get annotationCanvasCreateFirst;

  /// No description provided for @annotationCanvasUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Annotation canvas unavailable'**
  String get annotationCanvasUnavailable;

  /// No description provided for @annotationCanvasCreateFirstHint.
  ///
  /// In en, this message translates to:
  /// **'Create the project before adding annotations.'**
  String get annotationCanvasCreateFirstHint;

  /// No description provided for @annotationPreviewUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Preview image unavailable'**
  String get annotationPreviewUnavailable;

  /// No description provided for @annotationPreviewLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'The project preview could not be loaded. Annotations remain editable.'**
  String get annotationPreviewLoadFailed;

  /// No description provided for @annotationPreviewLoadError.
  ///
  /// In en, this message translates to:
  /// **'The project preview could not be loaded.'**
  String get annotationPreviewLoadError;

  /// No description provided for @annotationToolSelect.
  ///
  /// In en, this message translates to:
  /// **'Select'**
  String get annotationToolSelect;

  /// No description provided for @annotationToolText.
  ///
  /// In en, this message translates to:
  /// **'Text'**
  String get annotationToolText;

  /// No description provided for @annotationToolLine.
  ///
  /// In en, this message translates to:
  /// **'Line'**
  String get annotationToolLine;

  /// No description provided for @annotationToolArrow.
  ///
  /// In en, this message translates to:
  /// **'Arrow'**
  String get annotationToolArrow;

  /// No description provided for @annotationToolRectangle.
  ///
  /// In en, this message translates to:
  /// **'Rectangle'**
  String get annotationToolRectangle;

  /// No description provided for @annotationToolEllipse.
  ///
  /// In en, this message translates to:
  /// **'Ellipse'**
  String get annotationToolEllipse;

  /// No description provided for @annotationToolFreehand.
  ///
  /// In en, this message translates to:
  /// **'Freehand'**
  String get annotationToolFreehand;

  /// No description provided for @annotationToolHighlight.
  ///
  /// In en, this message translates to:
  /// **'Highlight'**
  String get annotationToolHighlight;

  /// No description provided for @annotationToolBlur.
  ///
  /// In en, this message translates to:
  /// **'Blur'**
  String get annotationToolBlur;

  /// No description provided for @annotationToolPixelate.
  ///
  /// In en, this message translates to:
  /// **'Pixelate'**
  String get annotationToolPixelate;

  /// No description provided for @annotationToolRedact.
  ///
  /// In en, this message translates to:
  /// **'Redact'**
  String get annotationToolRedact;

  /// No description provided for @annotationToolImageOverlay.
  ///
  /// In en, this message translates to:
  /// **'Image'**
  String get annotationToolImageOverlay;

  /// No description provided for @annotationToolWatermark.
  ///
  /// In en, this message translates to:
  /// **'Watermark'**
  String get annotationToolWatermark;

  /// No description provided for @annotationToolGenerativeRemoval.
  ///
  /// In en, this message translates to:
  /// **'Remove content'**
  String get annotationToolGenerativeRemoval;

  /// No description provided for @annotationToolDisabled.
  ///
  /// In en, this message translates to:
  /// **'{tool} requires a loaded project'**
  String annotationToolDisabled(String tool);

  /// No description provided for @annotationColorButton.
  ///
  /// In en, this message translates to:
  /// **'{color} annotation color'**
  String annotationColorButton(String color);

  /// No description provided for @annotationFillColorLabel.
  ///
  /// In en, this message translates to:
  /// **'{color} fill'**
  String annotationFillColorLabel(String color);

  /// No description provided for @annotationColorRed.
  ///
  /// In en, this message translates to:
  /// **'Red'**
  String get annotationColorRed;

  /// No description provided for @annotationColorBlue.
  ///
  /// In en, this message translates to:
  /// **'Blue'**
  String get annotationColorBlue;

  /// No description provided for @annotationColorGreen.
  ///
  /// In en, this message translates to:
  /// **'Green'**
  String get annotationColorGreen;

  /// No description provided for @annotationColorOrange.
  ///
  /// In en, this message translates to:
  /// **'Orange'**
  String get annotationColorOrange;

  /// No description provided for @annotationColorBlack.
  ///
  /// In en, this message translates to:
  /// **'Black'**
  String get annotationColorBlack;

  /// No description provided for @annotationColorWhite.
  ///
  /// In en, this message translates to:
  /// **'White'**
  String get annotationColorWhite;

  /// No description provided for @annotationPropertiesTitle.
  ///
  /// In en, this message translates to:
  /// **'Properties'**
  String get annotationPropertiesTitle;

  /// No description provided for @annotationPropertiesSelected.
  ///
  /// In en, this message translates to:
  /// **'Selected: {tool}'**
  String annotationPropertiesSelected(String tool);

  /// No description provided for @annotationPropertiesTool.
  ///
  /// In en, this message translates to:
  /// **'Tool: {tool}'**
  String annotationPropertiesTool(String tool);

  /// No description provided for @annotationWatermarkTextLabel.
  ///
  /// In en, this message translates to:
  /// **'Watermark text'**
  String get annotationWatermarkTextLabel;

  /// No description provided for @annotationTextContentLabel.
  ///
  /// In en, this message translates to:
  /// **'Text content'**
  String get annotationTextContentLabel;

  /// No description provided for @annotationTextHint.
  ///
  /// In en, this message translates to:
  /// **'Enter the words to render'**
  String get annotationTextHint;

  /// No description provided for @annotationFontSizeLabel.
  ///
  /// In en, this message translates to:
  /// **'Font size: {size} px'**
  String annotationFontSizeLabel(int size);

  /// No description provided for @annotationBlurRadiusLabel.
  ///
  /// In en, this message translates to:
  /// **'Blur radius: {radius} px'**
  String annotationBlurRadiusLabel(int radius);

  /// No description provided for @annotationBlockSizeLabel.
  ///
  /// In en, this message translates to:
  /// **'Block size: {size} px'**
  String annotationBlockSizeLabel(int size);

  /// No description provided for @annotationNoOverlayImage.
  ///
  /// In en, this message translates to:
  /// **'No overlay image selected.'**
  String get annotationNoOverlayImage;

  /// No description provided for @annotationProjectAsset.
  ///
  /// In en, this message translates to:
  /// **'Overlay asset: {path}'**
  String annotationProjectAsset(String path);

  /// No description provided for @annotationChooseImage.
  ///
  /// In en, this message translates to:
  /// **'Choose image'**
  String get annotationChooseImage;

  /// No description provided for @annotationReplaceImage.
  ///
  /// In en, this message translates to:
  /// **'Replace image'**
  String get annotationReplaceImage;

  /// No description provided for @annotationFillShape.
  ///
  /// In en, this message translates to:
  /// **'Fill shape'**
  String get annotationFillShape;

  /// No description provided for @annotationFillShapeDescription.
  ///
  /// In en, this message translates to:
  /// **'Uses the selected fill color.'**
  String get annotationFillShapeDescription;

  /// No description provided for @annotationStrokeWidthLabel.
  ///
  /// In en, this message translates to:
  /// **'Stroke width: {width} px'**
  String annotationStrokeWidthLabel(int width);

  /// No description provided for @annotationOpacityLabel.
  ///
  /// In en, this message translates to:
  /// **'Opacity: {percent}%'**
  String annotationOpacityLabel(int percent);

  /// No description provided for @annotationDragCreateHint.
  ///
  /// In en, this message translates to:
  /// **'Drag on the canvas to create. Choose Select to move, resize, or pan and zoom.'**
  String get annotationDragCreateHint;

  /// No description provided for @annotationLoadProjectHint.
  ///
  /// In en, this message translates to:
  /// **'Open a saved project to edit annotations.'**
  String get annotationLoadProjectHint;

  /// No description provided for @annotationGeometryHelp.
  ///
  /// In en, this message translates to:
  /// **'Annotations are saved at full document resolution for export.'**
  String get annotationGeometryHelp;

  /// No description provided for @annotationPropertiesToggle.
  ///
  /// In en, this message translates to:
  /// **'Annotation properties'**
  String get annotationPropertiesToggle;

  /// No description provided for @discoveryNoConfidentSequences.
  ///
  /// In en, this message translates to:
  /// **'No confident sequences found'**
  String get discoveryNoConfidentSequences;

  /// No description provided for @discoveryNoConfidentSequencesMessage.
  ///
  /// In en, this message translates to:
  /// **'These screenshots were left ungrouped so unrelated images are never combined automatically.'**
  String get discoveryNoConfidentSequencesMessage;

  /// No description provided for @discoverySuggestedSequences.
  ///
  /// In en, this message translates to:
  /// **'Suggested sequences'**
  String get discoverySuggestedSequences;

  /// No description provided for @discoverySuggestedSequencesHint.
  ///
  /// In en, this message translates to:
  /// **'Select a visually ordered sequence to create or review.'**
  String get discoverySuggestedSequencesHint;

  /// No description provided for @discoverySequenceCardTitle.
  ///
  /// In en, this message translates to:
  /// **'Sequence {number} ({count, plural, one{1 screenshot} other{{count} screenshots}})'**
  String discoverySequenceCardTitle(int number, int count);

  /// No description provided for @discoveryConfidenceLabel.
  ///
  /// In en, this message translates to:
  /// **'{value}% confidence'**
  String discoveryConfidenceLabel(int value);

  /// No description provided for @discoveryPositionLabel.
  ///
  /// In en, this message translates to:
  /// **'Position {order}: {name}'**
  String discoveryPositionLabel(int order, String name);

  /// No description provided for @discoveryNeedsManualReview.
  ///
  /// In en, this message translates to:
  /// **'Needs manual review ({count})'**
  String discoveryNeedsManualReview(int count);

  /// No description provided for @discoveryUngroupedDescription.
  ///
  /// In en, this message translates to:
  /// **'These images were ambiguous or unrelated and were excluded from automatic sequences.'**
  String get discoveryUngroupedDescription;

  /// No description provided for @discoveryReviewManually.
  ///
  /// In en, this message translates to:
  /// **'Review manually'**
  String get discoveryReviewManually;

  /// No description provided for @discoveryAutomaticSuggestionTitle.
  ///
  /// In en, this message translates to:
  /// **'Automatic sequence suggested'**
  String get discoveryAutomaticSuggestionTitle;

  /// No description provided for @discoveryAutomaticSuggestionMessage.
  ///
  /// In en, this message translates to:
  /// **'This sequence meets the confidence threshold. Create a project to keep the detected order, or review it first.'**
  String get discoveryAutomaticSuggestionMessage;

  /// No description provided for @discoverySequenceSemantics.
  ///
  /// In en, this message translates to:
  /// **'Sequence {number}, {count, plural, one{1 screenshot} other{{count} screenshots}}, {confidence} percent confidence'**
  String discoverySequenceSemantics(int number, int count, int confidence);

  /// No description provided for @discoveryAssetDimensions.
  ///
  /// In en, this message translates to:
  /// **'{width} × {height} px'**
  String discoveryAssetDimensions(int width, int height);

  /// No description provided for @projectBrowserIndexStatusFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Recent projects need attention'**
  String get projectBrowserIndexStatusFailedTitle;

  /// No description provided for @projectBrowserIndexStatusFailedMessage.
  ///
  /// In en, this message translates to:
  /// **'The recent-project list could not be restored.'**
  String get projectBrowserIndexStatusFailedMessage;

  /// No description provided for @projectBrowserIndexStatusRebuildingTitle.
  ///
  /// In en, this message translates to:
  /// **'Rebuilding recent projects'**
  String get projectBrowserIndexStatusRebuildingTitle;

  /// No description provided for @projectBrowserIndexStatusRebuildingMessage.
  ///
  /// In en, this message translates to:
  /// **'Refreshing the recent-project list from saved project folders. Project files remain unchanged.'**
  String get projectBrowserIndexStatusRebuildingMessage;

  /// No description provided for @projectBrowserIndexStatusLoadingTitle.
  ///
  /// In en, this message translates to:
  /// **'Loading recent projects'**
  String get projectBrowserIndexStatusLoadingTitle;

  /// No description provided for @projectBrowserIndexStatusLoadingMessage.
  ///
  /// In en, this message translates to:
  /// **'Checking saved projects…'**
  String get projectBrowserIndexStatusLoadingMessage;

  /// No description provided for @dropImagesToImport.
  ///
  /// In en, this message translates to:
  /// **'Drop images to import'**
  String get dropImagesToImport;

  /// No description provided for @advancedToolsImportIntoStitcher.
  ///
  /// In en, this message translates to:
  /// **'Import into Stitcher'**
  String get advancedToolsImportIntoStitcher;

  /// No description provided for @advancedToolsImportRecording.
  ///
  /// In en, this message translates to:
  /// **'Import recording into Stitcher'**
  String get advancedToolsImportRecording;

  /// No description provided for @importVideoStagingUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Recording import is unavailable on this platform. Install the required media tools or select screenshots manually.'**
  String get importVideoStagingUnavailable;

  /// No description provided for @importVideoDirectStagingUnsupported.
  ///
  /// In en, this message translates to:
  /// **'Direct import of captured recordings is unavailable on this platform. Use \"Import screen recording\" or choose images manually.'**
  String get importVideoDirectStagingUnsupported;

  /// No description provided for @importVideoBackendUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Desktop video import requires FFmpeg and FFprobe. Install both tools or set STITCHER_FFMPEG and STITCHER_FFPROBE.'**
  String get importVideoBackendUnavailable;

  /// No description provided for @importVideoSourceMissing.
  ///
  /// In en, this message translates to:
  /// **'The screen recording file is no longer available.'**
  String get importVideoSourceMissing;

  /// No description provided for @advancedToolsMockupFitCoverTop.
  ///
  /// In en, this message translates to:
  /// **'Cover top'**
  String get advancedToolsMockupFitCoverTop;

  /// No description provided for @advancedToolsMockupFitCover.
  ///
  /// In en, this message translates to:
  /// **'Cover'**
  String get advancedToolsMockupFitCover;

  /// No description provided for @advancedToolsMockupFitContain.
  ///
  /// In en, this message translates to:
  /// **'Contain'**
  String get advancedToolsMockupFitContain;

  /// No description provided for @advancedToolsMockupExport.
  ///
  /// In en, this message translates to:
  /// **'Export mockup'**
  String get advancedToolsMockupExport;

  /// No description provided for @advancedToolsMockupOpenProjectHint.
  ///
  /// In en, this message translates to:
  /// **'Open or create a project to preview and export a device mockup.'**
  String get advancedToolsMockupOpenProjectHint;

  /// No description provided for @advancedToolsMockupRequiresEngine.
  ///
  /// In en, this message translates to:
  /// **'Image processing is unavailable for mockup export.'**
  String get advancedToolsMockupRequiresEngine;

  /// No description provided for @advancedToolsMockupDestinationUnavailable.
  ///
  /// In en, this message translates to:
  /// **'File export destination selection is unavailable on this device.'**
  String get advancedToolsMockupDestinationUnavailable;

  /// No description provided for @advancedToolsMockupExported.
  ///
  /// In en, this message translates to:
  /// **'Exported mockup ({width} × {height}) to {path}'**
  String advancedToolsMockupExported(int width, int height, String path);

  /// No description provided for @advancedToolsOpenFolder.
  ///
  /// In en, this message translates to:
  /// **'Open folder'**
  String get advancedToolsOpenFolder;

  /// No description provided for @advancedToolsConfigure.
  ///
  /// In en, this message translates to:
  /// **'Configure…'**
  String get advancedToolsConfigure;

  /// No description provided for @advancedToolsClearConfiguration.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get advancedToolsClearConfiguration;

  /// No description provided for @advancedToolsSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get advancedToolsSave;

  /// No description provided for @advancedToolsCloudConfigureHint.
  ///
  /// In en, this message translates to:
  /// **'Configure an HTTPS sync endpoint and session token.'**
  String get advancedToolsCloudConfigureHint;

  /// No description provided for @advancedToolsCloudNeedsProjectHint.
  ///
  /// In en, this message translates to:
  /// **'Open or create a project to upload or download sync data.'**
  String get advancedToolsCloudNeedsProjectHint;

  /// No description provided for @advancedToolsCloudEndpointLabel.
  ///
  /// In en, this message translates to:
  /// **'HTTPS sync endpoint URL'**
  String get advancedToolsCloudEndpointLabel;

  /// No description provided for @advancedToolsCloudConfigTitle.
  ///
  /// In en, this message translates to:
  /// **'Configure cloud synchronization'**
  String get advancedToolsCloudConfigTitle;

  /// No description provided for @advancedToolsCloudConfigDescription.
  ///
  /// In en, this message translates to:
  /// **'Enter your sync server URL and a session bearer token.'**
  String get advancedToolsCloudConfigDescription;

  /// No description provided for @advancedToolsPluginsConfigureHint.
  ///
  /// In en, this message translates to:
  /// **'Configure an HTTPS plugin catalog URL and session token.'**
  String get advancedToolsPluginsConfigureHint;

  /// No description provided for @advancedToolsPluginsEndpointLabel.
  ///
  /// In en, this message translates to:
  /// **'HTTPS plugin catalog URL'**
  String get advancedToolsPluginsEndpointLabel;

  /// No description provided for @advancedToolsPluginsConfigTitle.
  ///
  /// In en, this message translates to:
  /// **'Configure plugin catalog'**
  String get advancedToolsPluginsConfigTitle;

  /// No description provided for @advancedToolsPluginsConfigDescription.
  ///
  /// In en, this message translates to:
  /// **'Enter your plugin catalog URL and a session bearer token.'**
  String get advancedToolsPluginsConfigDescription;

  /// No description provided for @advancedToolsConfiguredEndpoint.
  ///
  /// In en, this message translates to:
  /// **'Endpoint: {endpoint}'**
  String advancedToolsConfiguredEndpoint(String endpoint);

  /// No description provided for @advancedToolsBearerTokenLabel.
  ///
  /// In en, this message translates to:
  /// **'Bearer token'**
  String get advancedToolsBearerTokenLabel;

  /// No description provided for @advancedToolsBearerTokenHelper.
  ///
  /// In en, this message translates to:
  /// **'Kept in memory for this session only and never written to disk.'**
  String get advancedToolsBearerTokenHelper;

  /// No description provided for @advancedToolsConfigInvalidUrl.
  ///
  /// In en, this message translates to:
  /// **'Enter a valid HTTPS URL without embedded credentials.'**
  String get advancedToolsConfigInvalidUrl;

  /// No description provided for @advancedToolsConfigEmptyToken.
  ///
  /// In en, this message translates to:
  /// **'Enter a non-empty bearer token.'**
  String get advancedToolsConfigEmptyToken;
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
