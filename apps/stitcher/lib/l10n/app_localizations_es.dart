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
  String get importDropHint =>
      'Suelta archivos de imagen PNG o JPEG para importarlos.';

  @override
  String get importDimensionsPending =>
      'Las dimensiones se leen durante el análisis';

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
  String get composerEngineConnecting => 'Conectando con el motor de imágenes…';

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
  String get exportShowInFolder => 'Mostrar en la carpeta';

  @override
  String get exportShare => 'Compartir';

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
}
