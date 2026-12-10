// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Spanish Castilian (`es`).
class AppLocalizationsEs extends AppLocalizations {
  AppLocalizationsEs([String locale = 'es']) : super(locale);

  @override
  String get appTitle => 'Stitcher';

  @override
  String get appLogoLabel => 'Stitcher';

  @override
  String get projects => 'Proyectos';

  @override
  String get recent => 'Recientes';

  @override
  String get settings => 'Configuración';

  @override
  String get importImages => 'Importar imágenes';

  @override
  String get homeImportShortcutTooltip => 'Importar imágenes (Ctrl+N)';

  @override
  String get newProject => 'Nuevo proyecto';

  @override
  String get recentScreenshotsTitle => 'Capturas recientes';

  @override
  String get refreshRecentScreenshots => 'Actualizar capturas recientes';

  @override
  String get scanningRecentScreenshots => 'Buscando capturas recientes';

  @override
  String get discoveryScanningStatus => 'Buscando capturas recientes…';

  @override
  String get noRecentScreenshots => 'No se encontraron capturas recientes';

  @override
  String discoverySkippedTitle(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'No se pudieron leer $count capturas',
      one: 'No se pudo leer 1 captura',
    );
    return '$_temp0';
  }

  @override
  String discoverySkippedDetail(String name, String reason) {
    return 'Se omitió “$name”: $reason';
  }

  @override
  String discoverySkippedSemantics(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'No se pudieron leer $count capturas',
      one: 'No se pudo leer 1 captura',
    );
    return '$_temp0';
  }

  @override
  String get discoverySkippedUnsupportedFormat =>
      'formato de imagen no compatible';

  @override
  String get discoverySkippedTooLarge => 'la imagen es demasiado grande';

  @override
  String get discoverySkippedUnreadable => 'la imagen no se pudo decodificar';

  @override
  String recentScreenshotCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count capturas recientes',
      one: '1 captura reciente',
      zero: 'Ninguna captura reciente',
    );
    return '$_temp0';
  }

  @override
  String get loadingSettings => 'Cargando la configuración de Stitcher';

  @override
  String get onboardingStitchTitle => 'Unir capturas';

  @override
  String get onboardingStitchDescription =>
      'Combina automáticamente capturas de desplazamiento en una sola imagen continua.';

  @override
  String get onboardingAlignmentTitle => 'Alineación inteligente';

  @override
  String get onboardingAlignmentDescription =>
      'La detección automática de superposición alinea el contenido desplazado y evita las barras fijas.';

  @override
  String get onboardingExportTitle => 'Editar y exportar';

  @override
  String get onboardingExportSlicedDescription =>
      'Ajusta las uniones, añade anotaciones y exporta a PNG, JPEG, WebP, PDF o imágenes divididas.';

  @override
  String get onboardingExportDescription =>
      'Ajusta las uniones, añade anotaciones y exporta a los formatos compatibles con este dispositivo.';

  @override
  String get next => 'Siguiente';

  @override
  String get getStarted => 'Comenzar';

  @override
  String get skip => 'Omitir';

  @override
  String pageOfPages(int page, int pageCount) {
    return 'Página $page de $pageCount';
  }

  @override
  String onboardingPageIndicatorLabel(int page, int pageCount) {
    return 'Ir a la página $page de $pageCount';
  }

  @override
  String get projectBrowserSettingsTooltip => 'Configuración';

  @override
  String get projectBrowserCreateFirstTitle => 'Crea tu primera unión';

  @override
  String get projectBrowserIconLabel => 'Unión de capturas';

  @override
  String get projectBrowserCreateFirstDescription =>
      'Importa capturas, confirma su orden y Stitcher las alineará automáticamente.';

  @override
  String get projectBrowserEngineUnavailableTitle =>
      'Procesamiento de imágenes no disponible';

  @override
  String get projectBrowserEngineUnavailableMessage =>
      'El procesamiento de imágenes no está disponible en esta compilación. Todavía puedes consultar los proyectos existentes.';

  @override
  String get projectBrowserProjectRecoveryFailedTitle =>
      'No se pudo recuperar el proyecto';

  @override
  String get projectBrowserOpenFailedMessage =>
      'No se pudo abrir ni recuperar el proyecto.';

  @override
  String get projectBrowserRecoveredTitle => 'Proyecto recuperado';

  @override
  String get projectBrowserRecoveredMessage =>
      'Abierto desde la copia de recuperación más reciente.';

  @override
  String projectBrowserOpenProjectLabel(String name) {
    return 'Abrir el proyecto $name';
  }

  @override
  String projectBrowserProjectMeta(int count, String opened) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count fuentes',
      one: '1 fuente',
    );
    return '$_temp0, $opened';
  }

  @override
  String get projectBrowserDeleteTitle => '¿Eliminar proyecto?';

  @override
  String projectBrowserDeleteMessage(String name) {
    return '¿Eliminar \"$name\" y todos los archivos administrados del proyecto? Esta acción no se puede deshacer.';
  }

  @override
  String get projectBrowserDeleteAction => 'Eliminar';

  @override
  String get projectBrowserDeleteTooltip => 'Eliminar proyecto';

  @override
  String get projectBrowserDeleteFailedTitle =>
      'No se pudo eliminar el proyecto';

  @override
  String get projectBrowserDeleteFailedMessage =>
      'No se pudo eliminar el proyecto.';

  @override
  String get settingsSessionOnlyTitle =>
      'La configuración solo dura esta sesión';

  @override
  String get settingsSessionOnlyMessage =>
      'El almacenamiento persistente no está disponible en este dispositivo. Las preferencias se restablecen al cerrar Stitcher.';

  @override
  String get settingsPersistenceProblemTitle =>
      'No se pudo guardar la configuración';

  @override
  String get settingsProblemTitle => 'Problema de configuración';

  @override
  String get settingsAppearanceSection => 'Apariencia';

  @override
  String get settingsThemeTitle => 'Tema';

  @override
  String get settingsThemeSystem => 'Sistema';

  @override
  String get settingsThemeLight => 'Claro';

  @override
  String get settingsThemeDark => 'Oscuro';

  @override
  String get settingsStorageSection => 'Almacenamiento';

  @override
  String get settingsCopySourcesTitle => 'Copiar fuentes al proyecto';

  @override
  String get settingsCopySourcesRequired =>
      'Siempre activado en esta plataforma para que los proyectos sigan siendo editables si las imágenes originales se mueven.';

  @override
  String get settingsCopySourcesOptional =>
      'Mantiene los proyectos autocontenidos. Desactívalo para referenciar los archivos de escritorio en su ubicación.';

  @override
  String get settingsWatchedFoldersSection => 'Carpetas vigiladas';

  @override
  String get settingsWatchingUnavailableTitle =>
      'La vigilancia de carpetas no está disponible';

  @override
  String get settingsWatchingUnavailableMessage =>
      'Usa la detección de capturas recientes o el selector de imágenes del sistema.';

  @override
  String settingsStopWatchingTooltip(String folder) {
    return 'Dejar de vigilar $folder';
  }

  @override
  String get settingsAddWatchedFolderTitle => 'Añadir carpeta vigilada';

  @override
  String get settingsAddWatchedFolderMessage =>
      'Elige una carpeta para analizar automáticamente las nuevas capturas.';

  @override
  String get settingsProcessingSection => 'Procesamiento';

  @override
  String get settingsMemoryBudgetTitle => 'Límite de memoria';

  @override
  String settingsMemoryBudgetMessage(int memory) {
    return 'Objetivo máximo de $memory MiB de memoria de trabajo';
  }

  @override
  String settingsMemoryOption(int memory) {
    return '$memory MiB';
  }

  @override
  String get settingsMemoryOptionGiB => '1 GiB';

  @override
  String get settingsAutomaticDiscoveryTitle =>
      'Detección automática de capturas';

  @override
  String get settingsAutomaticDiscoveryMessage =>
      'Busca capturas recientes al iniciar o al volver a la aplicación.';

  @override
  String get settingsFloatingUiTitle => 'Eliminación de interfaz flotante';

  @override
  String get settingsFloatingUiMessage =>
      'Detecta elementos flotantes fijos repetidos durante la alineación.';

  @override
  String get settingsPrivacySection => 'Privacidad e información';

  @override
  String get settingsOfflineTitle => 'Diseñado para funcionar sin conexión';

  @override
  String settingsOfflineMessage(String platform) {
    return 'Sin cuenta, anuncios, telemetría, subida a la nube ni marca de agua añadida. Plataforma: $platform.';
  }

  @override
  String get settingsVersion => 'Versión 0.1.0';

  @override
  String get tools => 'Herramientas';

  @override
  String get advancedToolsTitle => 'Captura y herramientas';

  @override
  String get advancedToolsDescription =>
      'Captura pantallas o páginas web, extrae texto, enmarca dispositivos y gestiona sincronización o complementos opcionales.';

  @override
  String get advancedToolsCaptureTitle => 'Captura de pantalla en directo';

  @override
  String get advancedToolsCaptureMessage =>
      'Graba una sesión de desplazamiento mediante el diálogo de captura del sistema.';

  @override
  String get advancedToolsStartCapture => 'Iniciar captura';

  @override
  String get advancedToolsStopCapture => 'Detener y conservar la grabación';

  @override
  String advancedToolsCaptureSaved(String name) {
    return 'Grabación guardada: $name';
  }

  @override
  String get advancedToolsWebTitle => 'Captura de página web';

  @override
  String get advancedToolsWebMessage =>
      'Captura una página web HTTPS completa en una imagen.';

  @override
  String get advancedToolsWebUrlLabel => 'URL HTTPS';

  @override
  String get advancedToolsWebUrlHint => 'https://example.com';

  @override
  String get advancedToolsCapturePage => 'Capturar página';

  @override
  String get advancedToolsOcrTitle => 'Reconocimiento de texto (OCR)';

  @override
  String get advancedToolsOcrMessage =>
      'Extrae texto seleccionable de cualquier captura o imagen.';

  @override
  String get advancedToolsOcrLanguageLabel => 'Idioma de reconocimiento';

  @override
  String get advancedToolsRunOcr => 'Elegir imagen y leer texto';

  @override
  String get advancedToolsOcrResult => 'Texto reconocido';

  @override
  String advancedToolsOcrResultLine(String label, String text) {
    return '$label: $text';
  }

  @override
  String get advancedToolsOcrNoText =>
      'No se detectó texto legible en la imagen seleccionada.';

  @override
  String get advancedToolsCopyText => 'Copiar texto';

  @override
  String get advancedToolsCopied => 'Texto reconocido copiado';

  @override
  String get advancedToolsMockupsTitle => 'Marcos de dispositivos';

  @override
  String get advancedToolsMockupsMessage =>
      'Coloca el proyecto actual en marcos de teléfono, tableta, navegador o portátil.';

  @override
  String advancedToolsMockupBounds(int width, int height) {
    return 'Área de pantalla: $width × $height';
  }

  @override
  String get advancedToolsMockupPreviewLoading => 'Generando vista previa…';

  @override
  String get advancedToolsMockupPreviewUnavailable =>
      'Vista previa en vivo no disponible';

  @override
  String get advancedToolsMockupExporting => 'Exportando marco de dispositivo…';

  @override
  String get advancedToolsMockupCancelExport => 'Cancelar exportación';

  @override
  String get advancedToolsMockupExportCancelled =>
      'Exportación de marco cancelada.';

  @override
  String get advancedToolsCloudTitle => 'Sincronización en la nube';

  @override
  String get advancedToolsPush => 'Subir';

  @override
  String get advancedToolsPull => 'Descargar';

  @override
  String advancedToolsCloudPushed(String revision) {
    return 'Proyecto subido (revisión $revision).';
  }

  @override
  String advancedToolsCloudPulled(String revision) {
    return 'Proyecto descargado (revisión $revision).';
  }

  @override
  String get advancedToolsPluginsTitle => 'Catálogo de complementos';

  @override
  String advancedToolsPluginsAvailable(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count complementos disponibles',
      one: '1 complemento disponible',
      zero: 'No se descubrieron complementos',
    );
    return '$_temp0';
  }

  @override
  String get advancedToolsPluginsInstalledTitle => 'Complementos instalados';

  @override
  String get advancedToolsPluginUninstall => 'Desinstalar';

  @override
  String advancedToolsPluginUninstallTooltip(String name) {
    return 'Desinstalar $name';
  }

  @override
  String advancedToolsPluginInstalled(String name) {
    return 'Se instaló $name.';
  }

  @override
  String advancedToolsPluginUninstalled(String name) {
    return 'Se desinstaló $name.';
  }

  @override
  String get advancedToolsDiscover => 'Descubrir';

  @override
  String advancedToolsInstall(String name) {
    return 'Instalar $name';
  }

  @override
  String get advancedToolsPluginPermissionsTitle =>
      'Revisar permisos del complemento';

  @override
  String advancedToolsPluginPermissionsMessage(String permissions) {
    return 'Este complemento declara estos permisos: $permissions. Se guarda en una carpeta aislada y Stitcher no lo ejecutará automáticamente.';
  }

  @override
  String get advancedToolsPluginNoPermissions =>
      'No declara permisos adicionales.';

  @override
  String get advancedToolsPluginInstall => 'Instalar';

  @override
  String get advancedToolsCancel => 'Cancelar';

  @override
  String get advancedToolsOk => 'Aceptar';

  @override
  String get advancedToolsShowToken => 'Mostrar token';

  @override
  String get advancedToolsHideToken => 'Ocultar token';

  @override
  String get advancedToolsErrorBannerTitle => 'La acción no se pudo completar';

  @override
  String advancedToolsUnavailable(String name) {
    return '$name no está disponible o no está configurado en este dispositivo.';
  }

  @override
  String get settingsRestoreFailed =>
      'No se pudieron restaurar las carpetas vigiladas guardadas.';

  @override
  String get settingsFolderSelectionFailed =>
      'No se pudo vigilar la carpeta seleccionada.';

  @override
  String get settingsFolderListUpdateFailed =>
      'No se pudo actualizar la lista de carpetas vigiladas.';

  @override
  String get settingsSaveFailed =>
      'No se pudo guardar un cambio de configuración.';

  @override
  String get settingsOperationFailed =>
      'No se pudo completar la operación de configuración.';

  @override
  String get importChooseTitle =>
      'Elige las capturas en el orden del documento';

  @override
  String get importChooseDescription =>
      'Reordena la selección antes de crear el proyecto unido.';

  @override
  String get importUntitledProject => 'Unión sin título';

  @override
  String get importProjectNameLabel => 'Nombre del proyecto';

  @override
  String get importProjectNameHelper =>
      'Se usa como título del proyecto guardado y nombre predeterminado al exportar.';

  @override
  String get importProjectUnavailableTitle =>
      'Creación de proyectos no disponible';

  @override
  String get importProblemTitle => 'Problema de importación';

  @override
  String get importSelectImagesLabel => 'Seleccionar capturas';

  @override
  String get importOpeningPicker => 'Abriendo el selector de imágenes…';

  @override
  String get importSelectImages => 'Seleccionar imágenes';

  @override
  String get importPickerHint =>
      'PNG, JPEG o WebP mediante el selector del sistema';

  @override
  String get importPasteImage => 'Pegar imagen';

  @override
  String get importScreenRecording => 'Importar grabación de pantalla';

  @override
  String get importVideoReadyTitle => 'Grabación lista';

  @override
  String get importAddImages => 'Añadir imágenes';

  @override
  String get importReviewSelection => 'Revisar selección';

  @override
  String get importCreateProject => 'Crear proyecto';

  @override
  String get importRequiresEngine =>
      'El procesamiento de imágenes no está disponible';

  @override
  String get importWorking => 'Procesando…';

  @override
  String get importCancel => 'Cancelar';

  @override
  String get importCancelFailed => 'No se pudo cancelar la operación activa.';

  @override
  String get importWaitOrCancel =>
      'Espera a que termine la importación actual o cancélala antes de salir.';

  @override
  String get importUnavailableMessage =>
      'La importación de imágenes no está disponible en este dispositivo.';

  @override
  String get importSelecting => 'Seleccionando imágenes…';

  @override
  String get importSelectionFailed => 'No se pudieron seleccionar las imágenes';

  @override
  String get importSelectionRetry =>
      'No se pudieron seleccionar las imágenes. Inténtalo de nuevo.';

  @override
  String get importClipboardReading => 'Leyendo la imagen del portapapeles…';

  @override
  String get importClipboardMissing =>
      'No se encontró ninguna imagen en el portapapeles';

  @override
  String get importClipboardHint =>
      'Copia una imagen PNG, JPEG o WebP e inténtalo de nuevo.';

  @override
  String get importClipboardFailed =>
      'No se pudo importar desde el portapapeles';

  @override
  String get importCreating => 'Creando proyecto…';

  @override
  String get importAnalyzing => 'Analizando proyecto…';

  @override
  String get importAnalysisComplete => 'Análisis completado';

  @override
  String get importCreationFailed => 'No se pudo crear el proyecto';

  @override
  String get importCreationNoFilesChanged =>
      'No se pudo crear el proyecto. No se modificó ningún archivo fuente.';

  @override
  String get importAnalysisFailed => 'El análisis del proyecto no se completó.';

  @override
  String get importOperationFailed =>
      'No se pudo completar la operación de importación.';

  @override
  String get importDropHint =>
      'Suelta archivos de imagen PNG, JPEG o WebP para importarlos.';

  @override
  String get importDimensionsPending =>
      'Las dimensiones se leen durante el análisis';

  @override
  String get importSelectingVideo => 'Seleccionando una grabación de pantalla…';

  @override
  String get importExtractingVideoFrames =>
      'Extrayendo fotogramas de la grabación…';

  @override
  String get importVideoCancelled =>
      'Se canceló la extracción de fotogramas del vídeo.';

  @override
  String get importVideoFramesInsufficient =>
      'La grabación no contiene suficientes fotogramas legibles.';

  @override
  String get importVideoSelectionFailed =>
      'No se completó el análisis de la grabación.';

  @override
  String get importVideoSelectionResultMissing =>
      'El análisis de la grabación no devolvió fotogramas seleccionados.';

  @override
  String get importVideoSelectionInsufficient =>
      'No se encontró una secuencia desplazable que se pueda unir.';

  @override
  String get importVideoImportFailed =>
      'No se pudo importar la grabación de pantalla.';

  @override
  String importVideoRunsDetected(int count, int frames) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Se detectaron $count recorridos',
      one: 'Se detectó 1 recorrido',
    );
    String _temp1 = intl.Intl.pluralLogic(
      frames,
      locale: localeName,
      other: 'Se añadieron $frames fotogramas clave',
      one: 'Se añadió 1 fotograma clave',
    );
    return '$_temp0. $_temp1 del recorrido más largo; los cambios de dirección permanecen separados.';
  }

  @override
  String importVideoKeyframesAdded(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'Se añadieron $count fotogramas clave que se pueden unir de la grabación.',
      one: 'Se añadió 1 fotograma clave que se puede unir de la grabación.',
    );
    return '$_temp0';
  }

  @override
  String importAssetMeta(String dimensions, String size) {
    return '$dimensions, $size MB';
  }

  @override
  String importRemoveTooltip(String name) {
    return 'Quitar $name';
  }

  @override
  String get discoveryUnavailableTitle => 'Detección no disponible';

  @override
  String get discoveryLoadFailed =>
      'No se pudieron cargar las capturas recientes.';

  @override
  String get discoveryPermissionRequired =>
      'Se necesita acceso a las fotos para detectar capturas recientes.';

  @override
  String get discoveryPlatformActionFailed =>
      'No se pudo completar la detección de capturas recientes.';

  @override
  String get discoveryEngineUnavailable =>
      'El procesamiento de imágenes no está disponible para agrupar capturas.';

  @override
  String get discoveryGroupingCancelled =>
      'Se canceló la agrupación de capturas.';

  @override
  String get discoveryGroupingIncomplete =>
      'La agrupación de capturas recientes no devolvió ningún resultado.';

  @override
  String discoveryEngineErrorWithDetail(String detail) {
    return 'El procesamiento de imágenes informó: $detail';
  }

  @override
  String get discoveryRetry => 'Reintentar';

  @override
  String get discoveryPullToRefresh =>
      'Desliza para actualizar o elige Nuevo proyecto para seleccionar imágenes manualmente.';

  @override
  String get discoveryCreateProject => 'Crear proyecto';

  @override
  String get discoveryReview => 'Revisar';

  @override
  String get homePlatformActionFailed => 'No se pudo completar la acción.';

  @override
  String sharedImagesPartial(int rejected, int overflow) {
    String _temp0 = intl.Intl.pluralLogic(
      rejected,
      locale: localeName,
      other: '$rejected rechazadas',
      one: '1 rechazada',
    );
    String _temp1 = intl.Intl.pluralLogic(
      overflow,
      locale: localeName,
      other: '$overflow sobre el límite',
      one: '1 sobre el límite',
    );
    return 'No se pudieron importar algunas imágenes compartidas ($_temp0, $_temp1).';
  }

  @override
  String sharedImagesRejectedOnly(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count rechazadas',
      one: '1 rechazada',
    );
    return 'No se pudieron importar algunas imágenes compartidas ($_temp0).';
  }

  @override
  String sharedImagesOverflowOnly(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count sobre el límite',
      one: '1 sobre el límite',
    );
    return 'No se pudieron importar algunas imágenes compartidas ($_temp0).';
  }

  @override
  String get sharedImagesReceiveFailed =>
      'No se pudieron importar las imágenes compartidas.';

  @override
  String get sharedImagesEventFailed =>
      'No se pudieron leer las notificaciones de imágenes compartidas.';

  @override
  String get sharedImagesCouldNotImport =>
      'No se pudieron importar las imágenes compartidas.';

  @override
  String get commonCancel => 'Cancelar';

  @override
  String get commonRetry => 'Reintentar';

  @override
  String commonPercent(int value) {
    return '$value%';
  }

  @override
  String commonPercentSemantics(int value) {
    return '$value por ciento';
  }

  @override
  String commonPixelsSemantics(int value) {
    String _temp0 = intl.Intl.pluralLogic(
      value,
      locale: localeName,
      other: '$value píxeles',
      one: '1 píxel',
    );
    return '$_temp0';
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
      'Crea y analiza un proyecto antes de recortarlo.';

  @override
  String get composerCreateBeforeReordering =>
      'Crea el proyecto antes de cambiar el orden de las fuentes.';

  @override
  String get composerNeedTwoSourcesToReorder =>
      'Añade al menos dos fuentes antes de cambiar su orden.';

  @override
  String get composerReorderAnalysisFailed =>
      'Se guardó el orden de las fuentes, pero no se pudieron analizar sus uniones.';

  @override
  String get composerReorderCropReset =>
      'Orden de fuentes guardado. El recorte se restableció porque cambió la geometría del documento.';

  @override
  String get composerReorderSaveFailed =>
      'No se pudo guardar el orden de las fuentes. El proyecto no se modificó.';

  @override
  String get composerAddedImagesAnalysisFailed =>
      'No se pudieron analizar las imágenes añadidas.';

  @override
  String get composerDropImportFailed =>
      'No se pudieron importar las imágenes soltadas.';

  @override
  String composerOperationFailedWithDetail(String detail) {
    return 'El procesamiento de imágenes informó: $detail';
  }

  @override
  String composerPlatformActionFailedWithDetail(String detail) {
    return 'Error en la acción: $detail';
  }

  @override
  String get composerFileMenu => 'Archivo';

  @override
  String get composerEditMenu => 'Editar';

  @override
  String get composerViewMenu => 'Ver';

  @override
  String get composerSaveAsMenu => 'Guardar como…';

  @override
  String get composerExportMenu => 'Exportar…';

  @override
  String get composerCloseProjectMenu => 'Cerrar proyecto';

  @override
  String get composerZoomIn => 'Acercar';

  @override
  String get composerZoomOut => 'Alejar';

  @override
  String get composerZoomReset => 'Tamaño real (100%)';

  @override
  String get composerZoomFit => 'Ajustar a la vista';

  @override
  String get composerCompositionLayoutTooltip =>
      'Disposición de la composición';

  @override
  String get composerModeSmartVertical => 'Vertical inteligente';

  @override
  String get composerModeVertical => 'Vertical simple';

  @override
  String get composerModeHorizontal => 'Horizontal simple';

  @override
  String get composerImportingDroppedImagesSemantics =>
      'Importando imágenes soltadas';

  @override
  String get composerUpdatingSourceOrderSemantics =>
      'Actualizando el orden de las fuentes del proyecto';

  @override
  String get composerSourceOrderProblemTitle =>
      'Problema con el orden de las fuentes';

  @override
  String get composerDropImportProblemTitle =>
      'Problema al importar archivos soltados';

  @override
  String get composerRecoveredBackupTitle =>
      'Copia de seguridad del proyecto recuperada';

  @override
  String get composerRecoveredBackupMessage =>
      'El archivo principal del proyecto estaba dañado; esta sesión usa la copia de recuperación más reciente.';

  @override
  String get composerCropWholeNumberError =>
      'Introduce límites de recorte con números enteros.';

  @override
  String get composerCropInsideCanvasError =>
      'El recorte debe permanecer dentro del lienzo del proyecto.';

  @override
  String get composerCropDocumentTitle => 'Recortar documento';

  @override
  String composerCanvasDimensions(int width, int height) {
    final intl.NumberFormat widthNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String widthString = widthNumberFormat.format(width);
    final intl.NumberFormat heightNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String heightString = heightNumberFormat.format(height);

    return 'Lienzo: $widthString × $heightString px';
  }

  @override
  String get composerCropXLabel => 'X';

  @override
  String get composerCropYLabel => 'Y';

  @override
  String get composerCropWidthLabel => 'Ancho';

  @override
  String get composerCropHeightLabel => 'Alto';

  @override
  String get composerUseFullCanvas => 'Usar todo el lienzo';

  @override
  String get composerApplyCrop => 'Aplicar recorte';

  @override
  String composerSourcesCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count fuentes',
      one: '1 fuente',
      zero: 'Ninguna fuente',
    );
    return '$_temp0';
  }

  @override
  String get composerNoSourcesLoaded => 'No hay fuentes cargadas';

  @override
  String composerSourceNumber(int number) {
    return 'Fuente $number';
  }

  @override
  String get composerInspectAndReorderSources =>
      'Toca para revisar y reordenar las fuentes.';

  @override
  String get composerOrderEditableAfterCreation =>
      'El orden de las fuentes se puede editar después de crear el proyecto.';

  @override
  String get composerReorderSourcesTitle => 'Reordenar fuentes del proyecto';

  @override
  String get composerSaveOrder => 'Guardar orden';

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
      'Vista previa del documento unido no disponible';

  @override
  String get composerPreviewSemantics => 'Vista previa del documento unido';

  @override
  String composerZoom(int value) {
    return '$value%';
  }

  @override
  String get composerCreateForPreview =>
      'Crea este proyecto para generar una vista previa unida.';

  @override
  String get composerPreviewUnavailableTitle => 'Vista previa no disponible';

  @override
  String get composerRenderingPreviewSemantics =>
      'Generando vista previa del documento';

  @override
  String get composerPreviewRenderFailed =>
      'No se pudo generar la vista previa del documento.';

  @override
  String get composerPreviewFailedTitle => 'Error en la vista previa';

  @override
  String get composerPreviewFileOpenFailed =>
      'No se pudo abrir el archivo de vista previa generado.';

  @override
  String get composerRefreshPreview => 'Actualizar vista previa';

  @override
  String get composerUpdateFailedTitle => 'No se pudo actualizar el compositor';

  @override
  String get composerLayoutTitle => 'Disposición';

  @override
  String get composerSetCrop => 'Definir recorte';

  @override
  String get composerEditCrop => 'Editar recorte';

  @override
  String get composerEngineStatusTitle => 'Estado de procesamiento';

  @override
  String get composerEngineReady => 'Procesamiento de imágenes listo.';

  @override
  String get composerEngineUnavailable =>
      'El procesamiento de imágenes no está disponible.';

  @override
  String get composerJoinAnalysisTitle => 'Análisis de uniones';

  @override
  String composerAcceptedJoins(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count aceptadas',
      one: '1 aceptada',
      zero: '0 aceptadas',
    );
    return '$_temp0';
  }

  @override
  String composerReviewJoins(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count por revisar',
      one: '1 por revisar',
      zero: '0 por revisar',
    );
    return '$_temp0';
  }

  @override
  String composerRejectedJoins(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count rechazadas',
      one: '1 rechazada',
      zero: '0 rechazadas',
    );
    return '$_temp0';
  }

  @override
  String composerJoinNumber(int number) {
    return 'Unión $number';
  }

  @override
  String get composerJoinAccepted => 'Aceptada';

  @override
  String get composerJoinReviewRecommended => 'Se recomienda revisar';

  @override
  String get composerJoinRejectedInsufficientOverlap =>
      'Rechazada: superposición insuficiente';

  @override
  String get composerJoinRejectedAmbiguous => 'Rechazada: alineación ambigua';

  @override
  String get composerJoinRejectedUnrelated =>
      'Rechazada: imágenes no relacionadas';

  @override
  String get composerJoinRejectedUnsupportedGeometry =>
      'Rechazada: geometría no compatible';

  @override
  String get composerSeams => 'Uniones';

  @override
  String get composerAnnotate => 'Anotar';

  @override
  String get composerCrop => 'Recortar';

  @override
  String get composerExport => 'Exportar';

  @override
  String get composerCropShortcut => 'Ctrl+3';

  @override
  String get composerSeamsShortcut => 'Ctrl+1';

  @override
  String get composerAnnotationsShortcut => 'Ctrl+2';

  @override
  String get composerExportShortcut => 'Ctrl+E';

  @override
  String composerToolbarTooltip(String label, String shortcut) {
    return '$label ($shortcut)';
  }

  @override
  String get exportTitle => 'Exportar';

  @override
  String get exportPreparing => 'Preparando la exportación…';

  @override
  String get exportFinalizing => 'Finalizando la exportación…';

  @override
  String get exportUnavailable => 'Exportación no disponible';

  @override
  String get exportDestinationFailed => 'Error en el destino de exportación';

  @override
  String get exportFailed => 'Error de exportación';

  @override
  String get exportDestinationNotReplaced =>
      'La exportación falló. El destino no se reemplazó.';

  @override
  String get exportPreviewLoadFailed =>
      'No se pudo cargar la vista previa de exportación.';

  @override
  String get exportCreateProjectBeforeExporting =>
      'Crea un proyecto antes de exportar';

  @override
  String get exportReviewedSelectionNotProject =>
      'Crea el proyecto a partir de esta selección antes de exportar.';

  @override
  String get exportProblemTitle => 'Problema de exportación';

  @override
  String get exportPresetsHint => 'Preajustes';

  @override
  String get exportPresetSaveTitle => 'Guardar preajuste de exportación';

  @override
  String get exportPresetNameLabel => 'Nombre del preajuste';

  @override
  String get exportPresetSave => 'Guardar preajuste';

  @override
  String get exportPresetSaveTooltip =>
      'Guardar la configuración actual como preajuste';

  @override
  String get exportPresetDeleteTooltip => 'Eliminar el preajuste seleccionado';

  @override
  String get exportPresetSaveFailed =>
      'No se pudo guardar el preajuste de exportación.';

  @override
  String get exportShowInFolder => 'Mostrar en la carpeta';

  @override
  String get exportShare => 'Compartir';

  @override
  String exportMoveOriginalsToTrash(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Mover $count originales a la papelera',
      one: 'Mover original a la papelera',
    );
    return '$_temp0';
  }

  @override
  String exportOriginalsMovedToTrash(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Se movieron $count originales a la papelera.',
      one: 'Se movió 1 original a la papelera.',
    );
    return '$_temp0';
  }

  @override
  String get exportChooseDestinationTooltip => 'Elegir destino y exportar';

  @override
  String get exportUnavailableTooltip => 'La exportación no está disponible';

  @override
  String get exportAction => 'Exportar';

  @override
  String get exportPreviewFileUnavailable =>
      'El archivo de vista previa no está disponible.';

  @override
  String get exportRenderingPreview => 'Generando vista previa…';

  @override
  String get exportPreviewUnavailable => 'Vista previa no disponible';

  @override
  String get exportPreviewTitle => 'Vista previa';

  @override
  String get exportFormatTitle => 'Formato';

  @override
  String get exportOutputFormatLabel => 'Formato de salida';

  @override
  String get exportFormatPng => 'PNG';

  @override
  String get exportFormatJpeg => 'JPEG';

  @override
  String get exportFormatWebp => 'WebP';

  @override
  String get exportFormatPdf => 'PDF';

  @override
  String get exportFormatSlicedPng => 'PNG dividido';

  @override
  String exportJpegQuality(int quality) {
    return 'Calidad JPEG: $quality%';
  }

  @override
  String get exportJpegDimensionLimitTitle => 'Demasiado grande para JPEG';

  @override
  String exportJpegDimensionLimitMessage(int width, int height) {
    return 'JPEG admite como máximo 65 535 píxeles por lado, y este proyecto mide $width × $height px. Elige otro formato o reduce la escala de la exportación.';
  }

  @override
  String get exportWebpDescription =>
      'WebP sin pérdida mantiene el texto nítido con archivos más pequeños.';

  @override
  String get exportWebpDimensionLimitTitle => 'Demasiado grande para WebP';

  @override
  String exportWebpDimensionLimitMessage(int width, int height) {
    return 'WebP admite como máximo 16 383 píxeles por lado y este proyecto mide $width × $height px. Elige otro formato o reduce la escala.';
  }

  @override
  String exportWebpScaledTo(int dimension) {
    return 'Dimensión de exportación fijada a $dimension px para cumplir el límite de WebP.';
  }

  @override
  String get exportJpegRecommendSlices => 'Exportar como PNG dividido';

  @override
  String get exportJpegRecommendPdf => 'Exportar como páginas PDF';

  @override
  String get exportJpegRecommendScale => 'Reducir la escala';

  @override
  String exportJpegScaledTo(int dimension) {
    return 'Dimensión de exportación fijada a $dimension px para cumplir el límite de JPEG.';
  }

  @override
  String get exportPdfDescription =>
      'Los resultados largos se exportan como un PDF de varias páginas.';

  @override
  String get exportSlicedPngDescription =>
      'Los resultados largos se dividen en imágenes PNG fáciles de visualizar.';

  @override
  String get exportMaximumDimensionLabel => 'Dimensión máxima de salida';

  @override
  String get exportMaximumDimensionHelper =>
      'Conserva el tamaño original salvo que necesites reducir la escala.';

  @override
  String get exportOriginalDimensions => 'Dimensiones originales';

  @override
  String get exportSliceHeightLabel => 'Altura de cada división';

  @override
  String get exportSliceHeightHelper =>
      'Se usa para la salida PNG dividida y también limita la altura de página del PDF.';

  @override
  String get exportEngineDefault => 'Automático';

  @override
  String exportMemoryBudgetFromSettings(int memory) {
    return '$memory MiB (de Configuración)';
  }

  @override
  String get exportBackgroundTitle => 'Fondo';

  @override
  String get exportWhiteBackgroundDescription =>
      'Relleno de lienzo blanco sólido.';

  @override
  String get exportIncludeBorders => 'Incluir bordes';

  @override
  String get exportFlattenAnnotations => 'Integrar anotaciones';

  @override
  String get exportFlattenAnnotationsDescription =>
      'Renderiza las anotaciones directamente en la imagen exportada.';

  @override
  String get exportPhaseIdle => 'Inactiva';

  @override
  String get exportPhaseQueued => 'En cola';

  @override
  String get exportPhaseRunning => 'Exportando';

  @override
  String get exportPhaseSucceeded => 'Exportación completada';

  @override
  String get exportPhaseFailed => 'Error de exportación';

  @override
  String get exportPhaseCancelled => 'Exportación cancelada';

  @override
  String get exportOperationQueued => 'Preparando la exportación…';

  @override
  String get exportOperationRunning => 'Generando la exportación…';

  @override
  String get exportOperationSucceeded => 'Exportación completada';

  @override
  String get exportOperationFailed => 'Error de exportación';

  @override
  String get exportOperationCancelled => 'Exportación cancelada';

  @override
  String exportEngineErrorWithDetail(String detail) {
    return 'Error de exportación: $detail';
  }

  @override
  String exportDestinationErrorWithDetail(String detail) {
    return 'Error de destino: $detail';
  }

  @override
  String get exportDestinationUnavailable =>
      'Los destinos de exportación no están disponibles en este dispositivo.';

  @override
  String get commonAccept => 'Aceptar';

  @override
  String get commonReject => 'Rechazar';

  @override
  String get commonUndo => 'Deshacer';

  @override
  String get commonReset => 'Restablecer';

  @override
  String get seamEditorTitle => 'Editor de uniones';

  @override
  String get seamEditorUnavailable => 'Editor de uniones no disponible';

  @override
  String get seamEditorNoJoins => 'No se encontraron uniones';

  @override
  String get seamEditorOperationFailed => 'La operación de unión falló';

  @override
  String get seamEditorPreviewFileUnavailable =>
      'Archivo de vista previa no disponible.';

  @override
  String get seamEditorJoinControls => 'Controles de unión';

  @override
  String get seamEditorJoinDropdownLabel => 'Unión';

  @override
  String get seamEditorAnalyzeToCreateJoins =>
      'Analiza un proyecto para crear uniones.';

  @override
  String seamEditorJoinDropdownItem(int number, String status) {
    return 'Unión $number ($status)';
  }

  @override
  String seamEditorConfidenceEnabled(String confidence) {
    return 'Confianza $confidence% (activada)';
  }

  @override
  String seamEditorConfidenceDisabled(String confidence) {
    return 'Confianza $confidence% (desactivada)';
  }

  @override
  String seamEditorPairCropLabel(int width, int height, int x, int y) {
    return 'Recorte del par $width×$height, origen ($x, $y)';
  }

  @override
  String get seamEditorReRunAlignment => 'Re-ejecutar alineación';

  @override
  String get seamEditorSeamPath => 'Trazado de unión';

  @override
  String get seamEditorSeamLoading => 'Cargando geometría de unión…';

  @override
  String get seamEditorSeamDrawGuide =>
      'Dibuja en cualquier punto de la superposición. La unión se extiende automáticamente a ambos bordes horizontales.';

  @override
  String get seamEditorSeamPathDisabled =>
      'Esta superposición es más ancha que el recorte de vista previa; la edición del trazado no está disponible para esta unión.';

  @override
  String get seamEditorStopEditingSeam => 'Dejar de editar unión';

  @override
  String get seamEditorEditSeamPath => 'Editar trazado de unión';

  @override
  String get seamEditorResetToAutomatic => 'Restablecer a automático';

  @override
  String get seamEditorPixelNudge => 'Ajuste por píxeles';

  @override
  String get seamEditorNudgeHint =>
      'Usa las flechas para ajustar 1 px o Mayús + flechas para 10 px.';

  @override
  String seamEditorOffsetLabel(String x, String y) {
    return 'Desplazamiento: $x, $y px';
  }

  @override
  String get seamEditorFloatingControls => 'Controles flotantes';

  @override
  String get seamEditorReconstructionMode => 'Modo de reconstrucción';

  @override
  String get seamEditorReconstructionRemoveRepeated =>
      'Eliminar controles repetidos';

  @override
  String get seamEditorReconstructionKeepOne => 'Conservar un representante';

  @override
  String get seamEditorReconstructionPreserve => 'Conservar todo';

  @override
  String get seamEditorReconstructionManual => 'Máscaras manuales';

  @override
  String get seamEditorPaintMaskType => 'Tipo de máscara al pintar';

  @override
  String get seamEditorMaskTypeKeep => 'Conservar';

  @override
  String get seamEditorMaskTypeIgnore => 'Ignorar';

  @override
  String get seamEditorMaskTypeFloating => 'Control flotante';

  @override
  String get seamEditorStopPainting => 'Dejar de pintar';

  @override
  String get seamEditorPaintMaskButton => 'Pintar máscara conservar / ignorar';

  @override
  String seamEditorMasksLabel(int count) {
    return 'Máscaras ($count)';
  }

  @override
  String get seamEditorUndoMaskTooltip => 'Deshacer cambio de máscara (Ctrl+Z)';

  @override
  String get seamEditorClearAll => 'Limpiar todo';

  @override
  String get seamEditorMaskListFloating => 'Flotante';

  @override
  String seamEditorMaskPosition(
    String type,
    int x,
    int y,
    int width,
    int height,
  ) {
    return '$type ($x, $y) $width×$height';
  }

  @override
  String get seamEditorDeleteMask => 'Eliminar esta máscara';

  @override
  String seamEditorNudgeBy(String label, int amount) {
    String _temp0 = intl.Intl.pluralLogic(
      amount,
      locale: localeName,
      other: '$amount píxeles',
      one: '1 píxel',
    );
    return '$label $_temp0';
  }

  @override
  String get seamEditorNudgeUp => 'Subir';

  @override
  String get seamEditorNudgeDown => 'Bajar';

  @override
  String get seamEditorNudgeLeft => 'Izquierda';

  @override
  String get seamEditorNudgeRight => 'Derecha';

  @override
  String get seamEditorNoticePreviewUpdated =>
      'Vista previa de unión actualizada.';

  @override
  String get seamEditorNoticeJoinAccepted => 'Unión aceptada.';

  @override
  String get seamEditorNoticeJoinRejected => 'Unión rechazada.';

  @override
  String get seamEditorNoticeFloatingModeSaved =>
      'Modo de controles flotantes guardado.';

  @override
  String get seamEditorNoticeAlignmentRerun =>
      'Alineación re-ejecutada para esta unión.';

  @override
  String get seamEditorNoticeSeamReset =>
      'Unión restablecida a la alineación automática.';

  @override
  String get seamEditorNoticeMaskDeleted => 'Máscara eliminada.';

  @override
  String get seamEditorNoticeAllMasksCleared =>
      'Todas las máscaras eliminadas.';

  @override
  String get seamEditorErrorMissingEdges =>
      'Esta vista previa no incluye ambos bordes de superposición.';

  @override
  String get seamEditorResetSeamTitle => '¿Restablecer la unión?';

  @override
  String get seamEditorResetSeamMessage =>
      'Esto descartará todas las ediciones manuales y restaurará el trazado y la alineación automáticos para esta unión.';

  @override
  String get seamEditorEnableRejectedTitle => '¿Activar unión rechazada?';

  @override
  String get seamEditorEnableRejectedMessage =>
      'La alineación automática rechazó este par. Activarla es una anulación manual y puede producir una unión desalineada.';

  @override
  String get seamEditorEnableRejectedButton => 'Activar unión rechazada';

  @override
  String get seamEditorJoinStatusAccepted => 'Aceptada';

  @override
  String get seamEditorJoinStatusReview => 'Revisar';

  @override
  String get seamEditorJoinStatusRejectedOverlap => 'Rechazada: superposición';

  @override
  String get seamEditorJoinStatusRejectedAmbiguous => 'Rechazada: ambigua';

  @override
  String get seamEditorJoinStatusRejectedUnrelated =>
      'Rechazada: no relacionada';

  @override
  String get seamEditorJoinStatusRejectedGeometry => 'Rechazada: geometría';

  @override
  String get annotationEditorTitle => 'Editor de anotaciones';

  @override
  String get annotationUndo => 'Deshacer';

  @override
  String get annotationUndoShortcut => 'Deshacer (Ctrl+Z)';

  @override
  String get annotationRedo => 'Rehacer';

  @override
  String get annotationRedoShortcut => 'Rehacer (Ctrl+Mayús+Z)';

  @override
  String get annotationSave => 'Guardar anotaciones';

  @override
  String get annotationSaveShortcut => 'Guardar anotaciones (Ctrl+S)';

  @override
  String get annotationDelete => 'Eliminar anotación seleccionada';

  @override
  String get annotationZoomResetTooltip => 'Restablecer zoom';

  @override
  String get annotationSaveSuccess => 'Anotaciones guardadas en el proyecto.';

  @override
  String get annotationSaveFailed => 'No se pudieron guardar las anotaciones.';

  @override
  String get annotationImageOverlayUnavailable =>
      'Las superposiciones de imagen no están disponibles en este dispositivo.';

  @override
  String get annotationImageOverlayCopyFailed =>
      'No se pudo copiar la superposición de imagen al proyecto.';

  @override
  String get annotationImageOverlayAddFailed =>
      'La imagen seleccionada no se pudo añadir a este proyecto.';

  @override
  String get annotationCanvasCreateFirst => 'Crea un proyecto antes de anotar';

  @override
  String get annotationCanvasUnavailable =>
      'Lienzo de anotaciones no disponible';

  @override
  String get annotationCanvasCreateFirstHint =>
      'Crea el proyecto antes de añadir anotaciones.';

  @override
  String get annotationPreviewUnavailable =>
      'Imagen de vista previa no disponible';

  @override
  String get annotationPreviewLoadFailed =>
      'No se pudo cargar la vista previa del proyecto. Las anotaciones siguen siendo editables.';

  @override
  String get annotationPreviewLoadError =>
      'No se pudo cargar la vista previa del proyecto.';

  @override
  String get annotationToolSelect => 'Seleccionar';

  @override
  String get annotationToolText => 'Texto';

  @override
  String get annotationToolLine => 'Línea';

  @override
  String get annotationToolArrow => 'Flecha';

  @override
  String get annotationToolRectangle => 'Rectángulo';

  @override
  String get annotationToolEllipse => 'Elipse';

  @override
  String get annotationToolFreehand => 'Mano alzada';

  @override
  String get annotationToolHighlight => 'Resaltar';

  @override
  String get annotationToolBlur => 'Desenfocar';

  @override
  String get annotationToolPixelate => 'Pixelar';

  @override
  String get annotationToolRedact => 'Tachar';

  @override
  String get annotationToolImageOverlay => 'Imagen';

  @override
  String get annotationToolWatermark => 'Marca de agua';

  @override
  String get annotationToolGenerativeRemoval => 'Eliminar contenido';

  @override
  String annotationToolDisabled(String tool) {
    return '$tool requiere un proyecto cargado';
  }

  @override
  String annotationColorButton(String color) {
    return 'Color de anotación $color';
  }

  @override
  String annotationFillColorLabel(String color) {
    return 'Relleno $color';
  }

  @override
  String get annotationColorRed => 'Rojo';

  @override
  String get annotationColorBlue => 'Azul';

  @override
  String get annotationColorGreen => 'Verde';

  @override
  String get annotationColorOrange => 'Naranja';

  @override
  String get annotationColorBlack => 'Negro';

  @override
  String get annotationColorWhite => 'Blanco';

  @override
  String get annotationPropertiesTitle => 'Propiedades';

  @override
  String annotationPropertiesSelected(String tool) {
    return 'Seleccionado: $tool';
  }

  @override
  String annotationPropertiesTool(String tool) {
    return 'Herramienta: $tool';
  }

  @override
  String get annotationWatermarkTextLabel => 'Texto de marca de agua';

  @override
  String get annotationTextContentLabel => 'Contenido de texto';

  @override
  String get annotationTextHint => 'Escribe las palabras a renderizar';

  @override
  String annotationFontSizeLabel(int size) {
    return 'Tamaño de fuente: $size px';
  }

  @override
  String annotationBlurRadiusLabel(int radius) {
    return 'Radio de desenfoque: $radius px';
  }

  @override
  String annotationBlockSizeLabel(int size) {
    return 'Tamaño de bloque: $size px';
  }

  @override
  String get annotationNoOverlayImage =>
      'No se ha seleccionado imagen de superposición.';

  @override
  String annotationProjectAsset(String path) {
    return 'Recurso de superposición: $path';
  }

  @override
  String get annotationChooseImage => 'Elegir imagen';

  @override
  String get annotationReplaceImage => 'Reemplazar imagen';

  @override
  String get annotationFillShape => 'Rellenar forma';

  @override
  String get annotationFillShapeDescription =>
      'Usa el color de relleno seleccionado.';

  @override
  String annotationStrokeWidthLabel(int width) {
    return 'Grosor del trazo: $width px';
  }

  @override
  String annotationOpacityLabel(int percent) {
    return 'Opacidad: $percent%';
  }

  @override
  String get annotationDragCreateHint =>
      'Arrastra sobre el lienzo para crear. Elige Seleccionar para mover, redimensionar o desplazar y hacer zoom.';

  @override
  String get annotationLoadProjectHint =>
      'Abre un proyecto guardado para editar anotaciones.';

  @override
  String get annotationGeometryHelp =>
      'Las anotaciones se guardan a resolución completa del documento para la exportación.';

  @override
  String get annotationPropertiesToggle => 'Propiedades de anotación';

  @override
  String get discoveryNoConfidentSequences =>
      'No se encontraron secuencias fiables';

  @override
  String get discoveryNoConfidentSequencesMessage =>
      'Estas capturas se dejaron sin agrupar para que las imágenes no relacionadas nunca se combinen automáticamente.';

  @override
  String get discoverySuggestedSequences => 'Secuencias sugeridas';

  @override
  String get discoverySuggestedSequencesHint =>
      'Selecciona una secuencia visualmente ordenada para crear o revisar.';

  @override
  String discoverySequenceCardTitle(int number, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count capturas',
      one: '1 captura',
    );
    return 'Secuencia $number ($_temp0)';
  }

  @override
  String discoveryConfidenceLabel(int value) {
    return '$value% de confianza';
  }

  @override
  String discoveryPositionLabel(int order, String name) {
    return 'Posición $order: $name';
  }

  @override
  String discoveryNeedsManualReview(int count) {
    return 'Necesita revisión manual ($count)';
  }

  @override
  String get discoveryUngroupedDescription =>
      'Estas imágenes eran ambiguas o no estaban relacionadas y se excluyeron de las secuencias automáticas.';

  @override
  String get discoveryReviewManually => 'Revisar manualmente';

  @override
  String get discoveryAutomaticSuggestionTitle =>
      'Secuencia automática sugerida';

  @override
  String get discoveryAutomaticSuggestionMessage =>
      'Esta secuencia alcanza el umbral de confianza. Crea un proyecto para conservar el orden detectado o revísala primero.';

  @override
  String discoverySequenceSemantics(int number, int count, int confidence) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count capturas',
      one: '1 captura',
    );
    return 'Secuencia $number, $_temp0, $confidence por ciento de confianza';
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
      'Los proyectos recientes necesitan atención';

  @override
  String get projectBrowserIndexStatusFailedMessage =>
      'No se pudo restaurar la lista de proyectos recientes.';

  @override
  String get projectBrowserIndexStatusRebuildingTitle =>
      'Reconstruyendo proyectos recientes';

  @override
  String get projectBrowserIndexStatusRebuildingMessage =>
      'Actualizando la lista de proyectos recientes desde las carpetas guardadas. Los archivos del proyecto no se modifican.';

  @override
  String get projectBrowserIndexStatusLoadingTitle =>
      'Cargando proyectos recientes';

  @override
  String get projectBrowserIndexStatusLoadingMessage =>
      'Comprobando proyectos guardados…';

  @override
  String get dropImagesToImport => 'Suelta imágenes para importar';

  @override
  String get advancedToolsImportIntoStitcher => 'Importar en Stitcher';

  @override
  String get advancedToolsImportRecording => 'Importar grabación en Stitcher';

  @override
  String get importVideoStagingUnavailable =>
      'La importación de grabaciones no está disponible en esta plataforma. Instala las herramientas multimedia necesarias o selecciona capturas manualmente.';

  @override
  String get importVideoDirectStagingUnsupported =>
      'La importación directa de grabaciones capturadas no está disponible en esta plataforma. Usa \"Importar grabación de pantalla\" o elige imágenes manualmente.';

  @override
  String get importVideoBackendUnavailable =>
      'La importación de vídeo en escritorio requiere FFmpeg y FFprobe. Instala ambas herramientas o define STITCHER_FFMPEG y STITCHER_FFPROBE.';

  @override
  String get importVideoSourceMissing =>
      'El archivo de grabación de pantalla ya no está disponible.';

  @override
  String get advancedToolsMockupFitCoverTop => 'Cubrir arriba';

  @override
  String get advancedToolsMockupFitCover => 'Cubrir';

  @override
  String get advancedToolsMockupFitContain => 'Contener';

  @override
  String get advancedToolsMockupExport => 'Exportar marco';

  @override
  String get advancedToolsMockupOpenProjectHint =>
      'Abre o crea un proyecto para previsualizar y exportar un marco de dispositivo.';

  @override
  String get advancedToolsMockupRequiresEngine =>
      'El procesamiento de imágenes no está disponible para exportar marcos.';

  @override
  String get advancedToolsMockupDestinationUnavailable =>
      'La selección de destino para exportar archivos no está disponible en este dispositivo.';

  @override
  String advancedToolsMockupExported(int width, int height, String path) {
    return 'Marco exportado ($width × $height) en $path';
  }

  @override
  String get advancedToolsOpenFolder => 'Abrir carpeta';

  @override
  String get advancedToolsConfigure => 'Configurar…';

  @override
  String get advancedToolsClearConfiguration => 'Borrar';

  @override
  String get advancedToolsSave => 'Guardar';

  @override
  String get advancedToolsCloudConfigureHint =>
      'Configura un punto de enlace HTTPS de sincronización y un token de sesión.';

  @override
  String get advancedToolsCloudNeedsProjectHint =>
      'Abre o crea un proyecto para subir o descargar datos sincronizados.';

  @override
  String get advancedToolsCloudEndpointLabel =>
      'URL HTTPS del punto de enlace de sincronización';

  @override
  String get advancedToolsCloudConfigTitle =>
      'Configurar sincronización en la nube';

  @override
  String get advancedToolsCloudConfigDescription =>
      'Introduce la URL del servidor de sincronización y un token de portador de sesión.';

  @override
  String get advancedToolsPluginsConfigureHint =>
      'Configura una URL HTTPS de catálogo de complementos y un token de sesión.';

  @override
  String get advancedToolsPluginsEndpointLabel =>
      'URL HTTPS del catálogo de complementos';

  @override
  String get advancedToolsPluginsConfigTitle =>
      'Configurar catálogo de complementos';

  @override
  String get advancedToolsPluginsConfigDescription =>
      'Introduce la URL del catálogo de complementos y un token de portador de sesión.';

  @override
  String advancedToolsConfiguredEndpoint(String endpoint) {
    return 'Punto de enlace: $endpoint';
  }

  @override
  String get advancedToolsBearerTokenLabel => 'Token de portador';

  @override
  String get advancedToolsBearerTokenHelper =>
      'Se conserva solo en memoria para esta sesión y nunca se escribe en el disco.';

  @override
  String get advancedToolsConfigInvalidUrl =>
      'Introduce una URL HTTPS válida sin credenciales incrustadas.';

  @override
  String get advancedToolsConfigEmptyToken =>
      'Introduce un token de portador no vacío.';
}
