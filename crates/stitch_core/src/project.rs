use crate::types::*;
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::Write;
use std::path::{Component, Path, PathBuf};
use tracing::{info, warn};
use uuid::Uuid;

#[cfg(unix)]
use std::fs::File;

const PROJECT_FILE: &str = "project.json";
const RECOVERY_FILE: &str = "project.json.recovery";
const THUMBNAIL_MAX_DIMENSION: u32 = 512;
const MAX_ANNOTATION_COORDINATE: f64 = 1_000_000_000.0;
const MAX_ANNOTATION_ROTATION: f64 = 360_000.0;
const MAX_ANNOTATION_EFFECT_SIZE: f64 = 4_096.0;
const MAX_ANNOTATION_TEXT_BYTES: usize = 64 * 1024;
const MAX_PROJECT_DOCUMENT_BYTES: usize = 16 * 1024 * 1024;
const MAX_PROJECT_SOURCES: usize = 4_096;
const MAX_PROJECT_STITCHES: usize = 8_192;
const MAX_PROJECT_ANNOTATIONS: usize = 4_096;
const MAX_PROJECT_POINTS: usize = 1_000_000;
const MAX_PROJECT_MASKS_PER_STITCH: usize = 1_024;
const MAX_PROJECT_PATH_BYTES: usize = 4_096;
const MAX_PROJECT_METADATA_BYTES: usize = 1_024;
const MAX_PROJECT_DIMENSION: u64 = 100_000;

/// Creates a project from validated image sources and persists it in a single
/// commit.
///
/// Every source is ingested first (managed copies are written when
/// `copy_sources_into_project` is set, otherwise each source keeps its
/// canonical absolute path); the project document is then saved exactly once.
/// Managed copies remain the safe default and are mandatory for Android
/// callers at the bridge layer.
pub fn create_project(
    sources: &[IngestSource],
    project_dir: &Path,
    copy_sources_into_project: bool,
    composition_mode: CompositionMode,
) -> Result<ProjectDocument, StitchError> {
    let parent = project_dir
        .parent()
        .ok_or_else(|| StitchError::InvalidProject("project directory has no parent".into()))?;
    fs::create_dir_all(parent)?;
    if fs::symlink_metadata(project_dir).is_ok() {
        return Err(StitchError::InvalidProject(
            "project directory already exists".into(),
        ));
    }

    let staging_dir = loop {
        let candidate = parent.join(format!(".project-create-{}", Uuid::new_v4()));
        match fs::symlink_metadata(&candidate) {
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => break candidate,
            Ok(_) => continue,
            Err(error) => return Err(error.into()),
        }
    };
    let result = create_project_in_directory(
        sources,
        &staging_dir,
        copy_sources_into_project,
        composition_mode,
    );
    let document = match result {
        Ok(document) => document,
        Err(error) => {
            let _ = fs::remove_dir_all(&staging_dir);
            return Err(error);
        }
    };
    if let Err(error) = fs::rename(&staging_dir, project_dir) {
        let _ = fs::remove_dir_all(&staging_dir);
        return Err(error.into());
    }
    Ok(document)
}

fn create_project_in_directory(
    sources: &[IngestSource],
    project_dir: &Path,
    copy_sources_into_project: bool,
    composition_mode: CompositionMode,
) -> Result<ProjectDocument, StitchError> {
    ensure_project_layout(project_dir)?;

    let mut doc = ProjectDocument::empty();
    doc.composition_mode = composition_mode;
    for source in sources {
        doc.sources.push(ingest_single(
            source,
            project_dir,
            copy_sources_into_project,
        )?);
    }

    doc.rebuild_source_placements();
    save_project(&doc, project_dir)?;

    info!(
        "Created project with {} sources at {:?}",
        doc.sources.len(),
        project_dir
    );
    Ok(doc)
}

/// Append validated image sources to an existing project and persist it.
///
/// Existing sources, stitches, annotations, and export settings are retained;
/// only the new source records and the derived placement snapshot are added.
/// Source bytes are copied into the managed project when requested, otherwise
/// each source keeps its canonical absolute path. The project document is
/// saved atomically only after every source has decoded and its thumbnail has
/// been materialized.
pub fn append_sources(
    document: &mut ProjectDocument,
    sources: &[IngestSource],
    project_dir: &Path,
    copy_sources_into_project: bool,
) -> Result<(), StitchError> {
    if sources.is_empty() {
        return Err(StitchError::InvalidProject("no sources to append".into()));
    }
    let original_document = document.clone();
    let managed_before = managed_files(project_dir);
    let project_path = project_dir.join(PROJECT_FILE);
    let recovery_path = project_dir.join(RECOVERY_FILE);
    let original_project = fs::read(&project_path).ok();
    let original_recovery = fs::read(&recovery_path).ok();
    ensure_project_layout(project_dir)?;

    let mut appended = Vec::with_capacity(sources.len());
    for source in sources {
        let asset = match ingest_single(source, project_dir, copy_sources_into_project) {
            Ok(asset) => asset,
            Err(error) => {
                return Err(rollback_append(
                    document,
                    original_document.clone(),
                    project_dir,
                    &managed_before,
                    original_project.as_deref(),
                    original_recovery.as_deref(),
                    error,
                ));
            }
        };
        appended.push(asset);
    }

    document.sources.extend(appended);
    document.rebuild_source_placements();
    if let Err(error) = save_project(document, project_dir) {
        return Err(rollback_append(
            document,
            original_document,
            project_dir,
            &managed_before,
            original_project.as_deref(),
            original_recovery.as_deref(),
            error,
        ));
    }
    Ok(())
}

fn managed_files(project_dir: &Path) -> HashSet<PathBuf> {
    let mut files = HashSet::new();
    for relative in ["sources", "thumbnails"] {
        let Ok(entries) = fs::read_dir(project_dir.join(relative)) else {
            continue;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            if path.is_file() {
                files.insert(path);
            }
        }
    }
    files
}

/// Restores the pre-append document, managed files, and project files after a
/// failed append. The `primary` error is preserved as the returned error;
/// rollback failures are folded into it instead of being discarded silently.
fn rollback_append(
    document: &mut ProjectDocument,
    original_document: ProjectDocument,
    project_dir: &Path,
    managed_before: &HashSet<PathBuf>,
    original_project: Option<&[u8]>,
    original_recovery: Option<&[u8]>,
    primary: StitchError,
) -> StitchError {
    *document = original_document;
    let mut rollback_failures = Vec::new();
    for path in managed_files(project_dir).difference(managed_before) {
        if let Err(error) = fs::remove_file(path) {
            rollback_failures.push(format!("remove {}: {error}", path.display()));
        }
    }
    for (path, data) in [
        (project_dir.join(PROJECT_FILE), original_project),
        (project_dir.join(RECOVERY_FILE), original_recovery),
    ] {
        if let Err(error) = restore_file(&path, data) {
            rollback_failures.push(format!("restore {}: {error}", path.display()));
        }
    }
    if rollback_failures.is_empty() {
        primary
    } else {
        StitchError::InvalidProject(format!(
            "{primary}; rollback also failed: {}",
            rollback_failures.join("; ")
        ))
    }
}

fn restore_file(path: &Path, data: Option<&[u8]>) -> Result<(), StitchError> {
    match data {
        Some(data) => atomic_write(path, data),
        None => match fs::remove_file(path) {
            Ok(()) => Ok(()),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(error) => Err(error.into()),
        },
    }
}

pub fn load_project(project_dir: &Path) -> Result<ProjectDocument, StitchError> {
    let project_path = project_dir.join(PROJECT_FILE);
    match read_document(&project_path) {
        Err(StitchError::Io(error)) if error.kind() == std::io::ErrorKind::NotFound => Err(
            StitchError::ProjectFileMissing(project_path.display().to_string()),
        ),
        result => result,
    }
}

/// Delete a project directory that is an immediate child of the managed
/// projects root. The directory is first renamed within that root, making the
/// removal atomic from the perspective of project enumeration. If recursive
/// removal fails, the rename is rolled back; if that rollback also fails, the
/// error names the orphaned staging directory for the bridge to quarantine.
pub fn delete_project(project_dir: &Path, managed_projects_root: &Path) -> Result<(), StitchError> {
    let managed_root = managed_projects_root.canonicalize()?;
    if !managed_root.is_dir() {
        return Err(StitchError::InvalidProject(
            "managed projects root is not a directory".into(),
        ));
    }

    let parent = project_dir
        .parent()
        .filter(|path| !path.as_os_str().is_empty())
        .ok_or_else(|| {
            StitchError::InvalidProject("project directory has no managed parent".into())
        })?
        .canonicalize()?;
    if parent != managed_root {
        return Err(StitchError::InvalidProject(
            "project directory is outside the managed projects root".into(),
        ));
    }
    let name = project_dir.file_name().ok_or_else(|| {
        StitchError::InvalidProject("project directory has no managed name".into())
    })?;
    let candidate = managed_root.join(name);
    let metadata = match fs::symlink_metadata(&candidate) {
        Ok(metadata) => metadata,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error.into()),
    };
    if metadata.file_type().is_symlink() {
        return Err(StitchError::InvalidProject(
            "project directory must not be a symbolic link".into(),
        ));
    }
    if !metadata.is_dir() {
        return Err(StitchError::InvalidProject(
            "project path is not a directory".into(),
        ));
    }
    let canonical_candidate = candidate.canonicalize()?;
    if canonical_candidate.parent() != Some(managed_root.as_path()) {
        return Err(StitchError::InvalidProject(
            "project directory is outside the managed projects root".into(),
        ));
    }

    let staging = loop {
        let path = managed_root.join(format!(".project-delete-{}", Uuid::new_v4()));
        match fs::symlink_metadata(&path) {
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => break path,
            Ok(_) => continue,
            Err(error) => return Err(error.into()),
        }
    };
    fs::rename(&canonical_candidate, &staging)?;

    match fs::remove_dir_all(&staging) {
        Ok(()) => {
            sync_directory(&managed_root)?;
            Ok(())
        }
        Err(primary) => match fs::rename(&staging, &canonical_candidate) {
            Ok(()) => Err(primary.into()),
            Err(rollback) => Err(StitchError::InvalidProject(format!(
                "project deletion failed; orphaned staging directory {}; rollback failed: {}",
                staging.display(),
                rollback
            ))),
        },
    }
}

pub fn save_project(doc: &ProjectDocument, project_dir: &Path) -> Result<(), StitchError> {
    // Placements are a portable snapshot for Dart and other readers. Rebuild a
    // clone so callers cannot accidentally persist stale geometry after an
    // alignment, manual seam, reorder, or composition-mode change.
    let mut normalized = doc.clone();
    normalize_annotation_opacity(&mut normalized);
    normalized.rebuild_source_placements();
    validate_project(&normalized)?;
    let project_json = serde_json::to_vec_pretty(&normalized)
        .map_err(|e| StitchError::Serialization(e.to_string()))?;
    let final_path = project_dir.join(PROJECT_FILE);
    let recovery_path = project_dir.join(RECOVERY_FILE);

    let existing_primary = valid_document_bytes_if_present(&final_path)?;
    let existing_recovery = valid_document_bytes_if_present(&recovery_path)?;
    let recovery_bytes = existing_primary
        .or(existing_recovery)
        .unwrap_or_else(|| project_json.clone());

    fs::create_dir_all(project_dir)?;
    atomic_write(&recovery_path, &recovery_bytes)?;
    atomic_write(&final_path, &project_json)?;
    Ok(())
}

