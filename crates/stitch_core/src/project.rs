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

pub fn create_project(
    ingest: &IngestRequest,
    project_dir: &Path,
) -> Result<ProjectDocument, StitchError> {
    create_project_with_copy_mode(ingest, project_dir, true)
}

/// Creates a project while allowing desktop callers to keep canonical source
/// references instead of copying them. Managed copies remain the safe default
/// and are mandatory for Android callers at the bridge layer.
pub fn create_project_with_copy_mode(
    ingest: &IngestRequest,
    project_dir: &Path,
    copy_sources_into_project: bool,
) -> Result<ProjectDocument, StitchError> {
    ensure_project_layout(project_dir)?;

    let mut doc = ProjectDocument::empty();
    let refs = ingest.original_references.as_ref();

    for (i, source_path) in ingest.source_paths.iter().enumerate() {
        let source = ingest_single(
            &IngestSource {
                source_path: source_path.clone(),
                source_platform: ingest.source_platform.clone(),
                original_reference: refs.and_then(|r| r.get(i).cloned()),
                captured_at_utc: None,
            },
            project_dir,
            copy_sources_into_project,
        )?;
        doc.sources.push(source);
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
        let mut asset = match ingest_single(source, project_dir, copy_sources_into_project) {
            Ok(asset) => asset,
            Err(error) => {
                rollback_append(
                    document,
                    original_document.clone(),
                    project_dir,
                    &managed_before,
                    original_project.as_deref(),
                    original_recovery.as_deref(),
                );
                return Err(error);
            }
        };
        if source.captured_at_utc.is_some() {
            asset.captured_at_utc = source.captured_at_utc;
        }
        appended.push(asset);
    }

    document.sources.extend(appended);
    document.rebuild_source_placements();
    if let Err(error) = save_project(document, project_dir) {
        rollback_append(
            document,
            original_document,
            project_dir,
            &managed_before,
            original_project.as_deref(),
            original_recovery.as_deref(),
        );
        return Err(error);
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

fn rollback_append(
    document: &mut ProjectDocument,
    original_document: ProjectDocument,
    project_dir: &Path,
    managed_before: &HashSet<PathBuf>,
    original_project: Option<&[u8]>,
    original_recovery: Option<&[u8]>,
) {
    *document = original_document;
    for path in managed_files(project_dir).difference(managed_before) {
        let _ = fs::remove_file(path);
    }
    restore_file(&project_dir.join(PROJECT_FILE), original_project);
    restore_file(&project_dir.join(RECOVERY_FILE), original_recovery);
}

fn restore_file(path: &Path, data: Option<&[u8]>) {
    match data {
        Some(data) => {
            let _ = atomic_write(path, data);
        }
        None => {
            let _ = fs::remove_file(path);
        }
    }
}

pub fn load_project(project_dir: &Path) -> Result<ProjectDocument, StitchError> {
    let project_path = project_dir.join(PROJECT_FILE);
    let (document, migrated) = match read_document(&project_path) {
        Err(StitchError::Io(error)) if error.kind() == std::io::ErrorKind::NotFound => {
            return Err(StitchError::ProjectFileMissing(
                project_path.display().to_string(),
            ));
        }
        result => result?,
    };
    if migrated {
        save_project(&document, project_dir)?;
    }
    Ok(document)
}

pub fn save_project(doc: &ProjectDocument, project_dir: &Path) -> Result<(), StitchError> {
    // Placements are a portable snapshot for Dart and other readers. Rebuild a
    // clone so callers cannot accidentally persist stale geometry after an
    // alignment, manual seam, reorder, or composition-mode change.
    let mut normalized = doc.clone();
    let schema_version = schema_version_number(&normalized.version)?;
    if schema_version > current_schema_version_number() {
        return Err(unsupported_project_version(&normalized.version));
    }
    normalized.version = PROJECT_SCHEMA_VERSION.into();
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

pub fn validate_project(doc: &ProjectDocument) -> Result<(), StitchError> {
    if doc.version.trim().is_empty() {
        return Err(StitchError::InvalidProject(
            "project schema version is empty".into(),
        ));
    }
    let schema_version = schema_version_number(&doc.version)?;
    if schema_version > current_schema_version_number() {
        return Err(unsupported_project_version(&doc.version));
    }
    if doc.engine_version.trim().is_empty() {
        return Err(StitchError::InvalidProject(
            "project engine version is empty".into(),
        ));
    }
    if doc.sources.is_empty() {
        return Err(StitchError::InvalidProject("no sources".into()));
    }

    let mut source_ids = HashSet::with_capacity(doc.sources.len());
    for source in &doc.sources {
        if !source_ids.insert(source.id) {
            return Err(StitchError::InvalidProject(format!(
                "duplicate source id: {}",
                source.id
            )));
        }
        if source.width == 0 || source.height == 0 {
            return Err(StitchError::InvalidProject(format!(
                "source has zero dimensions: {}",
                source.id
            )));
        }
        if !is_valid_source_path(&source.local_path) {
            return Err(StitchError::InvalidProject(format!(
                "source has invalid local path: {}",
                source.local_path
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

    if !doc.source_placements.is_empty() {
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
            let source = doc
                .sources
                .iter()
                .find(|source| source.id == placement.source_id)
                .ok_or_else(|| {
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
    }

    let mut stitch_ids = HashSet::with_capacity(doc.stitches.len());
    let mut enabled_transitions = HashSet::with_capacity(doc.stitches.len());
    for stitch in &doc.stitches {
        if !stitch_ids.insert(stitch.id) {
            return Err(StitchError::InvalidProject(format!(
                "duplicate stitch id: {}",
                stitch.id
            )));
        }
        if !source_ids.contains(&stitch.above_source_id) {
            return Err(StitchError::InvalidProject(format!(
                "stitch references unknown source: {}",
                stitch.above_source_id
            )));
        }
        if !source_ids.contains(&stitch.below_source_id) {
            return Err(StitchError::InvalidProject(format!(
                "stitch references unknown source: {}",
                stitch.below_source_id
            )));
        }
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
        let maximum_overlap = doc
            .sources
            .iter()
            .find(|source| source.id == stitch.above_source_id)
            .zip(
                doc.sources
                    .iter()
                    .find(|source| source.id == stitch.below_source_id),
            )
            .map_or(0, |(above, below)| above.height.min(below.height));
        if stitch.alignment.overlap_height > maximum_overlap {
            return Err(StitchError::InvalidProject(format!(
                "stitch overlap exceeds its source dimensions: {}",
                stitch.id
            )));
        }
        let above_source = doc
            .sources
            .iter()
            .find(|source| source.id == stitch.above_source_id)
            .expect("source IDs were checked above");
        let below_source = doc
            .sources
            .iter()
            .find(|source| source.id == stitch.below_source_id)
            .expect("source IDs were checked above");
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
        if stitch.seam_origin == SeamOrigin::Manual
            && validate_manual_seam_path(&stitch.seam_path, effective_overlap).is_err()
        {
            return Err(StitchError::InvalidProject(format!(
                "manual stitch seam path is outside its above-source-local overlap: {}",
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
        let geometry = &annotation.geometry;
        let geometry_values = [
            geometry.x,
            geometry.y,
            geometry.width,
            geometry.height,
            geometry.rotation,
        ];
        if geometry_values.iter().any(|value| !value.is_finite())
            || geometry.width < 0.0
            || geometry.height < 0.0
            || geometry
                .points
                .as_ref()
                .is_some_and(|points| points.iter().any(|(x, y)| !x.is_finite() || !y.is_finite()))
        {
            return Err(StitchError::InvalidProject(format!(
                "annotation has invalid geometry: {}",
                annotation.id
            )));
        }
        if !annotation.style.stroke_width.is_finite()
            || annotation.style.stroke_width < 0.0
            || !annotation.style.opacity.is_finite()
            || !(0.0..=1.0).contains(&annotation.style.opacity)
            || annotation
                .style
                .font_size
                .is_some_and(|size| !size.is_finite() || size <= 0.0)
        {
            return Err(StitchError::InvalidProject(format!(
                "annotation has invalid style: {}",
                annotation.id
            )));
        }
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
    let encoded_quality = match doc.export_settings.format {
        ExportFormat::Jpeg(quality) => Some(quality),
        _ => doc.export_settings.quality,
    };
    if encoded_quality.is_some_and(|quality| !(1..=100).contains(&quality)) {
        return Err(StitchError::InvalidProject(
            "export quality must be between 1 and 100".into(),
        ));
    }

    Ok(())
}

pub fn recover_project(project_dir: &Path) -> Result<ProjectDocument, StitchError> {
    let project_path = project_dir.join(PROJECT_FILE);
    let recovery_path = project_dir.join(RECOVERY_FILE);

    match read_document(&project_path) {
        Ok((doc, migrated)) => {
            if migrated {
                save_project(&doc, project_dir)?;
            }
            return Ok(doc);
        }
        Err(primary_error) if is_recoverable_primary_document_error(&primary_error) => {
            warn!(
                error = %primary_error,
                "Primary project file missing or invalid, attempting recovery"
            );
        }
        Err(primary_error) => return Err(primary_error),
    }

    let (doc, _) = match read_document(&recovery_path) {
        Ok(recovery) => recovery,
        Err(error @ StitchError::UnsupportedProjectVersion { .. }) => return Err(error),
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
    read_document_bytes(&data).map(|(document, _)| document)
}

fn read_document(path: &Path) -> Result<(ProjectDocument, bool), StitchError> {
    let data = fs::read(path)?;
    read_document_bytes(&data)
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct ProjectDocumentHeader {
    version: String,
}

fn read_document_bytes(data: &[u8]) -> Result<(ProjectDocument, bool), StitchError> {
    let header: ProjectDocumentHeader =
        serde_json::from_slice(data).map_err(|e| StitchError::Serialization(e.to_string()))?;
    let schema_version = schema_version_number(&header.version)?;
    if schema_version > current_schema_version_number() {
        return Err(unsupported_project_version(&header.version));
    }

    let mut doc: ProjectDocument =
        serde_json::from_slice(data).map_err(|e| StitchError::Serialization(e.to_string()))?;
    let migrated = schema_version < current_schema_version_number();
    if migrated {
        // v1/0.1.0 documents predate the explicit v2 placement snapshot and
        // composition metadata. v2 added those fields but persisted seams in
        // normalized document coordinates. Schema v3 makes both seam paths
        // and masks above-source-local, so translate the old paths before
        // rebuilding the placement snapshot. Missing manualOverride fields
        // intentionally deserialize to false.
        if schema_version < 3 {
            migrate_seams_to_above_source_local(&mut doc);
        }
        doc.version = PROJECT_SCHEMA_VERSION.into();
    }
    doc.rebuild_source_placements();
    validate_project(&doc)?;
    Ok((doc, migrated))
}

fn migrate_seams_to_above_source_local(doc: &mut ProjectDocument) {
    let old_bounds = doc.canvas_bounds();
    let placements = doc.resolved_source_placements();
    for stitch in &mut doc.stitches {
        let Some(above) = placements
            .iter()
            .find(|placement| placement.source_id == stitch.above_source_id)
        else {
            continue;
        };
        for (x, y) in &mut stitch.seam_path {
            *x += old_bounds.min_x as f64 - above.x as f64;
            *y += old_bounds.min_y as f64 - above.y as f64;
        }
    }
}

fn valid_document_bytes_if_present(path: &Path) -> Result<Option<Vec<u8>>, StitchError> {
    let data = match fs::read(path) {
        Ok(data) => data,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(error.into()),
    };

    match read_document_bytes(&data) {
        Ok((_doc, _)) => Ok(Some(data)),
        Err(error @ StitchError::UnsupportedProjectVersion { .. }) => Err(error),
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

fn unsupported_project_version(found: &str) -> StitchError {
    StitchError::UnsupportedProjectVersion {
        found: found.to_owned(),
        supported: PROJECT_SCHEMA_VERSION.to_owned(),
    }
}

fn current_schema_version_number() -> u32 {
    PROJECT_SCHEMA_VERSION
        .parse()
        .expect("PROJECT_SCHEMA_VERSION must be a numeric major version")
}

fn schema_version_number(value: &str) -> Result<u32, StitchError> {
    let trimmed = value.trim();
    let major = trimmed
        .split('.')
        .next()
        .filter(|component| !component.is_empty())
        .and_then(|component| component.parse::<u32>().ok())
        .ok_or_else(|| {
            StitchError::InvalidProject(format!("invalid project schema version: {value}"))
        })?;
    // The pre-v2 project used the package version (`0.1.0`) and the first
    // explicit schema marker (`1`) interchangeably; both map to schema v1.
    Ok(if major == 0 { 1 } else { major })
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

    doc.rebuild_source_placements();
    for stitch in &mut doc.stitches {
        let remains_adjacent = id_to_index
            .get(&stitch.above_source_id)
            .zip(id_to_index.get(&stitch.below_source_id))
            .is_some_and(|(above, below)| above.checked_add(1) == Some(*below));
        if !remains_adjacent {
            continue;
        }
        // Seam paths and masks are above-source-local in schema v3. Reordering
        // an intact pair therefore leaves its user geometry byte-for-byte
        // unchanged; only the pair's placement snapshot changes.
    }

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
    let decoded = crate::decode::decode_image_with_metadata(&source_path)
        .map_err(StitchError::ImageDecode)?;

    let width = decoded.image.width();
    let height = decoded.image.height();
    let normalized_rgba = decoded.image.to_rgba8();
    let mut hasher = Sha256::new();
    hasher.update(&width.to_le_bytes());
    hasher.update(&height.to_le_bytes());
    hasher.update(normalized_rgba.as_raw());
    let digest = format!("{:x}", hasher.finalize());

    // Managed copies are always stored as lossless PNG so that re-decoding a
    // stored source always produces pixels that match the original hash.
    let content_name = format!("{digest}.png");
    let thumbnail_path = source_thumbnail_path_for_hash(project_dir, &digest);
    if !thumbnail_path.exists() {
        decoded
            .image
            .thumbnail(THUMBNAIL_MAX_DIMENSION, THUMBNAIL_MAX_DIMENSION)
            .save_with_format(&thumbnail_path, image::ImageFormat::Png)
            .map_err(|error| StitchError::ImageDecode(error.to_string()))?;
    }
    let (_image_path, local_path) = if copy_sources_into_project {
        let destination = project_dir.join("sources").join(&content_name);
        if !destination.exists() {
            // Store the normalized pixels as lossless PNG so downstream
            // readers always decode pixels that match the content hash.
            decoded
                .image
                .save_with_format(&destination, image::ImageFormat::Png)
                .map_err(|error| StitchError::ImageDecode(error.to_string()))?;
        }
        (destination, format!("sources/{content_name}"))
    } else {
        let canonical = source_path.canonicalize()?;
        let local_path = canonical.to_string_lossy().into_owned();
        (canonical, local_path)
    };

    Ok(SourceAsset {
        id: Uuid::new_v4(),
        content_hash: format!("sha256:{digest}"),
        local_path,
        original_reference: source.original_reference.clone(),
        captured_at_utc: source.captured_at_utc.or(decoded.metadata.captured_at_utc),
        width: decoded.image.width(),
        height: decoded.image.height(),
        orientation: if copy_sources_into_project {
            1
        } else {
            decoded.metadata.orientation
        },
        mime_type: decoded.metadata.mime_type,
        source_platform: source.source_platform.clone(),
    })
}

/// Return the deterministic thumbnail location for a source content hash.
///
/// Thumbnails are normalized PNGs named from the first 16 hexadecimal hash
/// characters, so the path remains stable across imports and source renames.
pub fn source_thumbnail_path_for_hash(project_dir: &Path, content_hash: &str) -> PathBuf {
    let digest = content_hash.strip_prefix("sha256:").unwrap_or(content_hash);
    let stem: String = digest
        .chars()
        .filter(|character| character.is_ascii_hexdigit())
        .take(16)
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
        let ingest = IngestRequest {
            source_paths: vec![img1.to_string_lossy().into(), img2.to_string_lossy().into()],
            source_platform: "linux".into(),
            original_references: None,
        };
        let doc = create_project(&ingest, &proj_dir).unwrap();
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
        let ingest = IngestRequest {
            source_paths: vec![image_path.to_string_lossy().into()],
            source_platform: "linux".into(),
            original_references: None,
        };

        let document = create_project(&ingest, &project_dir).unwrap();
        let thumbnail_path = source_thumbnail_path(&project_dir, &document.sources[0]);
        let thumbnail = image::open(&thumbnail_path).unwrap();

        assert!(thumbnail.width().max(thumbnail.height()) <= THUMBNAIL_MAX_DIMENSION);
        assert_eq!(
            thumbnail_path.file_name().unwrap().to_string_lossy(),
            format!("{}.png", &document.sources[0].content_hash[7..23])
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
        let ingest = IngestRequest {
            source_paths: vec![
                img1.to_string_lossy().into(),
                img2.to_string_lossy().into(),
                img3.to_string_lossy().into(),
            ],
            source_platform: "linux".into(),
            original_references: None,
        };
        let mut doc = create_project(&ingest, &proj_dir).unwrap();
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
        let ingest = IngestRequest {
            source_paths: vec![img.to_string_lossy().into()],
            source_platform: "linux".into(),
            original_references: None,
        };
        create_project(&ingest, &proj_dir).unwrap();

        fs::write(proj_dir.join("project.json"), "corrupt json").unwrap();
        let recovered = recover_project(&proj_dir).unwrap();
        assert_eq!(recovered.sources.len(), 1);
    }

    #[test]
    fn save_project_retains_previous_valid_document_as_recovery() {
        let dir = tempdir().unwrap();
        let image_path = dir.path().join("test.png");
        make_test_image(&image_path, 32, 64, 1, 2, 3);
        let project_dir = dir.path().join("project");
        let ingest = IngestRequest {
            source_paths: vec![image_path.to_string_lossy().into()],
            source_platform: "linux".into(),
            original_references: None,
        };
        let mut document = create_project(&ingest, &project_dir).unwrap();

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
        let ingest = IngestRequest {
            source_paths: vec![image_path.to_string_lossy().into()],
            source_platform: "linux".into(),
            original_references: None,
        };
        let mut document = create_project(&ingest, &project_dir).unwrap();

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
        let ingest = IngestRequest {
            source_paths: vec![image_path.to_string_lossy().into()],
            source_platform: "linux".into(),
            original_references: None,
        };
        let document = create_project(&ingest, &project_dir).unwrap();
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
        let ingest = IngestRequest {
            source_paths: vec![image_path.to_string_lossy().into()],
            source_platform: "linux".into(),
            original_references: None,
        };
        let mut invalid_document = create_project(&ingest, &project_dir).unwrap();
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
        let ingest = IngestRequest {
            source_paths: vec![image_path.to_string_lossy().into()],
            source_platform: "linux".into(),
            original_references: None,
        };
        let mut document = create_project(&ingest, &project_dir).unwrap();
        document.sources[0].local_path = "../outside.png".into();

        let result = validate_project(&document);

        assert!(matches!(result, Err(StitchError::InvalidProject(_))));
    }

    #[test]
    fn create_project_rejects_an_empty_ingest_request() {
        let dir = tempdir().unwrap();
        let project_dir = dir.path().join("project");
        let ingest = IngestRequest {
            source_paths: Vec::new(),
            source_platform: "linux".into(),
            original_references: None,
        };

        let result = create_project(&ingest, &project_dir);

        assert!(matches!(result, Err(StitchError::InvalidProject(_))));
        assert!(!project_dir.join(PROJECT_FILE).exists());
    }

    #[test]
    fn referenced_desktop_project_keeps_canonical_source_without_copying() {
        let directory = tempdir().unwrap();
        let image_path = directory.path().join("referenced.png");
        make_test_image(&image_path, 32, 64, 1, 2, 3);
        let project_dir = directory.path().join("project");
        let ingest = IngestRequest {
            source_paths: vec![image_path.to_string_lossy().into_owned()],
            source_platform: "linux".into(),
            original_references: None,
        };

        let document = create_project_with_copy_mode(&ingest, &project_dir, false).unwrap();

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
        let initial = IngestRequest {
            source_paths: vec![first_path.to_string_lossy().into_owned()],
            source_platform: "linux".into(),
            original_references: None,
        };
        let mut document = create_project(&initial, &project_dir).unwrap();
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
        let initial = IngestRequest {
            source_paths: vec![first_path.to_string_lossy().into_owned()],
            source_platform: "linux".into(),
            original_references: None,
        };
        let mut document = create_project(&initial, &project_dir).unwrap();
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
        let initial = IngestRequest {
            source_paths: vec![first_path.to_string_lossy().into_owned()],
            source_platform: "linux".into(),
            original_references: None,
        };
        let mut document = create_project(&initial, &project_dir).unwrap();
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
    fn legacy_json_defaults_mode_and_migrates_global_positions() {
        for legacy_version in ["0.1.0", "1"] {
            let directory = tempdir().unwrap();
            let mut document = ProjectDocument::empty();
            let above = source("above", 100, 180);
            let below = source("below", 100, 180);
            document
                .stitches
                .push(accepted_stitch(above.id, below.id, 2, 50));
            document.sources = vec![above, below];
            let mut value = serde_json::to_value(&document).unwrap();
            let object = value.as_object_mut().unwrap();
            object["version"] = legacy_version.into();
            object.remove("compositionMode");
            object.remove("floatingControlMode");
            object.remove("sourcePlacements");
            object["stitches"].as_array_mut().unwrap()[0]
                .as_object_mut()
                .unwrap()
                .remove("seamOrigin");
            fs::write(
                directory.path().join(PROJECT_FILE),
                serde_json::to_vec_pretty(&value).unwrap(),
            )
            .unwrap();

            let loaded = load_project(directory.path()).unwrap();

            assert_eq!(loaded.version, PROJECT_SCHEMA_VERSION);
            assert_eq!(loaded.composition_mode, CompositionMode::SmartVertical);
            assert_eq!(
                loaded.floating_control_mode,
                FloatingControlMode::RemoveRepeated
            );
            assert_eq!(loaded.stitches[0].seam_origin, SeamOrigin::Auto);
            assert_eq!(loaded.source_placements.len(), 2);
            assert_eq!(
                (loaded.source_placements[1].x, loaded.source_placements[1].y),
                (2, 50)
            );
            let persisted: serde_json::Value =
                serde_json::from_slice(&fs::read(directory.path().join(PROJECT_FILE)).unwrap())
                    .unwrap();
            assert_eq!(persisted["version"], PROJECT_SCHEMA_VERSION);
            assert_eq!(
                load_project(directory.path()).unwrap().version,
                PROJECT_SCHEMA_VERSION
            );
        }
    }

    #[test]
    fn schema_v2_global_manual_seam_migrates_to_above_source_local() {
        let directory = tempdir().unwrap();
        let mut document = ProjectDocument::empty();
        let above = source("above", 20, 40);
        let below = source("below", 20, 40);
        let mut stitch = accepted_stitch(above.id, below.id, -5, 10);
        stitch.alignment.overlap_height = 30;
        stitch.seam_origin = SeamOrigin::Manual;
        // v2 stored normalized canvas coordinates. Canvas min_x is -5, so
        // above-local x=0..14 was serialized as x=5..19.
        stitch.seam_path = vec![(5.0, 10.0), (19.0, 10.0)];
        document.sources = vec![above, below];
        document.stitches.push(stitch);
        document.rebuild_source_placements();
        let mut value = serde_json::to_value(&document).unwrap();
        value["version"] = "2".into();
        value["stitches"][0]
            .as_object_mut()
            .unwrap()
            .remove("manualOverride");
        fs::write(
            directory.path().join(PROJECT_FILE),
            serde_json::to_vec_pretty(&value).unwrap(),
        )
        .unwrap();

        let loaded = load_project(directory.path()).unwrap();
        assert_eq!(loaded.version, PROJECT_SCHEMA_VERSION);
        assert_eq!(
            loaded.stitches[0].seam_path,
            vec![(0.0, 10.0), (14.0, 10.0)]
        );
        assert!(!loaded.stitches[0].manual_override);
    }

    #[test]
    fn v1_migration_sets_seam_origin_to_auto_and_passes_validation() {
        let mut document = ProjectDocument::empty();
        let above = source("above", 100, 180);
        let below = source("below", 100, 180);
        document
            .stitches
            .push(accepted_stitch(above.id, below.id, 2, 50));
        document.sources = vec![above, below];
        let mut value = serde_json::to_value(&document).unwrap();
        let object = value.as_object_mut().unwrap();
        object["version"] = "0.1.0".into();
        object.remove("compositionMode");
        object.remove("floatingControlMode");
        object.remove("sourcePlacements");
        object["stitches"].as_array_mut().unwrap()[0]
            .as_object_mut()
            .unwrap()
            .remove("seamOrigin");
        let v1_json = serde_json::to_vec_pretty(&value).unwrap();

        let (migrated, was_migrated) = read_document_bytes(&v1_json).unwrap();

        assert!(was_migrated);
        assert_eq!(migrated.version, PROJECT_SCHEMA_VERSION);
        assert_eq!(migrated.stitches[0].seam_origin, SeamOrigin::Auto);
        assert_eq!(migrated.source_placements.len(), 2);
        validate_project(&migrated).unwrap();
    }

    #[test]
    fn v1_migration_sets_seam_origin_to_auto_for_schema_1_text() {
        let mut document = ProjectDocument::empty();
        let above = source("above", 100, 180);
        let below = source("below", 100, 180);
        document
            .stitches
            .push(accepted_stitch(above.id, below.id, 2, 50));
        document.sources = vec![above, below];
        let mut value = serde_json::to_value(&document).unwrap();
        let object = value.as_object_mut().unwrap();
        object["version"] = "1".into();
        object.remove("compositionMode");
        object.remove("floatingControlMode");
        object.remove("sourcePlacements");
        object["stitches"].as_array_mut().unwrap()[0]
            .as_object_mut()
            .unwrap()
            .remove("seamOrigin");
        let v1_json = serde_json::to_vec_pretty(&value).unwrap();

        let (migrated, was_migrated) = read_document_bytes(&v1_json).unwrap();

        assert!(was_migrated);
        assert_eq!(migrated.stitches[0].seam_origin, SeamOrigin::Auto);
    }

    #[test]
    fn v2_migration_preserves_manual_edits() {
        let directory = tempdir().unwrap();
        let mut document = ProjectDocument::empty();
        let above = source("above", 20, 40);
        let below = source("below", 20, 40);
        let mut stitch = accepted_stitch(above.id, below.id, -5, 10);
        stitch.alignment.overlap_height = 30;
        stitch.seam_origin = SeamOrigin::Manual;
        stitch.manual_offset_adjustment = (3, -2);
        stitch.manual_override = true;
        // effective offset = (-5+3, 10-2) = (-2, 8). min_x = -2, min_y = 0.
        // v2 doc coords = above-local + above.x - min_x = above-local + 2.
        // Above-local x=0..17 → v2 x=2..19.
        stitch.seam_path = vec![(2.0, 10.0), (19.0, 10.0)];
        document.sources = vec![above, below];
        document.stitches.push(stitch);
        document.rebuild_source_placements();
        let mut value = serde_json::to_value(&document).unwrap();
        value["version"] = "2".into();
        fs::write(
            directory.path().join(PROJECT_FILE),
            serde_json::to_vec_pretty(&value).unwrap(),
        )
        .unwrap();

        let loaded = load_project(directory.path()).unwrap();

        assert_eq!(loaded.version, PROJECT_SCHEMA_VERSION);
        assert_eq!(loaded.stitches[0].seam_origin, SeamOrigin::Manual);
        assert_eq!(loaded.stitches[0].manual_offset_adjustment, (3, -2));
        assert!(loaded.stitches[0].manual_override);
        // Migration: local = v2 + min_x - above_x = v2 - 2
        assert_eq!(
            loaded.stitches[0].seam_path,
            vec![(0.0, 10.0), (17.0, 10.0)]
        );
    }

    #[test]
    fn future_project_schema_is_rejected_without_replacing_primary() {
        let directory = tempdir().unwrap();
        let mut document = ProjectDocument::empty();
        let future_version = future_schema_version();
        document.version = future_version.clone();
        document.sources.push(source("future", 10, 10));
        document.rebuild_source_placements();
        let bytes = serde_json::to_vec_pretty(&document).unwrap();
        fs::write(directory.path().join(PROJECT_FILE), &bytes).unwrap();

        let error = load_project(directory.path()).unwrap_err();

        assert!(matches!(
            error,
            StitchError::UnsupportedProjectVersion { found, supported }
                if found == future_version && supported == PROJECT_SCHEMA_VERSION
        ));
        assert_eq!(
            fs::read(directory.path().join(PROJECT_FILE)).unwrap(),
            bytes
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
            StitchError::UnsupportedProjectVersion { found, supported }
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
            StitchError::UnsupportedProjectVersion { found, supported }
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
}
