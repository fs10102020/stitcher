use std::fs;
use std::path::Path;

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use stitch_core::types::AlignmentStatus;

pub const MANIFEST_FILE: &str = "manifest.json";

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FixtureManifest {
    pub schema_version: u32,
    pub category: String,
    pub sources: Vec<FixtureSource>,
    pub expected_group_count: usize,
    pub expected_order: Vec<usize>,
    pub expected_statuses: Vec<AlignmentStatus>,
    /// SHA-256 digests of the deterministic automatic seam for each adjacent
    /// pair in `expectedOrder`. See [`canonical_seam_hash`] for the encoding.
    pub expected_seam_hashes: Vec<String>,
    pub offset_tolerance: i32,
    pub expected_output: String,
    pub comparison_tolerance: f64,
    #[serde(default)]
    pub flags: FixtureFlags,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FixtureSource {
    pub file: String,
    pub order: usize,
    pub offset_y: Option<i32>,
    #[serde(default)]
    pub offset_x: Option<i32>,
}

#[derive(Debug, Clone, Copy, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FixtureFlags {
    pub fixed_header: bool,
    pub fixed_footer: bool,
    pub status_bar_time_change: bool,
    pub scrollbar: bool,
    pub partial_overlap: bool,
    pub out_of_order: bool,
    pub mixed_resolution: bool,
}

impl FixtureManifest {
    pub fn load(path: &Path) -> Result<Self, String> {
        let bytes = fs::read(path).map_err(|error| format!("read {}: {error}", path.display()))?;
        let manifest: Self = serde_json::from_slice(&bytes)
            .map_err(|error| format!("parse {}: {error}", path.display()))?;
        manifest
            .validate()
            .map_err(|error| format!("invalid fixture manifest {}: {error}", path.display()))?;
        Ok(manifest)
    }

    pub fn validate(&self) -> Result<(), String> {
        if self.schema_version == 0 {
            return Err("schemaVersion must be greater than zero".into());
        }
        if self.category.trim().is_empty() {
            return Err("category must not be empty".into());
        }
        if self.sources.len() < 2 {
            return Err("at least two sources are required".into());
        }
        if self.expected_group_count == 0 {
            return Err("expectedGroupCount must be greater than zero".into());
        }
        if self.expected_order.len() != self.sources.len() {
            return Err("expectedOrder must contain one index per source".into());
        }
        let mut order_seen = vec![false; self.sources.len()];
        for &index in &self.expected_order {
            let Some(seen) = order_seen.get_mut(index) else {
                return Err(format!("expectedOrder index {index} is out of range"));
            };
            if *seen {
                return Err(format!("expectedOrder contains duplicate index {index}"));
            }
            *seen = true;
        }
        if self.expected_statuses.len() != self.sources.len() - 1 {
            return Err("expectedStatuses must contain one status per adjacent pair".into());
        }
        if self.expected_seam_hashes.len() != self.sources.len() - 1 {
            return Err("expectedSeamHashes must contain one hash per adjacent pair".into());
        }
        for hash in &self.expected_seam_hashes {
            let Some(digest) = hash.strip_prefix("sha256:") else {
                return Err(format!(
                    "expectedSeamHashes entry {hash:?} must use sha256: prefix"
                ));
            };
            if digest.len() != 64 || !digest.bytes().all(|byte| byte.is_ascii_hexdigit()) {
                return Err(format!(
                    "expectedSeamHashes entry {hash:?} is not a SHA-256 digest"
                ));
            }
        }
        let mut source_orders = vec![false; self.sources.len()];
        for source in &self.sources {
            if source.file.trim().is_empty() {
                return Err("source file must not be empty".into());
            }
            let Some(seen) = source_orders.get_mut(source.order) else {
                return Err(format!("source order {} is out of range", source.order));
            };
            if *seen {
                return Err(format!("source order {} is duplicated", source.order));
            }
            *seen = true;
        }
        if self.offset_tolerance < 0 {
            return Err("offsetTolerance must not be negative".into());
        }
        if !self.comparison_tolerance.is_finite()
            || !(0.0..=1.0).contains(&self.comparison_tolerance)
        {
            return Err("comparisonTolerance must be between zero and one".into());
        }
        if self.expected_output.trim().is_empty()
            || Path::new(&self.expected_output).is_absolute()
            || Path::new(&self.expected_output)
                .components()
                .any(|component| matches!(component, std::path::Component::ParentDir))
        {
            return Err("expectedOutput must be a relative path inside the fixture".into());
        }
        Ok(())
    }
}

/// Hash an automatic seam path using a versioned, platform-independent byte
/// encoding. The canonical payload is the UTF-8 domain tag `stitch-seam-v1`,
/// followed by a NUL byte, a little-endian `u64` point count, then each point's
/// finite IEEE-754 `f64` bit pattern as two little-endian `u64`s (`x`, `y`).
/// Signed zero is normalized so equivalent coordinates hash identically.
pub fn canonical_seam_hash(seam: &[(f64, f64)]) -> Result<String, String> {
    let mut hasher = Sha256::new();
    hasher.update(b"stitch-seam-v1\0");
    hasher.update((seam.len() as u64).to_le_bytes());
    for &(x, y) in seam {
        if !x.is_finite() || !y.is_finite() {
            return Err("automatic seam contains a non-finite coordinate".into());
        }
        let canonical_bits = |value: f64| {
            let value = if value == 0.0 { 0.0 } else { value };
            value.to_bits().to_le_bytes()
        };
        hasher.update(canonical_bits(x));
        hasher.update(canonical_bits(y));
    }
    Ok(format!("sha256:{:x}", hasher.finalize()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn manifest() -> FixtureManifest {
        FixtureManifest {
            schema_version: 1,
            category: "test".into(),
            sources: vec![
                FixtureSource {
                    file: "01.png".into(),
                    order: 0,
                    offset_y: None,
                    offset_x: None,
                },
                FixtureSource {
                    file: "02.png".into(),
                    order: 1,
                    offset_y: Some(20),
                    offset_x: Some(0),
                },
            ],
            expected_group_count: 1,
            expected_order: vec![0, 1],
            expected_statuses: vec![AlignmentStatus::Accepted],
            expected_seam_hashes: vec![
                "sha256:0000000000000000000000000000000000000000000000000000000000000000".into(),
            ],
            offset_tolerance: 2,
            expected_output: "expected/stitched.png".into(),
            comparison_tolerance: 0.001,
            flags: FixtureFlags::default(),
        }
    }

    #[test]
    fn manifest_round_trips_camel_case_schema() {
        let value = serde_json::to_value(manifest()).expect("serialize manifest");
        assert_eq!(value["expectedGroupCount"], 1);
        assert_eq!(value["sources"][1]["offsetY"], 20);
        let parsed: FixtureManifest = serde_json::from_value(value).expect("parse manifest");
        parsed.validate().expect("manifest should validate");
    }

    #[test]
    fn manifest_rejects_duplicate_order_indexes() {
        let mut value = manifest();
        value.expected_order = vec![0, 0];
        assert!(value.validate().is_err());
    }
}
