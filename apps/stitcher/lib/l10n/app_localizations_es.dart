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
  String get newProject => 'Nuevo proyecto';

  @override
  String get recentScreenshotsTitle => 'Capturas recientes';

  @override
  String get refreshRecentScreenshots => 'Actualizar capturas recientes';

  @override
  String get scanningRecentScreenshots => 'Buscando capturas recientes';

  @override
  String get noRecentScreenshots => 'No se encontraron capturas recientes';

  @override
  String discoverySkippedTitle(int count) {
    return 'No se pudo leer $count captura';
  }

  @override
  String discoverySkippedDetail(String name, String reason) {
    return 'Se omitió “$name”: $reason';
  }

  @override
  String discoverySkippedSemantics(int count) {
    return 'No se pudieron leer $count capturas';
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
      'La correlación de fase y la detección de movimiento local encuentran la mejor superposición.';

  @override
  String get onboardingExportTitle => 'Editar y exportar';

  @override
  String get onboardingExportSlicedDescription =>
      'Ajusta las uniones, añade anotaciones y exporta a PNG, JPEG, PDF o imágenes divididas.';

  @override
  String get onboardingExportDescription =>
      'Ajusta las uniones, añade anotaciones y exporta a los formatos compatibles con esta plataforma.';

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
  String get projectBrowserSettingsTooltip => 'Configuración';

  @override
  String get projectBrowserCreateFirstTitle => 'Crea tu primera unión';

  @override
  String get projectBrowserIconLabel => 'Unión de capturas';

  @override
  String get projectBrowserCreateFirstDescription =>
      'Importa capturas, revisa su orden y deja que el motor Rust compartido las alinee.';

  @override
  String get projectBrowserEngineUnavailableTitle =>
      'Motor de imágenes no disponible';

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
  String projectBrowserOpenProjectLabel(Object name) {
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
    return '$_temp0 · $opened';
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
  String get settingsSavedTitle => 'Guardado en este dispositivo';

  @override
  String get settingsSessionOnlyTitle =>
      'La configuración solo dura esta sesión';

  @override
  String get settingsSavedMessage =>
      'Drift almacena las preferencias de la aplicación, los proyectos recientes y las carpetas vigiladas. Los datos editables del proyecto permanecen en project.json.';

  @override
  String get settingsSessionOnlyMessage =>
      'El almacenamiento persistente no está disponible en esta plataforma. Los valores se restablecen al cerrar la aplicación.';

  @override
  String get settingsPersistenceProblemTitle =>
      'Problema al guardar la configuración';

  @override
  String get settingsProblemTitle => 'Problema de configuración';

  @override
  String get settingsStorageSection => 'Almacenamiento';

  @override
  String get settingsCopySourcesTitle => 'Copiar fuentes al proyecto';

  @override
  String get settingsCopySourcesRequired =>
      'Es obligatorio en esta plataforma para que el motor Rust reciba archivos locales portátiles.';

  @override
  String get settingsCopySourcesOptional =>
      'Es más seguro y portátil. Puedes desactivarlo después para usar los archivos de escritorio donde están.';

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
      'El acceso se solicita mediante el selector de carpetas del sistema.';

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
      'Busca capturas recientes al iniciar o volver a primer plano.';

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
  String get settingsVersion => 'Versión 0.1.0, compilación base';

  @override
  String get tools => 'Herramientas';

  @override
  String get advancedToolsTitle => 'Captura y herramientas';

  @override
  String get advancedToolsDescription =>
      'Usa servicios de plataforma acotados sin enviar píxeles de resolución completa a Flutter.';

  @override
  String get advancedToolsCaptureTitle => 'Captura de pantalla en directo';

  @override
  String get advancedToolsCaptureMessage =>
      'Crea una grabación acotada mediante el permiso de la plataforma.';

  @override
  String get advancedToolsStartCapture => 'Iniciar captura';

  @override
  String get advancedToolsStopCapture => 'Detener y conservar la grabación';

  @override
  String advancedToolsCaptureSaved(Object name) {
    return 'Grabación guardada: $name';
  }

  @override
  String get advancedToolsWebTitle => 'Captura de página web';

  @override
  String get advancedToolsWebMessage =>
      'Captura una página HTTPS en una ventana del navegador acotada.';

  @override
  String get advancedToolsWebUrlLabel => 'URL HTTPS';

  @override
  String get advancedToolsCapturePage => 'Capturar página';

  @override
  String get advancedToolsOcrTitle => 'OCR';

  @override
  String get advancedToolsOcrMessage =>
      'Lee texto y cuadros de palabras de una imagen seleccionada.';

  @override
  String get advancedToolsRunOcr => 'Elegir una imagen y leer el texto';

  @override
  String get advancedToolsOcrResult => 'Texto reconocido';

  @override
  String get advancedToolsCopyText => 'Copiar texto';

  @override
  String get advancedToolsCopied => 'Texto OCR copiado';

  @override
  String get advancedToolsMockupsTitle => 'Marcos de dispositivos';

  @override
  String get advancedToolsMockupsMessage =>
      'Coloca contenido acotado dentro de marcos de dispositivos incluidos.';

  @override
  String advancedToolsMockupBounds(Object height, Object width) {
    return 'Área de pantalla: $width × $height';
  }

  @override
  String get advancedToolsCloudTitle => 'Sincronización en la nube';

  @override
  String get advancedToolsPush => 'Subir';

  @override
  String get advancedToolsPull => 'Descargar';

  @override
  String get advancedToolsPluginsTitle => 'Catálogo de complementos';

  @override
  String advancedToolsPluginsAvailable(int count) {
    return '$count disponibles';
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
    return 'Este complemento declara estos permisos: $permissions. El artefacto se guarda en un directorio de versión aislado y Stitcher no lo ejecutará automáticamente.';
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
  String advancedToolsUnavailable(Object name) {
    return '$name no está disponible o no está configurado en esta plataforma.';
  }

  @override
  String advancedToolsOperationFailed(Object name, Object reason) {
    return '$name: $reason';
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
      'Puedes reordenar la selección antes de pedir al motor de imágenes que cree un proyecto.';

  @override
  String get importUntitledProject => 'Unión sin título';

  @override
  String get importProjectNameLabel => 'Nombre del proyecto';

  @override
  String get importProjectNameHelper =>
      'Se guarda en project.json después de conectar el puente Rust.';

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
  String get importPickerHint => 'PNG o JPEG mediante el selector del sistema';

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
  String get importRequiresRustBridge => 'Requiere el puente Rust';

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
      'La importación de imágenes no está disponible en esta plataforma.';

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
      'Copia una imagen PNG o JPEG e inténtalo de nuevo.';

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
      'Suelta archivos de imagen PNG o JPEG para importarlos.';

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
    return 'Se detectaron $count recorridos. Se añadió el más largo ($frames fotogramas); los cambios de dirección permanecen separados para no unir imágenes no relacionadas.';
  }

  @override
  String importVideoKeyframesAdded(int count) {
    return 'Se añadieron $count fotogramas que se pueden unir de la grabación.';
  }

  @override
  String importAssetMeta(String dimensions, String size) {
    return '$dimensions · $size MB';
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
      'El motor de imágenes no está disponible para agrupar capturas.';

  @override
  String get discoveryGroupingCancelled =>
      'Se canceló la agrupación de capturas.';

  @override
  String get discoveryGroupingIncomplete =>
      'La agrupación de capturas recientes no devolvió ningún resultado.';

  @override
  String discoveryEngineErrorWithDetail(String detail) {
    return 'El motor de imágenes informó: $detail';
  }

  @override
  String get discoveryRetry => 'Reintentar';

  @override
  String get discoveryRefresh => 'Actualizar';

  @override
  String get discoveryPullToRefresh =>
      'Desliza para actualizar o usa Nuevo proyecto para elegir imágenes manualmente.';

  @override
  String get discoveryCreateProject => 'Crear proyecto';

  @override
  String get discoveryReview => 'Revisar';

  @override
  String discoveryScreenshotLabel(int number, String name) {
    return 'Captura $number: $name';
  }

  @override
  String get homePlatformActionFailed =>
      'No se pudo completar la acción de la plataforma.';

  @override
  String sharedImagesPartial(int rejected, int overflow) {
    return 'No se pudieron importar algunas imágenes compartidas ($rejected rechazadas, $overflow superaron el límite nativo).';
  }

  @override
  String sharedImagesRejectedOnly(int count) {
    return 'No se pudieron importar algunas imágenes compartidas ($count rechazadas).';
  }

  @override
  String sharedImagesOverflowOnly(int count) {
    return 'No se pudieron importar algunas imágenes compartidas ($count superaron el límite nativo).';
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
    final intl.NumberFormat valueNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String valueString = valueNumberFormat.format(value);

    return '$valueString píxeles';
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
    return 'El motor de imágenes informó: $detail';
  }

  @override
  String composerPlatformActionFailedWithDetail(String detail) {
    return 'El servicio de la plataforma informó: $detail';
  }

  @override
  String get composerFileMenu => 'Archivo';

  @override
  String get composerSaveAsMenu => 'Guardar como…';

  @override
  String get composerExportMenu => 'Exportar…';

  @override
  String get composerCloseProjectMenu => 'Cerrar proyecto';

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
      'Toca para revisar y reordenar el proyecto guardado.';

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
  String get composerCollapsePreviewTooltip => 'Contraer vista previa';

  @override
  String get composerExpandPreviewTooltip => 'Ampliar vista previa';

  @override
  String composerZoom(int value) {
    return 'Zoom $value%';
  }

  @override
  String get composerCreateForPreview =>
      'Crea esta selección revisada para generar una vista previa limitada.';

  @override
  String get composerPreviewUnavailableTitle => 'Vista previa no disponible';

  @override
  String get composerRenderingPreviewSemantics =>
      'Generando vista previa limitada';

  @override
  String get composerPreviewRenderFailed =>
      'No se pudo generar la vista previa limitada.';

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
  String get composerEngineStatusTitle => 'Estado del motor';

  @override
  String get composerEngineReady => 'Motor de imágenes listo.';

  @override
  String get composerEngineUnavailable =>
      'El motor de imágenes no está disponible.';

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
  String get composerCropBoundsShortcut => 'Límites de recorte';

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
      'No se pudo cargar la vista previa limitada.';

  @override
  String get exportCreateProjectBeforeExporting =>
      'Crea un proyecto antes de exportar';

  @override
  String get exportReviewedSelectionNotProject =>
      'Una selección revisada no es un proyecto editable. Conecta el puente Rust y crea primero el proyecto.';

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
  String get exportRenderingPreview => 'Generando vista previa limitada…';

  @override
  String get exportBoundedPreviewUnavailable =>
      'Vista previa limitada no disponible';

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
      'Los resultados largos se dividirán en imágenes PNG fáciles de visualizar.';

  @override
  String get exportMaximumDimensionLabel => 'Dimensión máxima de salida';

  @override
  String get exportMaximumDimensionHelper =>
      'Conserva el tamaño original salvo que necesites limitar la exportación.';

  @override
  String get exportOriginalDimensions => 'Dimensiones originales';

  @override
  String get exportSliceHeightLabel => 'Altura de cada división';

  @override
  String get exportSliceHeightHelper =>
      'Se usa para la salida PNG dividida y también limita la altura de página del PDF.';

  @override
  String get exportEngineDefault => 'Valor predeterminado del motor';

  @override
  String exportMemoryBudgetFromSettings(int memory) {
    return '$memory MiB (de Configuración)';
  }

  @override
  String get exportBackgroundTitle => 'Fondo';

  @override
  String get exportWhiteBackgroundDescription =>
      'Blanco (valor predeterminado del motor; el puente no permite cambiarlo).';

  @override
  String get exportIncludeBorders => 'Incluir bordes';

  @override
  String get exportFlattenAnnotations => 'Integrar anotaciones';

  @override
  String get exportFlattenAnnotationsDescription =>
      'Renderiza las anotaciones en los píxeles de salida.';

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
    return 'El motor de imágenes informó: $detail';
  }

  @override
  String exportDestinationErrorWithDetail(String detail) {
    return 'El destino de exportación informó: $detail';
  }

  @override
  String get exportDestinationUnavailable =>
      'Los destinos de exportación no están disponibles en este dispositivo; elige imágenes o un destino compatible.';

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
  String seamEditorJoinDropdownItem(Object number, Object status) {
    return 'Unión $number · $status';
  }

  @override
  String seamEditorConfidenceEnabled(String confidence) {
    return 'Confianza $confidence% · activada';
  }

  @override
  String seamEditorConfidenceDisabled(String confidence) {
    return 'Confianza $confidence% · desactivada';
  }

  @override
  String seamEditorPairCropLabel(int width, int height, int x, int y) {
    return 'Recorte del par $width×$height · origen ($x, $y)';
  }

  @override
  String get seamEditorReRunAlignment => 'Re-ejecutar alineación';

  @override
  String get seamEditorSeamPath => 'Trazado de unión';

  @override
  String get seamEditorSeamLoading => 'Cargando geometría de unión local…';

  @override
  String get seamEditorSeamDrawGuide =>
      'Dibuja desde cualquier punto de la superposición. El editor extiende la polilínea exactamente hasta ambos bordes horizontales.';

  @override
  String get seamEditorSeamPathDisabled =>
      'Esta superposición es más ancha que la vista previa limitada; la edición del trazado está desactivada para este recorte.';

  @override
  String get seamEditorStopEditingSeam => 'Dejar de editar unión';

  @override
  String get seamEditorEditSeamPath => 'Editar trazado de unión';

  @override
  String get seamEditorResetToAutomatic => 'Restablecer a automático';

  @override
  String get seamEditorPixelNudge => 'Ajuste por píxeles';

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
    return '$type ($x,$y) ${width}x$height';
  }

  @override
  String get seamEditorDeleteMask => 'Eliminar esta máscara';

  @override
  String seamEditorNudgeBy(String label, int amount) {
    return '$label de $amount';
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
      'Vista previa del par seleccionado actualizada.';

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
      'El motor rechazó esta alineación. Activarla es una anulación manual y puede producir una unión incorrecta.';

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
  String get annotationRedo => 'Rehacer';

  @override
  String get annotationSave => 'Guardar anotaciones';

  @override
  String get annotationSaveSuccess => 'Anotaciones guardadas en el proyecto.';

  @override
  String get annotationSaveFailed => 'No se pudieron guardar las anotaciones.';

  @override
  String get annotationImageOverlayUnavailable =>
      'Las superposiciones de imagen no están disponibles en esta plataforma.';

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
      'Revisa y crea el proyecto antes de editar la geometría de anotación limitada.';

  @override
  String get annotationPreviewUnavailable =>
      'Imagen de vista previa no disponible';

  @override
  String get annotationPreviewLoadFailed =>
      'No se pudo cargar la vista previa del proyecto. La geometría de anotación sigue siendo editable.';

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
    return 'Recurso del proyecto: $path';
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
      'Arrastra sobre la vista previa limitada para crear. Selecciona una anotación para arrastrarla o tira de su esquina para redimensionar.';

  @override
  String get annotationLoadProjectHint =>
      'Carga un proyecto creado para editar la geometría de anotación.';

  @override
  String get annotationGeometryHelp =>
      'La geometría se almacena en píxeles del documento y Rust la renderiza de forma autoritativa.';

  @override
  String get annotationPropertiesToggle => 'Propiedades de anotación';

  @override
  String get annotationImageUnsupportedFormat =>
      'Las superposiciones admiten recursos PNG, JPEG y WebP. AVIF requiere un decodificador disponible.';

  @override
  String get annotationImageNoLongerAvailable =>
      'La imagen seleccionada ya no está disponible.';

  @override
  String get annotationProjectDirectoryUnavailable =>
      'El directorio del proyecto no está disponible.';

  @override
  String get annotationAssetDirectoryEscapes =>
      'El directorio de recursos de anotación se sale del proyecto.';

  @override
  String get annotationCopiedAssetEscapes =>
      'El recurso de anotación copiado se sale del proyecto.';

  @override
  String get discoveryNoConfidentSequences =>
      'No se encontraron secuencias fiables';

  @override
  String get discoveryNoConfidentSequencesMessage =>
      'Rust dejó estas capturas sin agrupar para que las imágenes no relacionadas nunca se combinen automáticamente.';

  @override
  String get discoverySuggestedSequences => 'Secuencias sugeridas';

  @override
  String get discoverySuggestedSequencesHint =>
      'Selecciona una secuencia visualmente ordenada para crear o revisar.';

  @override
  String discoverySequenceCardTitle(int number, int count) {
    return 'Secuencia $number · $count capturas';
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
    return 'Necesita revisión manual · $count';
  }

  @override
  String get discoveryUngroupedDescription =>
      'Estas imágenes eran ambiguas o no estaban relacionadas. Se excluyen de todos los proyectos automáticos.';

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
    return 'Secuencia $number, $count capturas, $confidence por ciento de confianza';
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
      'No se pudo restaurar el índice de proyectos recientes.';

  @override
  String get projectBrowserIndexStatusRebuildingTitle =>
      'Reconstruyendo proyectos recientes';

  @override
  String get projectBrowserIndexStatusRebuildingMessage =>
      'El índice auxiliar se está recreando desde las carpetas de proyecto portátiles. Los datos del proyecto no se modifican.';

  @override
  String get projectBrowserIndexStatusLoadingTitle =>
      'Cargando proyectos recientes';

  @override
  String get projectBrowserIndexStatusLoadingMessage =>
      'Comprobando el índice de la aplicación antes de restaurar los proyectos.';

  @override
  String get dropImagesToImport => 'Suelta imágenes para importar';

  @override
  String get advancedToolsImportIntoStitcher => 'Importar en Stitcher';

  @override
  String get advancedToolsImportRecording => 'Importar grabación en Stitcher';

  @override
  String get importVideoStagingUnavailable =>
      'La preparación de grabaciones no está disponible en esta plataforma. Instala las herramientas multimedia o selecciona capturas manualmente.';

  @override
  String get importVideoDirectStagingUnsupported =>
      'La importación directa de grabaciones capturadas no está disponible en esta plataforma. Usa \"Importar grabación de pantalla\" o elige imágenes manualmente.';

  @override
  String get importVideoBackendUnavailable =>
      'La importación de vídeo en escritorio requiere FFmpeg y FFprobe. Instala ambas herramientas o configura STITCHER_FFMPEG y STITCHER_FFPROBE.';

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
      'Abre o crea un proyecto para exportar un marco de dispositivo.';

  @override
  String get advancedToolsMockupRequiresEngine =>
      'Conecta el motor de imágenes Rust para exportar un marco de dispositivo.';

  @override
  String get advancedToolsMockupDestinationUnavailable =>
      'La selección de destino para exportar archivos no está disponible en esta plataforma.';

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
      'Introduce la URL JSON del catálogo de complementos y un token de portador de sesión.';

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