/// Solid redactions are a safety boundary, not a user-adjustable alpha value.
/// Normalize them while loading and saving so every document consumer sees the
/// same opaque representation, including documents written by older builds.
pub fn normalize_annotation_opacity(doc: &mut ProjectDocument) {
    for annotation in &mut doc.annotations {
        if matches!(annotation.annotation_type, AnnotationType::SolidRedaction) {
            annotation.style.opacity = 1.0;
        }
    }
}

pub fn validate_project(doc: &ProjectDocument) -> Result<(), StitchError> {
    if doc.version != PROJECT_SCHEMA_VERSION {
        return Err(schema_incompatible_error(&doc.version));
    }
    if doc.engine_version.trim().is_empty() {
        return Err(StitchError::InvalidProject(
            "project engine version is empty".into(),
        ));
    }
    if doc.sources.is_empty() {
        return Err(StitchError::InvalidProject("no sources".into()));
    }
    if doc.sources.len() > MAX_PROJECT_SOURCES {
        return Err(StitchError::InvalidProject(
            "project contains too many sources".into(),
        ));
    }
    if doc.stitches.len() > MAX_PROJECT_STITCHES {
        return Err(StitchError::InvalidProject(
            "project contains too many stitches".into(),
        ));
    }
    if doc.annotations.len() > MAX_PROJECT_ANNOTATIONS {
        return Err(StitchError::InvalidProject(
            "project contains too many annotations".into(),
        ));
    }

    let mut sources_by_id = HashMap::with_capacity(doc.sources.len());
    for source in &doc.sources {
        if sources_by_id.insert(source.id, source).is_some() {
            return Err(StitchError::InvalidProject(format!(
                "duplicate source id: {}",
                source.id
            )));
        }
        if source.width == 0
            || source.height == 0
            || u64::from(source.width) > MAX_PROJECT_DIMENSION
            || u64::from(source.height) > MAX_PROJECT_DIMENSION
        {
            return Err(StitchError::InvalidProject(format!(
                "source dimensions are invalid or too large: {}",
                source.id
            )));
        }
        if !is_valid_source_path(&source.local_path) {
            return Err(StitchError::InvalidProject(format!(
                "source has invalid local path: {}",
                source.local_path
            )));
        }
        if source.local_path.len() > MAX_PROJECT_PATH_BYTES
            || source
                .original_reference
                .as_ref()
                .is_some_and(|path| path.len() > MAX_PROJECT_PATH_BYTES)
            || source.mime_type.len() > MAX_PROJECT_METADATA_BYTES
            || source.source_platform.len() > MAX_PROJECT_METADATA_BYTES
        {
            return Err(StitchError::InvalidProject(format!(
                "source metadata is too large: {}",
                source.id
            )));
        }
        if !is_sha256_hash(&source.content_hash) {
            return Err(StitchError::InvalidProject(format!(
                "source has invalid content hash: {}",
                source.id
            )));
        }
        if !(1..=8).contains(&source.orientation) {
            return Err(StitchError::InvalidProject(format!(
                "source has invalid orientation: {}",
                source.id
            )));
        }
        if source.mime_type.trim().is_empty() || source.source_platform.trim().is_empty() {
            return Err(StitchError::InvalidProject(format!(
                "source metadata is incomplete: {}",
                source.id
            )));
        }
    }

    if doc.source_placements.len() != doc.sources.len() {
        return Err(StitchError::InvalidProject(
            "source placement count must match source count".into(),
        ));
    }

    let mut placed_ids = HashSet::with_capacity(doc.source_placements.len());
    for placement in &doc.source_placements {
        if !placed_ids.insert(placement.source_id) {
            return Err(StitchError::InvalidProject(format!(
                "duplicate source placement: {}",
                placement.source_id
            )));
        }
        let source = sources_by_id.get(&placement.source_id).ok_or_else(|| {
            StitchError::InvalidProject(format!(
                "placement references unknown source: {}",
                placement.source_id
            ))
        })?;
        placement
            .x
            .checked_add(i64::from(source.width))
            .and_then(|_| placement.y.checked_add(i64::from(source.height)))
            .ok_or_else(|| {
                StitchError::InvalidProject(format!(
                    "source placement overflows canvas coordinates: {}",
                    placement.source_id
                ))
            })?;
    }

    if doc.source_placements != doc.resolved_source_placements() {
        return Err(StitchError::InvalidProject(
            "source placements are stale or inconsistent with project geometry".into(),
        ));
    }
    let mut min_x = 0_i64;
    let mut min_y = 0_i64;
    let mut max_x = 0_i64;
    let mut max_y = 0_i64;
    for placement in &doc.source_placements {
        let source = sources_by_id
            .get(&placement.source_id)
            .ok_or_else(|| StitchError::InvalidProject("placement source is missing".into()))?;
        min_x = min_x.min(placement.x);
        min_y = min_y.min(placement.y);
        max_x = max_x.max(
            placement
                .x
                .checked_add(i64::from(source.width))
                .ok_or_else(|| {
                    StitchError::InvalidProject("placement exceeds canvas coordinates".into())
                })?,
        );
        max_y = max_y.max(
            placement
                .y
                .checked_add(i64::from(source.height))
                .ok_or_else(|| {
                    StitchError::InvalidProject("placement exceeds canvas coordinates".into())
                })?,
        );
    }
    let canvas_width = u64::try_from(max_x.saturating_sub(min_x)).unwrap_or(u64::MAX);
    let canvas_height = u64::try_from(max_y.saturating_sub(min_y)).unwrap_or(u64::MAX);
    if canvas_width > MAX_PROJECT_DIMENSION || canvas_height > MAX_PROJECT_DIMENSION {
        return Err(StitchError::InvalidProject(
            "project canvas dimensions are too large".into(),
        ));
    }

    let consecutive_pairs: HashSet<(Uuid, Uuid)> = doc
        .sources
        .windows(2)
        .map(|pair| (pair[0].id, pair[1].id))
        .collect();
    let mut stitch_ids = HashSet::with_capacity(doc.stitches.len());
    let mut enabled_transitions = HashSet::with_capacity(doc.stitches.len());
    let mut enabled_outgoing = HashSet::with_capacity(doc.stitches.len());
    let mut enabled_incoming = HashSet::with_capacity(doc.stitches.len());
    for stitch in &doc.stitches {
        if !stitch_ids.insert(stitch.id) {
            return Err(StitchError::InvalidProject(format!(
                "duplicate stitch id: {}",
                stitch.id
            )));
        }
        let Some(&above_source) = sources_by_id.get(&stitch.above_source_id) else {
            return Err(StitchError::InvalidProject(format!(
                "stitch references unknown source: {}",
                stitch.above_source_id
            )));
        };
        let Some(&below_source) = sources_by_id.get(&stitch.below_source_id) else {
            return Err(StitchError::InvalidProject(format!(
                "stitch references unknown source: {}",
                stitch.below_source_id
            )));
        };
        if stitch.above_source_id == stitch.below_source_id {
            return Err(StitchError::InvalidProject(format!(
                "stitch references the same source twice: {}",
                stitch.id
            )));
        }
        if stitch.enabled && stitch.alignment.status.is_rejected() && !stitch.manual_override {
            return Err(StitchError::InvalidProject(format!(
                "enabled stitch has rejected alignment without explicit manual override: {}",
                stitch.id
            )));
        }
        if stitch.enabled
            && !enabled_transitions.insert((stitch.above_source_id, stitch.below_source_id))
        {
            return Err(StitchError::InvalidProject(format!(
                "duplicate enabled source transition: {} -> {}",
                stitch.above_source_id, stitch.below_source_id
            )));
        }
        if stitch.enabled {
            if !consecutive_pairs.contains(&(stitch.above_source_id, stitch.below_source_id)) {
                return Err(StitchError::InvalidProject(format!(
                    "enabled stitch does not connect consecutive sources: {}",
                    stitch.id
                )));
            }
            if !enabled_outgoing.insert(stitch.above_source_id) {
                return Err(StitchError::InvalidProject(format!(
                    "source has multiple enabled outgoing stitches: {}",
                    stitch.above_source_id
                )));
            }
            if !enabled_incoming.insert(stitch.below_source_id) {
                return Err(StitchError::InvalidProject(format!(
                    "source has multiple enabled incoming stitches: {}",
                    stitch.below_source_id
                )));
            }
        }
        let maximum_overlap = above_source.height.min(below_source.height);
        if stitch.alignment.overlap_height > maximum_overlap {
            return Err(StitchError::InvalidProject(format!(
                "stitch overlap exceeds its source dimensions: {}",
                stitch.id
            )));
        }
        let effective_offset_x = stitch
            .alignment
            .offset_x
            .saturating_add(stitch.manual_offset_adjustment.0);
        let effective_offset_y = stitch
            .alignment
            .offset_y
            .saturating_add(stitch.manual_offset_adjustment.1);
        let effective_overlap = above_source_overlap(
            above_source.width,
            above_source.height,
            below_source.width,
            below_source.height,
            effective_offset_x,
            effective_offset_y,
        );
        if stitch.enabled && effective_overlap.is_none() {
            return Err(StitchError::InvalidProject(format!(
                "enabled stitch has no effective source overlap: {}",
                stitch.id
            )));
        }
        if stitch
            .seam_path
            .iter()
            .any(|(x, y)| !x.is_finite() || !y.is_finite())
        {
            return Err(StitchError::InvalidProject(format!(
                "stitch has a non-finite seam path: {}",
                stitch.id
            )));
        }
        if !stitch.seam_path.is_empty()
            && validate_manual_seam_path(&stitch.seam_path, effective_overlap).is_err()
        {
            return Err(StitchError::InvalidProject(format!(
                "stitch seam path is outside its above-source-local overlap: {}",
                stitch.id
            )));
        }
        if stitch.floating_masks.len() > MAX_PROJECT_MASKS_PER_STITCH {
            return Err(StitchError::InvalidProject(format!(
                "stitch contains too many floating masks: {}",
                stitch.id
            )));
        }
        if stitch.floating_masks.iter().any(|mask| {
            mask.width == 0
                || mask.height == 0
                || mask.x.checked_add(mask.width).is_none()
                || mask.y.checked_add(mask.height).is_none()
                || mask.x.saturating_add(mask.width) > above_source.width
                || mask.y.saturating_add(mask.height) > above_source.height
        }) {
            return Err(StitchError::InvalidProject(format!(
                "stitch has an invalid floating mask: {}",
                stitch.id
            )));
        }
        for (name, value) in [
            ("confidence", stitch.alignment.confidence),
            ("ambiguity", stitch.alignment.ambiguity),
            ("content coverage", stitch.alignment.content_coverage),
            (
                "fixed overlay coverage",
                stitch.alignment.fixed_overlay_coverage,
            ),
        ] {
            if !value.is_finite() || !(0.0..=1.0).contains(&value) {
                return Err(StitchError::InvalidProject(format!(
                    "stitch has invalid {name}: {}",
                    stitch.id
                )));
            }
        }
    }

    let mut annotation_ids = HashSet::with_capacity(doc.annotations.len());
    for annotation in &doc.annotations {
        if !annotation_ids.insert(annotation.id) {
            return Err(StitchError::InvalidProject(format!(
                "duplicate annotation id: {}",
                annotation.id
            )));
        }
        validate_annotation(annotation)?;
    }
    let point_count = doc
        .stitches
        .iter()
        .map(|stitch| stitch.seam_path.len())
        .chain(
            doc.annotations
                .iter()
                .map(|annotation| annotation.geometry.points.as_ref().map_or(0, Vec::len)),
        )
        .try_fold(0usize, usize::checked_add)
        .ok_or_else(|| StitchError::InvalidProject("project geometry is too large".into()))?;
    if point_count > MAX_PROJECT_POINTS {
        return Err(StitchError::InvalidProject(
            "project contains too many geometry points".into(),
        ));
    }

    if let Some(crop) = doc.crop {
        let right = crop.x.checked_add(crop.width);
        let bottom = crop.y.checked_add(crop.height);
        if crop.width == 0
            || crop.height == 0
            || right.is_none()
            || bottom.is_none()
            || right.is_some_and(|right| right > doc.total_canvas_width())
            || bottom.is_some_and(|bottom| bottom > doc.total_canvas_height())
        {
            return Err(StitchError::InvalidProject(
                "crop is empty, overflowing, or outside the canvas".into(),
            ));
        }
    }
    if doc.export_settings.max_dimension == Some(0) || doc.export_settings.slice_height == Some(0) {
        return Err(StitchError::InvalidProject(
            "export dimensions must be greater than zero".into(),
        ));
    }
    if let ExportFormat::Jpeg(quality) = doc.export_settings.format {
        if !(1..=100).contains(&quality) {
            return Err(StitchError::InvalidProject(
                "export quality must be between 1 and 100".into(),
            ));
        }
    }

    Ok(())
}

fn validate_annotation(annotation: &Annotation) -> Result<(), StitchError> {
    let geometry = &annotation.geometry;
    if !geometry.x.is_finite()
        || !geometry.y.is_finite()
        || !geometry.width.is_finite()
        || !geometry.height.is_finite()
        || !geometry.rotation.is_finite()
        || geometry.width <= 0.0
        || geometry.height <= 0.0
        || geometry.x.abs() > MAX_ANNOTATION_COORDINATE
        || geometry.y.abs() > MAX_ANNOTATION_COORDINATE
        || geometry.width > MAX_ANNOTATION_COORDINATE
        || geometry.height > MAX_ANNOTATION_COORDINATE
        || geometry.rotation.abs() > MAX_ANNOTATION_ROTATION
    {
        return Err(StitchError::InvalidProject(
            "annotation geometry is invalid".into(),
        ));
    }

    if geometry.points.as_ref().is_some_and(|points| {
        points.iter().any(|&(x, y)| {
            !x.is_finite()
                || !y.is_finite()
                || x.abs() > MAX_ANNOTATION_COORDINATE
                || y.abs() > MAX_ANNOTATION_COORDINATE
        })
    }) {
        return Err(StitchError::InvalidProject(
            "annotation geometry points are invalid".into(),
        ));
    }

    let style = &annotation.style;
    if !is_annotation_color(&style.color)
        || style
            .fill_color
            .as_deref()
            .is_some_and(|color| !is_annotation_color(color))
        || style.fill_color.is_some()
            && !matches!(
                annotation.annotation_type,
                AnnotationType::Rectangle
                    | AnnotationType::Ellipse
                    | AnnotationType::Highlight
                    | AnnotationType::SolidRedaction
            )
        || !style.stroke_width.is_finite()
        || !(0.0..=MAX_ANNOTATION_EFFECT_SIZE).contains(&style.stroke_width)
        || !style.opacity.is_finite()
        || !(0.0..=1.0).contains(&style.opacity)
        || matches!(annotation.annotation_type, AnnotationType::SolidRedaction)
            && (style.opacity - 1.0).abs() > f64::EPSILON
        || style.font_size.is_some_and(|size| {
            !size.is_finite() || !(0.0..=MAX_ANNOTATION_EFFECT_SIZE).contains(&size) || size <= 0.0
        })
        || style.font_size.is_some()
            && !matches!(
                annotation.annotation_type,
                AnnotationType::Text | AnnotationType::Watermark
            )
        || !style.blur_radius.is_finite()
        || !(0.0..=MAX_ANNOTATION_EFFECT_SIZE).contains(&style.blur_radius)
        || !style.pixelate_block_size.is_finite()
        || !(0.0..=MAX_ANNOTATION_EFFECT_SIZE).contains(&style.pixelate_block_size)
    {
        return Err(StitchError::InvalidProject(
            "annotation style is invalid".into(),
        ));
    }

    let points = geometry.points.as_deref();
    let text = annotation.text.as_deref();
    let path_types = matches!(
        annotation.annotation_type,
        AnnotationType::Line | AnnotationType::Arrow | AnnotationType::FreehandPath
    );
    if let Some(points) = points {
        let required_points = match annotation.annotation_type {
            AnnotationType::Line | AnnotationType::Arrow => 2,
            AnnotationType::FreehandPath => 2,
            _ => 0,
        };
        if required_points == 0 || points.len() < required_points {
            return Err(StitchError::InvalidProject(
                "annotation point payload is invalid for its type".into(),
            ));
        }
        if matches!(
            annotation.annotation_type,
            AnnotationType::Line | AnnotationType::Arrow
        ) && points.len() != 2
        {
            return Err(StitchError::InvalidProject(
                "annotation point payload is invalid for its type".into(),
            ));
        }
        let right = geometry.x + geometry.width;
        let bottom = geometry.y + geometry.height;
        if points
            .iter()
            .any(|&(x, y)| x < geometry.x || x > right || y < geometry.y || y > bottom)
        {
            return Err(StitchError::InvalidProject(
                "annotation points fall outside their geometry".into(),
            ));
        }
    } else if path_types {
        return Err(StitchError::InvalidProject(
            "annotation point payload is required for its type".into(),
        ));
    }
    if !path_types && points.is_some() {
        return Err(StitchError::InvalidProject(
            "annotation point payload is invalid for its type".into(),
        ));
    }

    if text.is_some_and(|value| value.is_empty() || value.len() > MAX_ANNOTATION_TEXT_BYTES) {
        return Err(StitchError::InvalidProject(
            "annotation text is invalid".into(),
        ));
    }

    match annotation.annotation_type {
        AnnotationType::Text => {
            if text.is_none() || text.is_some_and(|value| value.trim().is_empty()) {
                return Err(StitchError::InvalidProject(
                    "text annotation requires non-empty text".into(),
                ));
            }
            if style.font_size.is_none() {
                return Err(StitchError::InvalidProject(
                    "text annotation requires a font size".into(),
                ));
            }
        }
        AnnotationType::Watermark => {
            let Some(text) = text.filter(|value| !value.trim().is_empty()) else {
                return Err(StitchError::InvalidProject(
                    "watermark annotation requires non-empty text".into(),
                ));
            };
            if let Some(asset) = text.strip_prefix("image:") {
                if !is_safe_annotation_asset_path(asset) {
                    return Err(StitchError::InvalidProject(
                        "watermark image path is invalid".into(),
                    ));
                }
            } else if style.font_size.is_none() {
                return Err(StitchError::InvalidProject(
                    "watermark annotation requires a font size".into(),
                ));
            }
        }
        AnnotationType::ImageOverlay => {
            let Some(asset) = text.and_then(|value| value.strip_prefix("image:").or(Some(value)))
            else {
                return Err(StitchError::InvalidProject(
                    "image overlay requires an asset path".into(),
                ));
            };
            if !is_safe_annotation_asset_path(asset) {
                return Err(StitchError::InvalidProject(
                    "image overlay asset path is invalid".into(),
                ));
            }
        }
        AnnotationType::BlurRegion if style.blur_radius <= 0.0 => {
            return Err(StitchError::InvalidProject(
                "blur annotation requires a positive radius".into(),
            ));
        }
        AnnotationType::PixelateRegion if style.pixelate_block_size <= 0.0 => {
            return Err(StitchError::InvalidProject(
                "pixelate annotation requires a positive block size".into(),
            ));
        }
        _ => {
            if text.is_some() {
                return Err(StitchError::InvalidProject(
                    "annotation text is invalid for its type".into(),
                ));
            }
        }
    }
    Ok(())
}

fn is_annotation_color(value: &str) -> bool {
    let value = value.strip_prefix('#').unwrap_or(value);
    (value.len() == 6 || value.len() == 8) && value.bytes().all(|byte| byte.is_ascii_hexdigit())
}

fn is_safe_annotation_asset_path(value: &str) -> bool {
    if value.trim().is_empty() || value.starts_with('/') || value.starts_with('\\') {
        return false;
    }
    let normalized = value.replace('\\', "/");
    if normalized.contains(':') {
        return false;
    }
    let path = Path::new(&normalized);
    !path.is_absolute()
        && path
            .components()
            .all(|component| matches!(component, Component::Normal(_)))
}

pub fn recover_project(project_dir: &Path) -> Result<ProjectDocument, StitchError> {
    let project_path = project_dir.join(PROJECT_FILE);
    let recovery_path = project_dir.join(RECOVERY_FILE);

    match read_document(&project_path) {
        Ok(doc) => return Ok(doc),
        Err(primary_error) if is_recoverable_primary_document_error(&primary_error) => {
            warn!(
                error = %primary_error,
                "Primary project file missing or invalid, attempting recovery"
            );
        }
        Err(primary_error) => return Err(primary_error),
    }

    let doc = match read_document(&recovery_path) {
        Ok(recovery) => recovery,
        Err(error @ StitchError::ProjectSchemaIncompatible { .. }) => return Err(error),
        Err(recovery_error) => {
            return Err(StitchError::InvalidProject(format!(
                "no valid project file or recovery file found: {recovery_error}"
            )));
        }
    };
    save_project(&doc, project_dir)?;
    Ok(doc)
}

#[cfg(test)]
fn read_valid_document(path: &Path) -> Result<ProjectDocument, StitchError> {
    let data = fs::read(path)?;
    read_document_bytes(&data)
}

fn read_document(path: &Path) -> Result<ProjectDocument, StitchError> {
    let data = fs::read(path)?;
    read_document_bytes(&data)
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct ProjectDocumentHeader {
    version: String,
}

/// Parses a project document, accepting exactly the current schema version.
/// Any other version — older, newer, or differently shaped — is incompatible
/// and is never migrated; the caller's files are left untouched.
fn read_document_bytes(data: &[u8]) -> Result<ProjectDocument, StitchError> {
    if data.len() > MAX_PROJECT_DOCUMENT_BYTES {
        return Err(StitchError::InvalidProject(
            "project document exceeds the supported size limit".into(),
        ));
    }
    let header: ProjectDocumentHeader =
        serde_json::from_slice(data).map_err(|e| StitchError::Serialization(e.to_string()))?;
    if header.version != PROJECT_SCHEMA_VERSION {
        return Err(schema_incompatible_error(&header.version));
    }

    let mut doc: ProjectDocument =
        serde_json::from_slice(data).map_err(|e| StitchError::Serialization(e.to_string()))?;
    normalize_annotation_opacity(&mut doc);
    validate_project(&doc)?;
    Ok(doc)
}

fn valid_document_bytes_if_present(path: &Path) -> Result<Option<Vec<u8>>, StitchError> {
    let data = match fs::read(path) {
        Ok(data) => data,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(error.into()),
    };

    match read_document_bytes(&data) {
        Ok(_doc) => Ok(Some(data)),
        Err(error @ StitchError::ProjectSchemaIncompatible { .. }) => Err(error),
        Err(_) => Ok(None),
    }
}

fn is_recoverable_primary_document_error(error: &StitchError) -> bool {
    matches!(
        error,
        StitchError::Serialization(_)
            | StitchError::InvalidProject(_)
            | StitchError::ProjectFileMissing(_)
    ) || matches!(
        error,
        StitchError::Io(error) if error.kind() == std::io::ErrorKind::NotFound
    )
}

fn schema_incompatible_error(found: &str) -> StitchError {
    StitchError::ProjectSchemaIncompatible {
        found: found.to_owned(),
        supported: PROJECT_SCHEMA_VERSION.to_owned(),
    }
}

pub fn atomic_write(path: &Path, data: &[u8]) -> Result<(), StitchError> {
    let parent = path.parent().ok_or_else(|| {
        StitchError::InvalidProject(format!("path has no parent: {}", path.display()))
    })?;
    fs::create_dir_all(parent)?;

    let mut temp = tempfile::Builder::new()
        .prefix(".project-write-")
        .tempfile_in(parent)?;
    temp.as_file_mut().write_all(data)?;
    temp.as_file_mut().flush()?;
    temp.as_file().sync_all()?;
    let temp_path = temp.into_temp_path();
    replace_file(temp_path.as_ref(), path)?;
    sync_directory(parent)?;
    Ok(())
}

#[cfg(not(windows))]
fn replace_file(source: &Path, destination: &Path) -> Result<(), StitchError> {
    // POSIX rename replaces an existing destination atomically when both
    // paths share a filesystem. Temporary files are created in the same
    // directory specifically to guarantee that condition.
    fs::rename(source, destination)?;
    Ok(())
}

#[cfg(windows)]
fn replace_file(source: &Path, destination: &Path) -> Result<(), StitchError> {
    use std::os::windows::ffi::OsStrExt;

    const MOVEFILE_REPLACE_EXISTING: u32 = 0x1;
    const MOVEFILE_WRITE_THROUGH: u32 = 0x8;

    #[link(name = "kernel32")]
    extern "system" {
        #[link_name = "MoveFileExW"]
        fn move_file_ex_w(
            existing_file_name: *const u16,
            new_file_name: *const u16,
            flags: u32,
        ) -> i32;
    }

    let source: Vec<u16> = source
        .as_os_str()
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    let destination: Vec<u16> = destination
        .as_os_str()
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    // SAFETY: both buffers are NUL-terminated and remain alive for the call;
    // flags request a same-volume replacement and durable completion.
    let result = unsafe {
        move_file_ex_w(
            source.as_ptr(),
            destination.as_ptr(),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH,
        )
    };
    if result == 0 {
        Err(StitchError::Io(std::io::Error::last_os_error()))
    } else {
        Ok(())
    }
}

#[cfg(unix)]
fn sync_directory(path: &Path) -> Result<(), StitchError> {
    File::open(path)?.sync_all()?;
    Ok(())
}

#[cfg(not(unix))]
fn sync_directory(_path: &Path) -> Result<(), StitchError> {
    Ok(())
}

/// Encodes `image` as a lossless PNG and installs it at `path` durably:
/// encode into a unique same-directory temporary file, flush, sync, atomic
/// rename, then sync the parent directory. The uuid temp name keeps two
/// concurrent processes from colliding on the same staging path.
fn atomic_write_png(path: &Path, image: &image::DynamicImage) -> Result<(), StitchError> {
    let parent = path.parent().ok_or_else(|| {
        StitchError::InvalidProject(format!("path has no parent: {}", path.display()))
    })?;
    fs::create_dir_all(parent)?;
    let temp_path = parent.join(format!(".asset-write-{}.tmp", Uuid::new_v4()));

    let write_result = (|| -> Result<(), StitchError> {
        let file = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temp_path)?;
        let mut writer = std::io::BufWriter::new(file);
        image
            .write_to(&mut writer, image::ImageFormat::Png)
            .map_err(|error| StitchError::ImageDecode(error.to_string()))?;
        writer.flush()?;
        writer.get_ref().sync_all()?;
        Ok(())
    })();
    if let Err(error) = write_result {
        let _ = fs::remove_file(&temp_path);
        return Err(error);
    }
    replace_file(&temp_path, path)?;
    sync_directory(parent)?;
    Ok(())
}

/// Content hash over normalized RGBA pixels and the image dimensions, so
/// images with identical pixel sequences but different geometry never alias.
fn normalized_content_hash(width: u32, height: u32, rgba: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(width.to_le_bytes());
    hasher.update(height.to_le_bytes());
    hasher.update(rgba);
    format!("{:x}", hasher.finalize())
}

/// A hash-named asset is only reused after re-decoding it and verifying its
/// dimensions and normalized pixel hash; anything else is rewritten through
/// the atomic path by the caller.
fn stored_png_matches(path: &Path, expected_digest: &str) -> bool {
    let Ok(decoded) = stitch_formats::decode_image_with_metadata(path) else {
        return false;
    };
    let rgba = decoded.image.to_rgba8();
    normalized_content_hash(decoded.image.width(), decoded.image.height(), rgba.as_raw())
        == expected_digest
}

fn is_valid_source_path(value: &str) -> bool {
    if value.trim().is_empty() {
        return false;
    }
    !Path::new(value)
        .components()
        .any(|component| matches!(component, Component::ParentDir))
}

fn is_sha256_hash(value: &str) -> bool {
    value.strip_prefix("sha256:").is_some_and(|digest| {
        digest.len() == 64 && digest.bytes().all(|byte| byte.is_ascii_hexdigit())
    })
}

pub fn reorder_sources(doc: &mut ProjectDocument, new_order: &[usize]) -> Result<(), StitchError> {
    if new_order.len() != doc.sources.len() {
        return Err(StitchError::InvalidProject(
            "reorder index count must match source count".into(),
        ));
    }
    let max_idx = doc.sources.len();
    if new_order.iter().any(|&i| i >= max_idx) {
        return Err(StitchError::InvalidProject(
            "reorder index out of range".into(),
        ));
    }
    let mut seen = vec![false; max_idx];
    for &i in new_order {
        if seen[i] {
            return Err(StitchError::InvalidProject(
                "duplicate index in reorder".into(),
            ));
        }
        seen[i] = true;
    }

    let changed = new_order
        .iter()
        .enumerate()
        .any(|(new_index, &old_index)| new_index != old_index);
    let old_sources = std::mem::take(&mut doc.sources);
    doc.sources = new_order.iter().map(|&i| old_sources[i].clone()).collect();

    let id_to_index: HashMap<Uuid, usize> = doc
        .sources
        .iter()
        .enumerate()
        .map(|(i, s)| (s.id, i))
        .collect();
    for stitch in &mut doc.stitches {
        let is_adjacent = id_to_index
            .get(&stitch.above_source_id)
            .zip(id_to_index.get(&stitch.below_source_id))
            .is_some_and(|(above, below)| above.checked_add(1) == Some(*below));
        if !is_adjacent {
            stitch.enabled = false;
        }
    }

    // Seam paths and masks are above-source-local, so reordering an intact
    // pair leaves its user geometry unchanged; only the placement snapshot
    // needs to be rebuilt.
    doc.rebuild_source_placements();

    // Crop coordinates describe the old document ordering. Retaining them can
    // silently crop unrelated content (or become invalid when smart alignment
    // changes the canvas), so an actual reorder intentionally returns to the
    // full canvas. The bridge descriptor exposes this reset immediately.
    if changed {
        doc.crop = None;
    }

    Ok(())
}

fn ensure_project_layout(project_dir: &Path) -> Result<(), StitchError> {
    for relative in ["sources", "thumbnails", "analysis", "previews"] {
        fs::create_dir_all(project_dir.join(relative))?;
    }
    Ok(())
}

fn ingest_single(
    source: &IngestSource,
    project_dir: &Path,
    copy_sources_into_project: bool,
) -> Result<SourceAsset, StitchError> {
    if source.source_path.trim().is_empty() {
        return Err(StitchError::InvalidProject("source path is empty".into()));
    }
    if source.source_platform.trim().is_empty() {
        return Err(StitchError::InvalidProject(
            "source platform is empty".into(),
        ));
    }
    let source_path = PathBuf::from(&source.source_path);
    if !source_path.exists() {
        return Err(StitchError::Io(std::io::Error::new(
            std::io::ErrorKind::NotFound,
            format!("source not found: {:?}", source_path),
        )));
    }

    // Decode the original before hashing so EXIF orientation and metadata are
    // applied exactly once. Content-addressed storage hashes normalized RGBA
    // bytes together with the image dimensions so that images with identical
    // pixel sequences but different geometry (e.g. 1×2 vs 2×1) never alias.
    let decoded = stitch_formats::decode_image_with_metadata(&source_path)
        .map_err(|error| StitchError::ImageDecode(error.to_string()))?;

    let width = decoded.image.width();
    let height = decoded.image.height();
    let normalized_rgba = decoded.image.to_rgba8();
    let digest = normalized_content_hash(width, height, normalized_rgba.as_raw());

    // Managed copies are always stored as lossless PNG so that re-decoding a
    // stored source always produces pixels that match the original hash.
    let content_name = format!("{digest}.png");
    let thumbnail = decoded
        .image
        .thumbnail(THUMBNAIL_MAX_DIMENSION, THUMBNAIL_MAX_DIMENSION);
    let thumbnail_rgba = thumbnail.to_rgba8();
    let thumbnail_digest = normalized_content_hash(
        thumbnail.width(),
        thumbnail.height(),
        thumbnail_rgba.as_raw(),
    );
    let thumbnail_path = source_thumbnail_path_for_hash(project_dir, &digest);
    if !stored_png_matches(&thumbnail_path, &thumbnail_digest) {
        atomic_write_png(&thumbnail_path, &thumbnail)?;
    }
    let local_path = if copy_sources_into_project {
        let destination = project_dir.join("sources").join(&content_name);
        if !stored_png_matches(&destination, &digest) {
            // Store the normalized pixels as lossless PNG so downstream
            // readers always decode pixels that match the content hash.
            atomic_write_png(&destination, &decoded.image)?;
        }
        format!("sources/{content_name}")
    } else {
        let canonical = source_path.canonicalize()?;
        canonical.to_string_lossy().into_owned()
    };

    Ok(SourceAsset {
        id: Uuid::new_v4(),
        content_hash: format!("sha256:{digest}"),
        local_path,
        original_reference: source.original_reference.clone(),
        captured_at_utc: source.captured_at_utc.or(decoded.metadata.captured_at_utc),
        width,
        height,
        orientation: if copy_sources_into_project {
            1
        } else {
            decoded.metadata.orientation
        },
        mime_type: if copy_sources_into_project {
            // The stored representation is always PNG, regardless of the
            // original input format.
            "image/png".into()
        } else {
            decoded.metadata.mime_type
        },
        source_platform: source.source_platform.clone(),
    })
}

/// Return the deterministic thumbnail location for a source content hash.
///
/// Thumbnails are normalized PNGs named from the full content hash, so the
/// path remains stable across imports and source renames.
pub fn source_thumbnail_path_for_hash(project_dir: &Path, content_hash: &str) -> PathBuf {
    let digest = content_hash.strip_prefix("sha256:").unwrap_or(content_hash);
    let stem: String = digest
        .chars()
        .filter(|character| character.is_ascii_hexdigit())
        .collect();
    let stem = if stem.is_empty() { "unknown" } else { &stem };
    project_dir.join("thumbnails").join(format!("{stem}.png"))
}

pub fn source_thumbnail_path(project_dir: &Path, source: &SourceAsset) -> PathBuf {
    source_thumbnail_path_for_hash(project_dir, &source.content_hash)
}

/// Signed, non-truncating source positions.
pub fn compute_source_positions_i64(doc: &ProjectDocument) -> Vec<(Uuid, i64, i64)> {
    doc.resolved_source_placements()
        .into_iter()
        .map(|placement| (placement.source_id, placement.x, placement.y))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    fn make_test_image(path: &Path, w: u32, h: u32, r: u8, g: u8, b: u8) {
        let mut buf = vec![0u8; (w * h * 3) as usize];
        for i in 0..(w * h) as usize {
            buf[i * 3] = r;
            buf[i * 3 + 1] = g;
            buf[i * 3 + 2] = b;
        }
        image::save_buffer(path, &buf, w, h, image::ColorType::Rgb8).unwrap();
    }

    fn source(name: &str, width: u32, height: u32) -> SourceAsset {
        SourceAsset {
            id: Uuid::new_v4(),
            content_hash: format!("sha256:{:064x}", width as u64 * height as u64 + 1),
            local_path: format!("sources/{name}.png"),
            original_reference: None,
            captured_at_utc: None,
            width,
            height,
            orientation: 1,
            mime_type: "image/png".into(),
            source_platform: "test".into(),
        }
    }

    fn ingest(path: &Path) -> IngestSource {
        IngestSource {
            source_path: path.to_string_lossy().into_owned(),
            source_platform: "linux".into(),
            original_reference: None,
            captured_at_utc: None,
        }
    }

    /// Creates a one-source managed project and returns the persisted primary
    /// and recovery bytes.
    fn write_project_with_one_source(dir: &Path) -> (PathBuf, Vec<u8>, Vec<u8>) {
        let image = dir.join("source.png");
        make_test_image(&image, 32, 64, 1, 2, 3);
        let project_dir = dir.join("project");
        create_project(
            &[ingest(&image)],
            &project_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();
        let primary = fs::read(project_dir.join(PROJECT_FILE)).unwrap();
        let recovery = fs::read(project_dir.join(RECOVERY_FILE)).unwrap();
        (project_dir, primary, recovery)
    }

    fn future_schema_version() -> String {
        (PROJECT_SCHEMA_VERSION.parse::<u32>().unwrap() + 1).to_string()
    }

    fn accepted_stitch(above: Uuid, below: Uuid, offset_x: i32, offset_y: i32) -> Stitch {
        Stitch {
            id: Uuid::new_v4(),
            above_source_id: above,
            below_source_id: below,
            alignment: AlignmentResult {
                offset_y,
                offset_x,
                confidence: 0.95,
                ambiguity: 0.01,
                overlap_height: 130,
                content_coverage: 0.8,
                fixed_overlay_coverage: 0.05,
                status: AlignmentStatus::Accepted,
            },
            seam_path: Vec::new(),
            seam_origin: SeamOrigin::Auto,
            floating_masks: Vec::new(),
            manual_offset_adjustment: (0, 0),
            manual_override: false,
            enabled: true,
        }
    }

    #[test]
    fn create_and_load_project_preserves_source_metadata() {
        let dir = tempdir().unwrap();
        let img1 = dir.path().join("test1.png");
        let img2 = dir.path().join("test2.png");
        make_test_image(&img1, 100, 200, 255, 0, 0);
        make_test_image(&img2, 100, 200, 0, 255, 0);

        let proj_dir = dir.path().join("project");
        let doc = create_project(
            &[ingest(&img1), ingest(&img2)],
            &proj_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();
        assert_eq!(doc.sources.len(), 2);
        assert!(proj_dir.join("project.json").exists());
        assert!(proj_dir.join("project.json.recovery").exists());

        let loaded = load_project(&proj_dir).unwrap();
        assert_eq!(loaded.sources.len(), 2);
        assert_eq!(loaded.sources[0].width, 100);
        assert_eq!(loaded.sources[0].height, 200);
        assert_eq!(loaded.sources[0].mime_type, "image/png");
        assert_eq!(loaded.sources[0].orientation, 1);
        assert!(loaded.sources[0].captured_at_utc.is_some());
        assert!(source_thumbnail_path(&proj_dir, &loaded.sources[0]).exists());
    }

    #[test]
    fn ingest_writes_a_bounded_deterministic_thumbnail() {
        let dir = tempdir().unwrap();
        let image_path = dir.path().join("large.png");
        make_test_image(&image_path, 1_200, 800, 80, 120, 200);
        let project_dir = dir.path().join("project");

        let document = create_project(
            &[ingest(&image_path)],
            &project_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();
        let thumbnail_path = source_thumbnail_path(&project_dir, &document.sources[0]);
        let thumbnail = image::open(&thumbnail_path).unwrap();

        assert!(thumbnail.width().max(thumbnail.height()) <= THUMBNAIL_MAX_DIMENSION);
        assert_eq!(
            thumbnail_path.file_name().unwrap().to_string_lossy(),
            format!("{}.png", &document.sources[0].content_hash[7..])
        );
    }

    #[test]
    fn reorder_sources_applies_a_complete_permutation() {
        let dir = tempdir().unwrap();
        let img1 = dir.path().join("a.png");
        let img2 = dir.path().join("b.png");
        let img3 = dir.path().join("c.png");
        make_test_image(&img1, 100, 100, 255, 0, 0);
        make_test_image(&img2, 100, 100, 0, 255, 0);
        make_test_image(&img3, 100, 100, 0, 0, 255);

        let proj_dir = dir.path().join("project");
        let mut doc = create_project(
            &[ingest(&img1), ingest(&img2), ingest(&img3)],
            &proj_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();
        let original = doc.sources.clone();
        reorder_sources(&mut doc, &[2, 0, 1]).unwrap();
        assert_eq!(doc.sources[0].id, original[2].id);
        assert_eq!(doc.sources[1].id, original[0].id);
        assert_eq!(doc.sources[2].id, original[1].id);

        assert!(reorder_sources(&mut doc, &[0, 1]).is_err());
        assert!(reorder_sources(&mut doc, &[0, 1, 3]).is_err());
    }

    #[test]
    fn recover_project_restores_corrupt_primary_from_recovery_copy() {
        let dir = tempdir().unwrap();
        let img = dir.path().join("test.png");
        make_test_image(&img, 100, 100, 255, 0, 0);

        let proj_dir = dir.path().join("project");
        create_project(
            &[ingest(&img)],
            &proj_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();

        fs::write(proj_dir.join("project.json"), "corrupt json").unwrap();
        let recovered = recover_project(&proj_dir).unwrap();
        assert_eq!(recovered.sources.len(), 1);
    }

    #[test]
    fn recover_project_errors_without_mutation_when_primary_and_recovery_are_corrupt() {
        let dir = tempdir().unwrap();
        let (project_dir, _, _) = write_project_with_one_source(dir.path());
        let primary_path = project_dir.join(PROJECT_FILE);
        let recovery_path = project_dir.join(RECOVERY_FILE);
        fs::write(&primary_path, b"corrupt primary").unwrap();
        fs::write(&recovery_path, b"corrupt recovery").unwrap();

        let result = recover_project(&project_dir);

        assert!(matches!(result, Err(StitchError::InvalidProject(_))));
        assert_eq!(fs::read(&primary_path).unwrap(), b"corrupt primary");
        assert_eq!(fs::read(&recovery_path).unwrap(), b"corrupt recovery");
    }

    #[test]
    fn save_project_retains_previous_valid_document_as_recovery() {
        let dir = tempdir().unwrap();
        let image_path = dir.path().join("test.png");
        make_test_image(&image_path, 32, 64, 1, 2, 3);
        let project_dir = dir.path().join("project");
        let mut document = create_project(
            &[ingest(&image_path)],
            &project_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();

        document.export_settings.include_borders = true;
        save_project(&document, &project_dir).unwrap();

        let recovery = read_valid_document(&project_dir.join(RECOVERY_FILE)).unwrap();
        assert!(!recovery.export_settings.include_borders);
    }

    #[test]
    fn save_project_replaces_an_existing_primary_document() {
        let dir = tempdir().unwrap();
        let image_path = dir.path().join("test.png");
        make_test_image(&image_path, 32, 64, 1, 2, 3);
        let project_dir = dir.path().join("project");
        let mut document = create_project(
            &[ingest(&image_path)],
            &project_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();

        document.export_settings.include_borders = true;
        save_project(&document, &project_dir).unwrap();

        let loaded = load_project(&project_dir).unwrap();
        assert!(loaded.export_settings.include_borders);
    }

    #[test]
    fn save_project_rejects_invalid_document_without_replacing_primary() {
        let dir = tempdir().unwrap();
        let image_path = dir.path().join("test.png");
        make_test_image(&image_path, 32, 64, 1, 2, 3);
        let project_dir = dir.path().join("project");
        let document = create_project(
            &[ingest(&image_path)],
            &project_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();
        let original_bytes = fs::read(project_dir.join(PROJECT_FILE)).unwrap();
        let mut invalid_document = document;
        invalid_document.sources.clear();

        let result = save_project(&invalid_document, &project_dir);

        assert!(matches!(result, Err(StitchError::InvalidProject(_))));
        assert_eq!(
            fs::read(project_dir.join(PROJECT_FILE)).unwrap(),
            original_bytes
        );
    }

    #[test]
    fn recover_project_uses_recovery_when_primary_is_structurally_invalid() {
        let dir = tempdir().unwrap();
        let image_path = dir.path().join("test.png");
        make_test_image(&image_path, 32, 64, 1, 2, 3);
        let project_dir = dir.path().join("project");
        let mut invalid_document = create_project(
            &[ingest(&image_path)],
            &project_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();
        invalid_document.sources.clear();
        fs::write(
            project_dir.join(PROJECT_FILE),
            serde_json::to_vec_pretty(&invalid_document).unwrap(),
        )
        .unwrap();

        let recovered = recover_project(&project_dir).unwrap();

        assert_eq!(recovered.sources.len(), 1);
    }

    #[test]
    fn validate_project_rejects_parent_traversal_in_source_path() {
        let dir = tempdir().unwrap();
        let image_path = dir.path().join("test.png");
        make_test_image(&image_path, 32, 64, 1, 2, 3);
        let project_dir = dir.path().join("project");
        let mut document = create_project(
            &[ingest(&image_path)],
            &project_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();
        document.sources[0].local_path = "../outside.png".into();

        let result = validate_project(&document);

        assert!(matches!(result, Err(StitchError::InvalidProject(_))));
    }

    #[test]
    fn create_project_rejects_empty_sources() {
        let dir = tempdir().unwrap();
        let project_dir = dir.path().join("project");

        let result = create_project(&[], &project_dir, true, CompositionMode::SmartVertical);

        assert!(matches!(result, Err(StitchError::InvalidProject(_))));
        assert!(!project_dir.join(PROJECT_FILE).exists());
    }

    #[test]
    fn failed_project_creation_removes_staged_managed_assets() {
        let directory = tempdir().unwrap();
        let valid_path = directory.path().join("valid.png");
        let invalid_path = directory.path().join("invalid.png");
        make_test_image(&valid_path, 32, 64, 1, 2, 3);
        fs::write(&invalid_path, b"not an image").unwrap();
        let project_dir = directory.path().join("project");

        let result = create_project(
            &[ingest(&valid_path), ingest(&invalid_path)],
            &project_dir,
            true,
            CompositionMode::SmartVertical,
        );

        assert!(result.is_err());
        assert!(!project_dir.exists());
        assert_eq!(
            fs::read_dir(directory.path())
                .unwrap()
                .filter_map(Result::ok)
                .filter(|entry| entry
                    .file_name()
                    .to_string_lossy()
                    .starts_with(".project-create-"))
                .count(),
            0
        );
    }

    #[test]
    fn referenced_desktop_project_keeps_canonical_source_without_copying() {
        let directory = tempdir().unwrap();
        let image_path = directory.path().join("referenced.png");
        make_test_image(&image_path, 32, 64, 1, 2, 3);
        let project_dir = directory.path().join("project");

        let document = create_project(
            &[ingest(&image_path)],
            &project_dir,
            false,
            CompositionMode::SmartVertical,
        )
        .unwrap();

        assert_eq!(
            Path::new(&document.sources[0].local_path),
            image_path.canonicalize().unwrap()
        );
        assert_eq!(
            fs::read_dir(project_dir.join("sources")).unwrap().count(),
            0
        );
        assert!(load_project(&project_dir).is_ok());
    }

    #[test]
    fn append_sources_preserves_document_state_and_writes_managed_assets() {
        let directory = tempdir().unwrap();
        let first_path = directory.path().join("first.png");
        let second_path = directory.path().join("second.png");
        make_test_image(&first_path, 32, 64, 1, 2, 3);
        make_test_image(&second_path, 32, 48, 4, 5, 6);
        let project_dir = directory.path().join("project");
        let mut document = create_project(
            &[ingest(&first_path)],
            &project_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();
        document.composition_mode = CompositionMode::Horizontal;
        document.floating_control_mode = FloatingControlMode::Manual;
        let original_id = document.sources[0].id;
        let original_hash = document.sources[0].content_hash.clone();

        append_sources(
            &mut document,
            &[IngestSource {
                source_path: second_path.to_string_lossy().into_owned(),
                source_platform: "linux".into(),
                original_reference: Some("file:///second.png".into()),
                captured_at_utc: None,
            }],
            &project_dir,
            true,
        )
        .unwrap();

        let loaded = load_project(&project_dir).unwrap();
        assert_eq!(loaded.sources.len(), 2);
        assert_eq!(loaded.sources[0].id, original_id);
        assert_eq!(loaded.sources[0].content_hash, original_hash);
        assert_eq!(
            loaded.sources[1].original_reference.as_deref(),
            Some("file:///second.png")
        );
        assert_eq!(loaded.composition_mode, CompositionMode::Horizontal);
        assert_eq!(loaded.floating_control_mode, FloatingControlMode::Manual);
        assert!(loaded.sources[1].local_path.starts_with("sources/"));
        assert!(project_dir
            .join("sources")
            .join(
                loaded.sources[1]
                    .local_path
                    .strip_prefix("sources/")
                    .unwrap()
            )
            .exists());
        assert!(source_thumbnail_path(&project_dir, &loaded.sources[1]).exists());
    }

    #[test]
    fn append_sources_can_keep_canonical_references() {
        let directory = tempdir().unwrap();
        let first_path = directory.path().join("first.png");
        let second_path = directory.path().join("second.png");
        make_test_image(&first_path, 16, 16, 1, 2, 3);
        make_test_image(&second_path, 16, 16, 4, 5, 6);
        let project_dir = directory.path().join("project");
        let mut document = create_project(
            &[ingest(&first_path)],
            &project_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();
        append_sources(
            &mut document,
            &[IngestSource {
                source_path: second_path.to_string_lossy().into_owned(),
                source_platform: "linux".into(),
                original_reference: None,
                captured_at_utc: None,
            }],
            &project_dir,
            false,
        )
        .unwrap();

        assert_eq!(
            Path::new(&document.sources[1].local_path),
            second_path.canonicalize().unwrap()
        );
        assert!(!project_dir
            .join("sources")
            .join(second_path.file_name().unwrap())
            .exists());
        assert!(source_thumbnail_path(&project_dir, &document.sources[1]).exists());
    }

    #[test]
    fn append_sources_rolls_back_artifacts_when_a_later_source_is_invalid() {
        let directory = tempdir().unwrap();
        let first_path = directory.path().join("first.png");
        let second_path = directory.path().join("second.png");
        make_test_image(&first_path, 16, 16, 1, 2, 3);
        make_test_image(&second_path, 16, 16, 4, 5, 6);
        let project_dir = directory.path().join("project");
        let mut document = create_project(
            &[ingest(&first_path)],
            &project_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();
        let document_before = document.clone();
        let project_json_before = fs::read(project_dir.join(PROJECT_FILE)).unwrap();
        let managed_before = managed_files(&project_dir);

        let error = append_sources(
            &mut document,
            &[
                IngestSource {
                    source_path: second_path.to_string_lossy().into_owned(),
                    source_platform: "linux".into(),
                    original_reference: None,
                    captured_at_utc: None,
                },
                IngestSource {
                    source_path: directory
                        .path()
                        .join("missing.png")
                        .to_string_lossy()
                        .into_owned(),
                    source_platform: "linux".into(),
                    original_reference: None,
                    captured_at_utc: None,
                },
            ],
            &project_dir,
            true,
        )
        .unwrap_err();

        assert!(matches!(error, StitchError::Io(_)));
        assert_eq!(document.sources.len(), document_before.sources.len());
        assert_eq!(document.sources[0].id, document_before.sources[0].id);
        assert_eq!(
            fs::read(project_dir.join(PROJECT_FILE)).unwrap(),
            project_json_before
        );
        assert_eq!(managed_files(&project_dir), managed_before);
    }

    #[test]
    fn smart_vertical_positions_use_offsets_once_and_include_negative_bounds() {
        let mut document = ProjectDocument::empty();
        let above = source("above", 100, 180);
        let below = source("below", 100, 180);
        let mut stitch = accepted_stitch(above.id, below.id, -12, 50);
        stitch.manual_offset_adjustment = (-3, -5);
        // A deliberately unrelated overlap value proves it is descriptive,
        // rather than another term in the placement equation.
        stitch.alignment.overlap_height = 130;
        document.sources = vec![above, below];
        document.stitches.push(stitch);

        let placements = document.resolved_source_placements();
        let bounds = document.canvas_bounds();

        assert_eq!((placements[1].x, placements[1].y), (-15, 45));
        assert_eq!((bounds.min_x, bounds.min_y), (-15, 0));
        assert_eq!((bounds.max_x, bounds.max_y), (100, 225));
        assert_eq!((bounds.width, bounds.height), (115, 225));
        assert_eq!(document.total_canvas_width(), 115);
        assert_eq!(document.total_canvas_height(), 225);
    }

    #[test]
    fn plain_composition_modes_ignore_smart_stitches() {
        let mut document = ProjectDocument::empty();
        let first = source("first", 100, 180);
        let second = source("second", 120, 200);
        document
            .stitches
            .push(accepted_stitch(first.id, second.id, -12, 50));
        document.sources = vec![first, second];

        document.composition_mode = CompositionMode::Vertical;
        assert_eq!(
            document.resolved_source_placements()[1],
            SourcePlacement {
                source_id: document.sources[1].id,
                x: 0,
                y: 180,
            }
        );

        document.composition_mode = CompositionMode::Horizontal;
        assert_eq!(
            document.resolved_source_placements()[1],
            SourcePlacement {
                source_id: document.sources[1].id,
                x: 100,
                y: 0,
            }
        );
    }

    #[test]
    fn load_rejects_any_non_current_schema_version_without_mutating_project_files() {
        let future_version = future_schema_version();
        for found in [
            "6",
            "5",
            "4",
            "1",
            "0.1.0",
            "6.1",
            "8",
            future_version.as_str(),
        ] {
            let directory = tempdir().unwrap();
            let (project_dir, _, recovery_bytes) = write_project_with_one_source(directory.path());
            let primary_path = project_dir.join(PROJECT_FILE);
            let recovery_path = project_dir.join(RECOVERY_FILE);
            let mut value: serde_json::Value =
                serde_json::from_slice(&fs::read(&primary_path).unwrap()).unwrap();
            value["version"] = found.into();
            let incompatible_bytes = serde_json::to_vec_pretty(&value).unwrap();
            fs::write(&primary_path, &incompatible_bytes).unwrap();

            let error = load_project(&project_dir).unwrap_err();

            assert!(
                matches!(
                    error,
                    StitchError::ProjectSchemaIncompatible {
                        found: ref reported,
                        ref supported
                    } if reported == found && supported == PROJECT_SCHEMA_VERSION
                ),
                "version {found} must be reported as incompatible"
            );
            assert_eq!(fs::read(&primary_path).unwrap(), incompatible_bytes);
            assert_eq!(fs::read(&recovery_path).unwrap(), recovery_bytes);
        }
    }

    #[test]
    fn load_rejects_a_document_with_a_missing_required_field_without_mutation() {
        let directory = tempdir().unwrap();
        let (project_dir, _, recovery_bytes) = write_project_with_one_source(directory.path());
        let primary_path = project_dir.join(PROJECT_FILE);
        let recovery_path = project_dir.join(RECOVERY_FILE);
        let mut value: serde_json::Value =
            serde_json::from_slice(&fs::read(&primary_path).unwrap()).unwrap();
        value.as_object_mut().unwrap().remove("compositionMode");
        let incomplete_bytes = serde_json::to_vec_pretty(&value).unwrap();
        fs::write(&primary_path, &incomplete_bytes).unwrap();

        let result = load_project(&project_dir);

        assert!(matches!(result, Err(StitchError::Serialization(_))));
        assert_eq!(fs::read(&primary_path).unwrap(), incomplete_bytes);
        assert_eq!(fs::read(&recovery_path).unwrap(), recovery_bytes);
    }

    #[test]
    fn load_rejects_a_document_with_an_unknown_field_without_mutation() {
        let directory = tempdir().unwrap();
        let (project_dir, _, recovery_bytes) = write_project_with_one_source(directory.path());
        let primary_path = project_dir.join(PROJECT_FILE);
        let recovery_path = project_dir.join(RECOVERY_FILE);
        let mut value: serde_json::Value =
            serde_json::from_slice(&fs::read(&primary_path).unwrap()).unwrap();
        value["vendorExtension"] = serde_json::json!(true);
        let unknown_bytes = serde_json::to_vec_pretty(&value).unwrap();
        fs::write(&primary_path, &unknown_bytes).unwrap();

        let result = load_project(&project_dir);

        assert!(matches!(result, Err(StitchError::Serialization(_))));
        assert_eq!(fs::read(&primary_path).unwrap(), unknown_bytes);
        assert_eq!(fs::read(&recovery_path).unwrap(), recovery_bytes);
    }

    #[test]
    fn recover_rejects_an_incompatible_recovery_without_migrating_it() {
        let directory = tempdir().unwrap();
        let (project_dir, _, recovery_bytes) = write_project_with_one_source(directory.path());
        let primary_path = project_dir.join(PROJECT_FILE);
        let recovery_path = project_dir.join(RECOVERY_FILE);
        fs::write(&primary_path, b"corrupt primary").unwrap();
        let mut old_value: serde_json::Value = serde_json::from_slice(&recovery_bytes).unwrap();
        old_value["version"] = "4".into();
        let old_recovery_bytes = serde_json::to_vec_pretty(&old_value).unwrap();
        fs::write(&recovery_path, &old_recovery_bytes).unwrap();

        let error = recover_project(&project_dir).unwrap_err();

        assert!(matches!(
            error,
            StitchError::ProjectSchemaIncompatible { ref found, ref supported }
                if found == "4" && supported == PROJECT_SCHEMA_VERSION
        ));
        assert_eq!(fs::read(&primary_path).unwrap(), b"corrupt primary");
        assert_eq!(fs::read(&recovery_path).unwrap(), old_recovery_bytes);
    }

    #[test]
    fn save_project_rejects_a_document_versioned_outside_the_current_schema() {
        let directory = tempdir().unwrap();
        let (project_dir, primary_bytes, recovery_bytes) =
            write_project_with_one_source(directory.path());
        let mut document = load_project(&project_dir).unwrap();
        document.version = "4".into();

        let error = save_project(&document, &project_dir).unwrap_err();

        assert!(matches!(
            error,
            StitchError::ProjectSchemaIncompatible { ref found, ref supported }
                if found == "4" && supported == PROJECT_SCHEMA_VERSION
        ));
        assert_eq!(
            fs::read(project_dir.join(PROJECT_FILE)).unwrap(),
            primary_bytes
        );
        assert_eq!(
            fs::read(project_dir.join(RECOVERY_FILE)).unwrap(),
            recovery_bytes
        );
    }

    #[test]
    fn recover_rejects_incompatible_future_primary_without_mutating_project_files() {
        let directory = tempdir().unwrap();
        let mut document = ProjectDocument::empty();
        document.sources.push(source("current", 10, 10));
        document.rebuild_source_placements();
        save_project(&document, directory.path()).unwrap();
        let recovery_path = directory.path().join(RECOVERY_FILE);
        let recovery_bytes = fs::read(&recovery_path).unwrap();

        let future_version = future_schema_version();
        let mut future_value = serde_json::to_value(&document).unwrap();
        future_value["version"] = future_version.clone().into();
        future_value["sources"] = serde_json::json!({"futureShape": []});
        let primary_bytes = serde_json::to_vec_pretty(&future_value).unwrap();
        let primary_path = directory.path().join(PROJECT_FILE);
        fs::write(&primary_path, &primary_bytes).unwrap();

        let error = recover_project(directory.path()).unwrap_err();

        assert!(matches!(
            error,
            StitchError::ProjectSchemaIncompatible { found, supported }
                if found == future_version && supported == PROJECT_SCHEMA_VERSION
        ));
        assert_eq!(
            (
                fs::read(primary_path).unwrap(),
                fs::read(recovery_path).unwrap()
            ),
            (primary_bytes, recovery_bytes)
        );
    }

    #[test]
    fn save_rejects_existing_future_primary_without_mutating_project_files() {
        let directory = tempdir().unwrap();
        let mut document = ProjectDocument::empty();
        document.sources.push(source("current", 10, 10));
        document.rebuild_source_placements();
        save_project(&document, directory.path()).unwrap();
        let recovery_path = directory.path().join(RECOVERY_FILE);
        let recovery_bytes = fs::read(&recovery_path).unwrap();

        let mut future_document = document.clone();
        let future_version = future_schema_version();
        future_document.version = future_version.clone();
        let primary_bytes = serde_json::to_vec_pretty(&future_document).unwrap();
        let primary_path = directory.path().join(PROJECT_FILE);
        fs::write(&primary_path, &primary_bytes).unwrap();

        let error = save_project(&document, directory.path()).unwrap_err();

        assert!(matches!(
            error,
            StitchError::ProjectSchemaIncompatible { found, supported }
                if found == future_version && supported == PROJECT_SCHEMA_VERSION
        ));
        assert_eq!(
            (
                fs::read(primary_path).unwrap(),
                fs::read(recovery_path).unwrap()
            ),
            (primary_bytes, recovery_bytes)
        );
    }

    #[test]
    fn save_persists_a_fresh_placement_snapshot_without_mutating_caller() {
        let directory = tempdir().unwrap();
        let mut document = ProjectDocument::empty();
        let above = source("above", 100, 180);
        let below = source("below", 100, 180);
        document
            .stitches
            .push(accepted_stitch(above.id, below.id, -4, 50));
        document.sources = vec![above, below];
        assert!(document.source_placements.is_empty());

        save_project(&document, directory.path()).unwrap();
        let saved: serde_json::Value =
            serde_json::from_slice(&fs::read(directory.path().join(PROJECT_FILE)).unwrap())
                .unwrap();

        assert_eq!(saved["compositionMode"], "smartVertical");
        assert_eq!(saved["sourcePlacements"].as_array().unwrap().len(), 2);
        assert!(document.source_placements.is_empty());
        assert_eq!(
            load_project(directory.path())
                .unwrap()
                .source_placements
                .len(),
            2
        );
    }

    #[test]
    fn validation_rejects_stale_or_non_finite_geometry() {
        let mut document = ProjectDocument::empty();
        let above = source("above", 100, 180);
        let below = source("below", 100, 180);
        let mut stitch = accepted_stitch(above.id, below.id, 0, 50);
        stitch.seam_path.push((f64::NAN, 0.0));
        document.sources = vec![above, below];
        document.stitches.push(stitch);
        document.rebuild_source_placements();
        assert!(validate_project(&document).is_err());

        document.stitches[0].seam_path.clear();
        document.source_placements[1].y += 1;
        assert!(validate_project(&document).is_err());
    }

    #[test]
    fn validation_rejects_oversized_document_and_source_count() {
        let mut document = ProjectDocument::empty();
        document.sources = vec![source("source", 100, 100); MAX_PROJECT_SOURCES + 1];
        let error = validate_project(&document).unwrap_err();
        assert!(error.to_string().contains("too many sources"));

        let error = read_document_bytes(&vec![b' '; MAX_PROJECT_DOCUMENT_BYTES + 1]).unwrap_err();
        assert!(error.to_string().contains("document exceeds"));
    }

    #[test]
    fn solid_redaction_opacity_is_normalized_before_persistence() {
        let mut document = document_with_annotation(annotation(AnnotationType::SolidRedaction));
        document.annotations[0].style.opacity = 0.25;

        normalize_annotation_opacity(&mut document);

        assert_eq!(document.annotations[0].style.opacity, 1.0);
    }

    fn annotation(annotation_type: AnnotationType) -> Annotation {
        let path = matches!(
            annotation_type,
            AnnotationType::Line | AnnotationType::Arrow | AnnotationType::FreehandPath
        )
        .then(|| vec![(2.0, 2.0), (18.0, 18.0)]);
        let text = match annotation_type {
            AnnotationType::Text => Some("text".into()),
            AnnotationType::Watermark => Some("watermark".into()),
            AnnotationType::ImageOverlay => Some("annotations/assets/overlay.png".into()),
            _ => None,
        };
        Annotation {
            id: Uuid::new_v4(),
            annotation_type,
            geometry: AnnotationGeometry {
                x: 0.0,
                y: 0.0,
                width: 20.0,
                height: 20.0,
                points: path,
                rotation: 0.0,
            },
            style: AnnotationStyle {
                color: "#123456".into(),
                stroke_width: 1.0,
                fill_color: None,
                font_size: matches!(
                    annotation_type,
                    AnnotationType::Text | AnnotationType::Watermark
                )
                .then_some(16.0),
                opacity: 1.0,
                blur_radius: 4.0,
                pixelate_block_size: 8.0,
            },
            text,
            z_order: 0,
            visible: true,
        }
    }

    fn document_with_annotation(annotation: Annotation) -> ProjectDocument {
        let mut document = ProjectDocument::empty();
        document.sources.push(source("source", 100, 100));
        document.annotations.push(annotation);
        document.rebuild_source_placements();
        document
    }

    #[test]
    fn annotation_validation_is_type_strict_and_has_stable_errors() {
        let mut invalid = annotation(AnnotationType::Rectangle);
        invalid.geometry.width = 0.0;
        let error = validate_project(&document_with_annotation(invalid)).unwrap_err();
        assert_eq!(
            error.to_string(),
            "invalid project: annotation geometry is invalid"
        );

        let mut invalid = annotation(AnnotationType::Line);
        invalid.geometry.points = None;
        assert_eq!(
            validate_project(&document_with_annotation(invalid))
                .unwrap_err()
                .to_string(),
            "invalid project: annotation point payload is required for its type"
        );

        let mut invalid = annotation(AnnotationType::Rectangle);
        invalid.geometry.points = Some(vec![(1.0, 1.0), (2.0, 2.0)]);
        assert!(validate_project(&document_with_annotation(invalid))
            .unwrap_err()
            .to_string()
            .contains("point payload"));

        let mut invalid = annotation(AnnotationType::Text);
        invalid.text = Some(" ".into());
        assert!(validate_project(&document_with_annotation(invalid))
            .unwrap_err()
            .to_string()
            .contains("non-empty text"));

        let mut invalid = annotation(AnnotationType::ImageOverlay);
        invalid.text = Some("image:../outside.png".into());
        assert!(validate_project(&document_with_annotation(invalid))
            .unwrap_err()
            .to_string()
            .contains("asset path"));
    }

    #[test]
    fn annotation_validation_rejects_non_finite_ranges_and_effect_sizes() {
        let mut invalid = annotation(AnnotationType::Rectangle);
        invalid.style.opacity = f64::NAN;
        assert!(validate_project(&document_with_annotation(invalid))
            .unwrap_err()
            .to_string()
            .contains("annotation style"));

        let mut invalid = annotation(AnnotationType::Text);
        invalid.style.font_size = Some(0.0);
        assert!(validate_project(&document_with_annotation(invalid))
            .unwrap_err()
            .to_string()
            .contains("annotation style"));

        let mut invalid = annotation(AnnotationType::BlurRegion);
        invalid.style.blur_radius = 0.0;
        assert!(validate_project(&document_with_annotation(invalid))
            .unwrap_err()
            .to_string()
            .contains("positive radius"));

        let mut invalid = annotation(AnnotationType::PixelateRegion);
        invalid.style.pixelate_block_size = MAX_ANNOTATION_EFFECT_SIZE + 1.0;
        assert!(validate_project(&document_with_annotation(invalid))
            .unwrap_err()
            .to_string()
            .contains("annotation style"));

        let mut invalid = annotation(AnnotationType::SolidRedaction);
        invalid.style.opacity = 0.25;
        assert!(validate_project(&document_with_annotation(invalid))
            .unwrap_err()
            .to_string()
            .contains("annotation style"));
    }

    #[test]
    fn delete_project_removes_only_a_contained_managed_tree() {
        let directory = tempdir().unwrap();
        let projects_root = directory.path().join("projects");
        let project_dir = projects_root.join("project");
        fs::create_dir_all(project_dir.join("analysis/nested")).unwrap();
        fs::write(project_dir.join("project.json"), b"project").unwrap();
        fs::write(project_dir.join("analysis/nested/result"), b"artifact").unwrap();
        let outside = directory.path().join("outside.txt");
        fs::write(&outside, b"keep").unwrap();

        delete_project(&project_dir, &projects_root).unwrap();

        assert!(!project_dir.exists());
        assert_eq!(fs::read(&outside).unwrap(), b"keep");
        assert!(projects_root.exists());
        assert_eq!(fs::read_dir(&projects_root).unwrap().count(), 0);
    }

    #[test]
    fn delete_project_rejects_outside_and_root_paths_without_mutation() {
        let directory = tempdir().unwrap();
        let projects_root = directory.path().join("projects");
        let managed = projects_root.join("managed");
        fs::create_dir_all(&managed).unwrap();
        fs::write(managed.join("project.json"), b"managed").unwrap();
        let outside = directory.path().join("outside");
        fs::create_dir_all(&outside).unwrap();
        fs::write(outside.join("sentinel"), b"outside").unwrap();

        let error = delete_project(&outside, &projects_root).unwrap_err();
        assert!(error
            .to_string()
            .contains("outside the managed projects root"));
        assert!(outside.join("sentinel").exists());
        assert!(managed.exists());

        assert!(delete_project(&projects_root, &projects_root).is_err());
        assert!(projects_root.exists());
        assert!(managed.exists());
    }

    #[cfg(unix)]
    #[test]
    fn delete_project_rejects_a_symlinked_project_without_touching_target() {
        use std::os::unix::fs::symlink;

        let directory = tempdir().unwrap();
        let projects_root = directory.path().join("projects");
        fs::create_dir_all(&projects_root).unwrap();
        let outside = directory.path().join("outside");
        fs::create_dir_all(&outside).unwrap();
        fs::write(outside.join("sentinel"), b"outside").unwrap();
        let link = projects_root.join("linked");
        symlink(&outside, &link).unwrap();

        assert!(delete_project(&link, &projects_root).is_err());
        assert!(link.exists());
        assert!(outside.join("sentinel").exists());
    }

    #[test]
    fn reorder_disables_transitions_that_are_no_longer_adjacent() {
        let mut document = ProjectDocument::empty();
        let first = source("first", 100, 180);
        let second = source("second", 100, 180);
        let third = source("third", 100, 180);
        document
            .stitches
            .push(accepted_stitch(first.id, second.id, 0, 50));
        document.sources = vec![first, second, third];

        reorder_sources(&mut document, &[0, 2, 1]).unwrap();

        assert!(!document.stitches[0].enabled);
        assert_eq!(document.source_placements.len(), 3);
    }

    #[test]
    fn reorder_preserves_above_source_local_seams_and_resets_order_dependent_crop() {
        let mut document = ProjectDocument::empty();
        let first = source("first", 100, 180);
        let second = source("second", 100, 180);
        let third = source("third", 100, 180);
        let mut stitch = accepted_stitch(first.id, second.id, 0, 50);
        stitch.seam_path = vec![(0.0, 45.0), (99.0, 45.0)];
        document.stitches.push(stitch);
        document.sources = vec![first, second, third];
        document.crop = Some(CropRect {
            x: 0,
            y: 10,
            width: 90,
            height: 200,
        });
        document.rebuild_source_placements();

        // Moving the intact first/second pair after the third source shifts its
        // above-source document origin down by the third source's height.
        reorder_sources(&mut document, &[2, 0, 1]).unwrap();

        assert!(document.stitches[0].enabled);
        assert_eq!(
            document.stitches[0].seam_path,
            vec![(0.0, 45.0), (99.0, 45.0)]
        );
        assert_eq!(document.crop, None);
    }

    #[test]
    fn identity_reorder_preserves_crop_and_seam_geometry() {
        let mut document = ProjectDocument::empty();
        let first = source("first", 100, 180);
        let second = source("second", 100, 180);
        let mut stitch = accepted_stitch(first.id, second.id, 0, 50);
        stitch.seam_path = vec![(0.0, 45.0), (99.0, 45.0)];
        document.stitches.push(stitch);
        document.sources = vec![first, second];
        document.crop = Some(CropRect {
            x: 0,
            y: 10,
            width: 90,
            height: 100,
        });
        document.rebuild_source_placements();

        reorder_sources(&mut document, &[0, 1]).unwrap();

        assert_eq!(
            document.stitches[0].seam_path,
            vec![(0.0, 45.0), (99.0, 45.0)]
        );
        assert_eq!(
            document.crop,
            Some(CropRect {
                x: 0,
                y: 10,
                width: 90,
                height: 100,
            })
        );
    }

    #[test]
    fn reorder_preserves_local_seam_across_changed_signed_canvas_minimum() {
        let mut document = ProjectDocument::empty();
        let first = source("first", 100, 180);
        let second = source("second", 100, 180);
        let third = source("third", 100, 180);
        let mut retained = accepted_stitch(first.id, second.id, -10, 50);
        // Paths are persisted in renderer-normalized document coordinates. The
        // old -30 canvas minimum places the first source at normalized x=30.
        retained.seam_path = vec![(30.0, 45.0), (129.0, 45.0)];
        let displaced = accepted_stitch(second.id, third.id, -20, 50);
        document.stitches = vec![retained, displaced];
        document.sources = vec![first, second, third];
        document.rebuild_source_placements();
        assert_eq!(document.canvas_bounds().min_x, -30);

        reorder_sources(&mut document, &[2, 0, 1]).unwrap();

        assert_eq!(document.canvas_bounds().min_x, -10);
        assert_eq!(
            document.stitches[0].seam_path,
            vec![(30.0, 45.0), (129.0, 45.0)]
        );
        assert!(document.stitches[0].enabled);
        assert!(!document.stitches[1].enabled);
    }

    #[test]
    fn validation_rejects_an_enabled_stitch_between_non_consecutive_sources() {
        let mut document = ProjectDocument::empty();
        let first = source("first", 100, 180);
        let second = source("second", 100, 180);
        let third = source("third", 100, 180);
        document.stitches = vec![accepted_stitch(first.id, third.id, 0, 50)];
        document.sources = vec![first, second, third];
        document.rebuild_source_placements();

        let error = validate_project(&document).unwrap_err();

        assert!(
            error.to_string().contains("consecutive"),
            "unexpected error: {error}"
        );

        // The same join is legal to persist while it is disabled.
        document.stitches[0].enabled = false;
        validate_project(&document).unwrap();
    }

    #[test]
    fn validation_rejects_an_auto_seam_path_outside_the_effective_overlap() {
        let mut document = ProjectDocument::empty();
        let above = source("above", 100, 180);
        let below = source("below", 100, 180);
        let mut stitch = accepted_stitch(above.id, below.id, 0, 50);
        // x=140 leaves the 100-wide above source entirely; the origin being
        // automatic must not exempt the path from overlap validation.
        stitch.seam_path = vec![(0.0, 45.0), (140.0, 45.0)];
        document.sources = vec![above, below];
        document.stitches.push(stitch);
        document.rebuild_source_placements();

        assert!(validate_project(&document).is_err());
    }

    fn jpeg_with_orientation(image: &image::RgbImage, orientation: u8) -> Vec<u8> {
        use image::codecs::jpeg::JpegEncoder;
        use std::io::Cursor;

        let mut jpeg = Vec::new();
        JpegEncoder::new_with_quality(Cursor::new(&mut jpeg), 95)
            .encode_image(image)
            .expect("encode jpeg");

        // Little-endian TIFF with a single IFD0 orientation entry.
        let mut tiff = Vec::new();
        tiff.extend_from_slice(b"II\x2a\x00\x08\x00\x00\x00");
        tiff.extend_from_slice(&1u16.to_le_bytes());
        tiff.extend_from_slice(&0x0112u16.to_le_bytes());
        tiff.extend_from_slice(&3u16.to_le_bytes());
        tiff.extend_from_slice(&1u32.to_le_bytes());
        tiff.extend_from_slice(&u16::from(orientation).to_le_bytes());
        tiff.extend_from_slice(&[0, 0]);
        tiff.extend_from_slice(&0u32.to_le_bytes());

        let mut exif = b"Exif\0\0".to_vec();
        exif.extend_from_slice(&tiff);
        let length = u16::try_from(exif.len() + 2).expect("small APP1");
        let mut output = vec![0xff, 0xd8, 0xff, 0xe1];
        output.extend_from_slice(&length.to_be_bytes());
        output.extend_from_slice(&exif);
        output.extend_from_slice(&jpeg[2..]);
        output
    }

    #[test]
    fn managed_hash_is_stable_across_exif_orientation() {
        let directory = tempdir().unwrap();
        // The JPEG stores the content rotated 90 degrees clockwise and tags
        // orientation 6, so decoding restores the upright raster.
        let upright = image::RgbImage::from_fn(4, 2, |x, y| {
            image::Rgb([x as u8 * 40, y as u8 * 80, (x + y) as u8 * 20])
        });
        let rotated = image::imageops::rotate90(&upright);
        let jpeg_path = directory.path().join("rotated.jpg");
        fs::write(&jpeg_path, jpeg_with_orientation(&rotated, 6)).unwrap();

        // The upright equivalent is the exact normalized raster, losslessly
        // stored as PNG.
        let decoded = stitch_formats::decode_image_with_metadata(&jpeg_path).unwrap();
        assert_eq!((decoded.image.width(), decoded.image.height()), (4, 2));
        let png_path = directory.path().join("upright.png");
        decoded.image.save(&png_path).unwrap();

        let jpeg_doc = create_project(
            &[ingest(&jpeg_path)],
            &directory.path().join("jpeg-project"),
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();
        let png_doc = create_project(
            &[ingest(&png_path)],
            &directory.path().join("png-project"),
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();

        assert_eq!(
            (jpeg_doc.sources[0].width, jpeg_doc.sources[0].height),
            (4, 2)
        );
        assert_eq!(
            jpeg_doc.sources[0].content_hash,
            png_doc.sources[0].content_hash
        );
    }

    #[test]
    fn ingest_repairs_corrupted_managed_assets_instead_of_trusting_their_names() {
        let directory = tempdir().unwrap();
        let original = directory.path().join("original.png");
        make_test_image(&original, 32, 64, 9, 8, 7);
        let project_dir = directory.path().join("project");
        let mut document = create_project(
            &[ingest(&original)],
            &project_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .unwrap();
        let digest = document.sources[0].content_hash[7..].to_owned();
        let managed = project_dir.join("sources").join(format!("{digest}.png"));
        let thumbnail = source_thumbnail_path(&project_dir, &document.sources[0]);
        assert!(managed.exists() && thumbnail.exists());

        // Corrupt the managed source with a valid but wrong PNG, and the
        // thumbnail with undecodable bytes. Neither may be trusted on reuse.
        make_test_image(&managed, 32, 64, 200, 0, 0);
        fs::write(&thumbnail, b"not a png").unwrap();

        append_sources(&mut document, &[ingest(&original)], &project_dir, true).unwrap();

        assert_eq!(document.sources[1].content_hash, format!("sha256:{digest}"));
        assert!(stored_png_matches(&managed, &digest));
        let repaired_thumbnail =
            stitch_formats::decode_image_with_metadata(&thumbnail).expect("thumbnail repaired");
        assert!(
            repaired_thumbnail
                .image
                .width()
                .max(repaired_thumbnail.image.height())
                <= THUMBNAIL_MAX_DIMENSION
        );
    }

    #[test]
    fn schema_v7_supports_webp_export_and_image_watermark_without_font_size() {
        let directory = tempdir().unwrap();
        let mut document = ProjectDocument::empty();
        document.sources.push(source("first", 120, 200));
        document.export_settings.format = ExportFormat::Webp;
        document.annotations.push(Annotation {
            id: Uuid::new_v4(),
            annotation_type: AnnotationType::Watermark,
            geometry: AnnotationGeometry {
                x: 8.0,
                y: 8.0,
                width: 48.0,
                height: 24.0,
                points: None,
                rotation: 0.0,
            },
            style: AnnotationStyle {
                color: "#ffffff".into(),
                stroke_width: 0.0,
                fill_color: None,
                font_size: None,
                opacity: 0.5,
                blur_radius: 0.0,
                pixelate_block_size: 0.0,
            },
            text: Some("image:assets/logo.png".into()),
            z_order: 1,
            visible: true,
        });
        document.rebuild_source_placements();
        save_project(&document, directory.path()).expect("save schema v7 project");

        let json: serde_json::Value =
            serde_json::from_slice(&fs::read(directory.path().join(PROJECT_FILE)).unwrap())
                .unwrap();
        assert_eq!(json["version"], "7");
        assert_eq!(json["exportSettings"]["format"], "webp");

        let loaded = load_project(directory.path()).expect("reload schema v7 project");
        assert_eq!(loaded.export_settings.format, ExportFormat::Webp);
        assert_eq!(loaded.annotations.len(), 1);
        assert_eq!(loaded.annotations[0].style.font_size, None);
    }
}
