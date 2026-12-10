use anyhow::Context;
use chrono::{TimeZone, Utc};
use clap::{Parser, Subcommand, ValueEnum};
use image::{DynamicImage, GrayImage, Rgba, RgbaImage};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use tracing_subscriber::EnvFilter;

mod fixture;

use fixture::{canonical_seam_hash, FixtureManifest};
use stitch_core::alignment;
use stitch_core::analysis;
use stitch_core::floating;
use stitch_core::grouping;
use stitch_core::project;
use stitch_core::seam;
use stitch_core::types::*;
use stitch_core::video;

#[derive(Parser)]
#[command(
    name = "stitch-cli",
    version,
    about = "Cross-platform screenshot stitching engine"
)]
struct Cli {
    #[command(subcommand)]
    command: Commands,

    #[arg(long, global = true, default_value = "info")]
    log_level: String,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, ValueEnum)]
enum CliCompositionMode {
    #[value(alias = "smart")]
    SmartVertical,
    Vertical,
    Horizontal,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, ValueEnum)]
enum BaselineAction {
    Save,
    Compare,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, ValueEnum)]
enum CliExportFormat {
    Png,
    Jpeg,
    Webp,
    Pdf,
    Slices,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, ValueEnum)]
enum CliFloatingMode {
    Remove,
    KeepOne,
    Preserve,
}

impl From<CliFloatingMode> for FloatingControlMode {
    fn from(value: CliFloatingMode) -> Self {
        match value {
            CliFloatingMode::Remove => Self::RemoveRepeated,
            CliFloatingMode::KeepOne => Self::KeepOneRepresentative,
            CliFloatingMode::Preserve => Self::PreserveEverything,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, ValueEnum)]
enum CliMockupPreset {
    PhonePortrait,
    TabletLandscape,
    BrowserWindow,
    DesktopLaptop,
}

impl From<CliMockupPreset> for stitch_render::mockup::DeviceMockupPreset {
    fn from(value: CliMockupPreset) -> Self {
        match value {
            CliMockupPreset::PhonePortrait => Self::PhonePortrait,
            CliMockupPreset::TabletLandscape => Self::TabletLandscape,
            CliMockupPreset::BrowserWindow => Self::BrowserWindow,
            CliMockupPreset::DesktopLaptop => Self::DesktopLaptop,
        }
    }
}

struct RenderCommandOptions {
    format: Option<CliExportFormat>,
    quality: Option<u8>,
    max_dimension: Option<u32>,
    slice_height: Option<u32>,
    borders: bool,
    no_borders: bool,
    no_annotations: bool,
    memory_budget_mb: usize,
}

impl Default for RenderCommandOptions {
    fn default() -> Self {
        Self {
            format: None,
            quality: None,
            max_dimension: None,
            slice_height: None,
            borders: false,
            no_borders: false,
            no_annotations: false,
            memory_budget_mb: 256,
        }
    }
}

struct StitchCommandOptions<'a> {
    mode: CompositionMode,
    order: Option<&'a [usize]>,
    format: CliExportFormat,
    quality: u8,
    max_dimension: Option<u32>,
    slice_height: Option<u32>,
    floating_mode: FloatingControlMode,
    auto_order: bool,
    announce: bool,
}

struct VideoCommandOptions {
    frame_interval_ms: u64,
    min_overlap: f64,
    max_overlap: f64,
    pause_ms: u64,
    accept_review: bool,
    json: bool,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, ValueEnum)]
enum CliMockupFitMode {
    Contain,
    Cover,
    CoverTop,
}

impl From<CliMockupFitMode> for stitch_render::mockup::MockupFitMode {
    fn from(value: CliMockupFitMode) -> Self {
        match value {
            CliMockupFitMode::Contain => Self::Contain,
            CliMockupFitMode::Cover => Self::Cover,
            CliMockupFitMode::CoverTop => Self::CoverTop,
        }
    }
}

struct BenchmarkOptions<'a> {
    json: bool,
    baseline: Option<BaselineAction>,
    baseline_path: Option<&'a Path>,
    baseline_tolerance: f64,
    cancel_probe: bool,
    warmup_samples: usize,
    samples: usize,
    release_timing: bool,
    cancel_samples: usize,
    max_regression: f64,
}

impl From<CliCompositionMode> for CompositionMode {
    fn from(value: CliCompositionMode) -> Self {
        match value {
            CliCompositionMode::SmartVertical => Self::SmartVertical,
            CliCompositionMode::Vertical => Self::Vertical,
            CliCompositionMode::Horizontal => Self::Horizontal,
        }
    }
}

#[derive(Subcommand)]
enum Commands {
    Inspect {
        paths: Vec<PathBuf>,
    },
    Group {
        directory: PathBuf,
        #[arg(long)]
        output: Option<PathBuf>,
        #[arg(long)]
        json: bool,
    },
    Stitch {
        directory: PathBuf,
        #[arg(long, default_value = "result.png")]
        output: PathBuf,
        #[arg(long, value_enum, default_value = "smart-vertical")]
        mode: CliCompositionMode,
        #[arg(long, conflicts_with = "auto_order")]
        order: Option<Vec<usize>>,
        #[arg(long, value_enum, default_value = "png")]
        format: CliExportFormat,
        #[arg(long, default_value_t = 92)]
        quality: u8,
        #[arg(long)]
        max_dimension: Option<u32>,
        #[arg(long)]
        slice_height: Option<u32>,
        #[arg(long, value_enum, default_value = "remove")]
        floating_mode: CliFloatingMode,
        /// Automatically infer screenshot ordering using the visual grouping graph.
        #[arg(long, conflicts_with = "order")]
        auto_order: bool,
    },
    Benchmark {
        #[arg(default_value = "fixtures")]
        fixtures_dir: PathBuf,
        #[arg(long)]
        json: bool,
        #[arg(long, value_enum)]
        baseline: Option<BaselineAction>,
        #[arg(long)]
        baseline_path: Option<PathBuf>,
        /// Relative timing tolerance used by `--baseline compare`.
        ///
        /// Fixture runs include decoder and FFT planner warm-up, so a fairly
        /// broad default keeps the comparison useful across machines while
        /// callers can still tighten it for a dedicated benchmark host.
        #[arg(long, default_value = "0.50")]
        baseline_tolerance: f64,
        /// Also render the largest fixture with cancellation requested at the
        /// first progress tick, reporting render-side cancellation latency.
        #[arg(long)]
        cancel_probe: bool,
        /// Number of complete benchmark runs to discard before measuring.
        /// Repeated timing requires `--release-timing`.
        #[arg(long, default_value_t = 0)]
        warmup_samples: usize,
        /// Number of complete benchmark runs to measure. Repeated timing
        /// requires `--release-timing`.
        #[arg(long, default_value_t = 1)]
        samples: usize,
        /// Require an optimized binary and enable the warmed statistical
        /// timing contract. Invoke the CLI through `cargo run --release`.
        #[arg(long)]
        release_timing: bool,
        /// Number of cancellation probes to measure after cancellation
        /// warm-up. Repeated probes require `--release-timing`.
        #[arg(long, default_value_t = 1)]
        cancel_samples: usize,
        /// One-sided timing/RSS regression allowance used when comparing a
        /// warmed baseline. The comparison remains advisory in CI.
        #[arg(long, default_value = "0.10")]
        max_regression: f64,
    },
    Compare {
        actual: PathBuf,
        expected: PathBuf,
        #[arg(long, default_value = "0.001")]
        tolerance: f64,
    },
    Align {
        above: PathBuf,
        below: PathBuf,
        #[arg(long)]
        json: bool,
        #[arg(long, value_name = "DIR")]
        dump: Option<PathBuf>,
    },
    /// Sweep alignment parameters for a representative image pair.
    Sweep {
        above: PathBuf,
        below: PathBuf,
        #[arg(long, value_delimiter = ',', default_value = "0.10,0.20,0.30")]
        min_overlap: Vec<f64>,
        #[arg(long, value_delimiter = ',', default_value = "0.55,0.70,0.85")]
        confidence: Vec<f64>,
        #[arg(long, value_delimiter = ',', default_value = "4,8,16")]
        max_horizontal_shift: Vec<i32>,
        #[arg(long)]
        json: bool,
    },
    Render {
        project_dir: PathBuf,
        #[arg(long, default_value = "export.png")]
        output: PathBuf,
        #[arg(long, value_enum)]
        format: Option<CliExportFormat>,
        #[arg(long)]
        quality: Option<u8>,
        #[arg(long)]
        max_dimension: Option<u32>,
        #[arg(long)]
        slice_height: Option<u32>,
        #[arg(long, conflicts_with = "no_borders")]
        borders: bool,
        #[arg(long, conflicts_with = "borders")]
        no_borders: bool,
        #[arg(long)]
        no_annotations: bool,
        #[arg(long, default_value_t = 256)]
        memory_budget_mb: usize,
    },
    Mockup {
        #[arg(long)]
        input: PathBuf,
        #[arg(long, value_enum)]
        preset: CliMockupPreset,
        #[arg(long)]
        output: PathBuf,
        #[arg(long, value_enum, default_value = "cover-top")]
        fit: CliMockupFitMode,
        #[arg(long)]
        no_annotations: bool,
        #[arg(long, default_value_t = 256)]
        memory_budget_mb: usize,
        #[arg(long)]
        json: bool,
    },
    /// Inspect ordered decoded recording frames for keyframes, scroll direction, and pauses.
    Video {
        frames_dir: PathBuf,
        #[arg(long, default_value_t = 100)]
        frame_interval_ms: u64,
        #[arg(long, default_value = "0.35")]
        min_overlap: f64,
        #[arg(long, default_value = "0.90")]
        max_overlap: f64,
        #[arg(long, default_value_t = 500)]
        pause_ms: u64,
        #[arg(long)]
        accept_review: bool,
        #[arg(long)]
        json: bool,
    },
    Project {
        #[command(subcommand)]
        cmd: ProjectCommand,
    },
}

#[derive(Subcommand)]
enum ProjectCommand {
    Create {
        paths: Vec<PathBuf>,
        #[arg(long)]
        output: Option<PathBuf>,
    },
    Analyze {
        path: PathBuf,
        #[arg(long)]
        json: bool,
    },
    Load {
        path: PathBuf,
    },
    Validate {
        path: PathBuf,
    },
    Recover {
        path: PathBuf,
    },
    Info {
        path: PathBuf,
    },
}

fn main() -> Result<(), anyhow::Error> {
    let cli = Cli::parse();

    let filter = match cli.log_level.as_str() {
        "debug" => EnvFilter::new("debug"),
        "warn" => EnvFilter::new("warn"),
        "error" => EnvFilter::new("error"),
        _ => EnvFilter::new("info"),
    };
    tracing_subscriber::fmt()
        .with_writer(std::io::stderr)
        .with_env_filter(filter)
        .init();

    match cli.command {
        Commands::Inspect { paths } => cmd_inspect(&paths),
        Commands::Group {
            directory,
            output,
            json,
        } => cmd_group(&directory, output.as_deref(), json),
        Commands::Stitch {
            directory,
            output,
            mode,
            order,
            format,
            quality,
            max_dimension,
            slice_height,
            floating_mode,
            auto_order,
        } => cmd_stitch_project_with_options(
            &directory,
            &output,
            StitchCommandOptions {
                mode: mode.into(),
                order: order.as_deref(),
                format,
                quality,
                max_dimension,
                slice_height,
                floating_mode: floating_mode.into(),
                auto_order,
                announce: true,
            },
        ),
        Commands::Benchmark {
            fixtures_dir,
            json,
            baseline,
            baseline_path,
            baseline_tolerance,
            cancel_probe,
            warmup_samples,
            samples,
            release_timing,
            cancel_samples,
            max_regression,
        } => cmd_benchmark(
            &fixtures_dir,
            BenchmarkOptions {
                json,
                baseline,
                baseline_path: baseline_path.as_deref(),
                baseline_tolerance,
                cancel_probe,
                warmup_samples,
                samples,
                release_timing,
                cancel_samples,
                max_regression,
            },
        ),
        Commands::Compare {
            actual,
            expected,
            tolerance,
        } => cmd_compare(&actual, &expected, tolerance),
        Commands::Align {
            above,
            below,
            json,
            dump,
        } => cmd_align(&above, &below, json, dump.as_deref()),
        Commands::Sweep {
            above,
            below,
            min_overlap,
            confidence,
            max_horizontal_shift,
            json,
        } => cmd_sweep(
            &above,
            &below,
            &min_overlap,
            &confidence,
            &max_horizontal_shift,
            json,
        ),
        Commands::Render {
            project_dir,
            output,
            format,
            quality,
            max_dimension,
            slice_height,
            borders,
            no_borders,
            no_annotations,
            memory_budget_mb,
        } => cmd_render(
            &project_dir,
            &output,
            &RenderCommandOptions {
                format,
                quality,
                max_dimension,
                slice_height,
                borders,
                no_borders,
                no_annotations,
                memory_budget_mb,
            },
        ),
        Commands::Mockup {
            input,
            preset,
            output,
            fit,
            no_annotations,
            memory_budget_mb,
            json,
        } => cmd_mockup(
            &input,
            preset.into(),
            &output,
            fit.into(),
            !no_annotations,
            memory_budget_mb,
            json,
        ),
        Commands::Video {
            frames_dir,
            frame_interval_ms,
            min_overlap,
            max_overlap,
            pause_ms,
            accept_review,
            json,
        } => cmd_video(
            &frames_dir,
            &VideoCommandOptions {
                frame_interval_ms,
                min_overlap,
                max_overlap,
                pause_ms,
                accept_review,
                json,
            },
        ),
        Commands::Project { cmd } => match cmd {
            ProjectCommand::Create { paths, output } => {
                cmd_project_create(&paths, output.as_deref())
            }
            ProjectCommand::Analyze { path, json } => cmd_project_analyze(&path, json),
            ProjectCommand::Load { path } => cmd_project_load(&path),
            ProjectCommand::Validate { path } => cmd_project_validate(&path),
            ProjectCommand::Recover { path } => cmd_project_recover(&path),
            ProjectCommand::Info { path } => cmd_project_info(&path),
        },
    }
}

fn cmd_inspect(paths: &[PathBuf]) -> Result<(), anyhow::Error> {
    for path in paths {
        if !path.exists() {
            println!("{}: NOT FOUND", path.display());
            continue;
        }
        match stitch_formats::decode_image_with_metadata(path) {
            Ok(decoded) => {
                let img = &decoded.image;
                let metadata = &decoded.metadata;
                println!("{}", path.display());
                println!("  dimensions: {}x{}", img.width(), img.height());
                println!("  color type: {:?}", img.color());
                println!(
                    "  file size:  {} bytes",
                    std::fs::metadata(path).map(|m| m.len()).unwrap_or(0)
                );

                let gray = img.to_luma8();
                let mut min_val = 255u8;
                let mut max_val = 0u8;
                let mut sum = 0u64;
                for p in gray.pixels() {
                    let v = p.0[0];
                    min_val = min_val.min(v);
                    max_val = max_val.max(v);
                    sum += v as u64;
                }
                let mean = sum as f64 / (img.width() * img.height()) as f64;
                println!(
                    "  luminance:  min={} max={} mean={:.1}",
                    min_val, max_val, mean
                );
                println!("  mime type:  {}", metadata.mime_type);
                println!("  orientation: {}", metadata.orientation);
                println!(
                    "  capturedAtUtc: {}",
                    metadata
                        .captured_at_utc
                        .map(|value| value.to_rfc3339())
                        .unwrap_or_else(|| "unknown".into())
                );
            }
            Err(stitch_formats::FormatError::UnsupportedFormat(message)) => {
                println!("{}", path.display());
                if let Ok(probed) = stitch_formats::probe_image_metadata(path) {
                    println!("  dimensions: {}x{}", probed.width, probed.height);
                    println!("  mime type:  {}", probed.mime_type);
                }
                println!("  status:     UNSUPPORTED ({message})");
            }
            Err(e) => println!("{}: ERROR {}", path.display(), e),
        }
        println!();
    }
    Ok(())
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct CliGroupEntry {
    source_indices: Vec<usize>,
    paths: Vec<String>,
    confidence: f64,
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct CliGroupReport {
    image_count: usize,
    paths: Vec<String>,
    groups: Vec<CliGroupEntry>,
    ungrouped: Vec<usize>,
    ungrouped_paths: Vec<String>,
    pair_evidence: Vec<grouping::PairEvidence>,
}

fn cmd_group(directory: &Path, output: Option<&Path>, json: bool) -> Result<(), anyhow::Error> {
    let image_paths = collect_image_paths(directory)?;

    if image_paths.is_empty() {
        if json {
            let empty = CliGroupReport {
                image_count: 0,
                paths: Vec::new(),
                groups: Vec::new(),
                ungrouped: Vec::new(),
                ungrouped_paths: Vec::new(),
                pair_evidence: Vec::new(),
            };
            println!("{}", serde_json::to_string_pretty(&empty)?);
        } else {
            println!("No images found in {}", directory.display());
        }
        return Ok(());
    }

    let sources = image_paths
        .iter()
        .map(|path| {
            let decoded = stitch_formats::decode_image_with_metadata(path).map_err(|error| {
                anyhow::anyhow!("failed to inspect {}: {error}", path.display())
            })?;
            Ok(SourceAsset {
                id: uuid::Uuid::new_v4(),
                content_hash: String::new(),
                local_path: path.to_string_lossy().into(),
                original_reference: None,
                captured_at_utc: decoded.metadata.captured_at_utc,
                width: decoded.image.width(),
                height: decoded.image.height(),
                orientation: decoded.metadata.orientation,
                mime_type: decoded.metadata.mime_type,
                source_platform: "cli".into(),
            })
        })
        .collect::<Result<Vec<_>, anyhow::Error>>()?;

    let grouping_result = grouping::group_screenshots_detailed(&sources, &image_paths);
    let groups: Vec<Vec<usize>> = grouping_result
        .groups
        .iter()
        .map(|group| group.source_indices.clone())
        .collect();

    if let Some(output_path) = output {
        let serializable_groups: Vec<Vec<String>> = groups
            .iter()
            .map(|group| {
                group
                    .iter()
                    .map(|&index| image_paths[index].to_string_lossy().into_owned())
                    .collect()
            })
            .collect();
        let data = serde_json::to_vec_pretty(&serializable_groups)?;
        std::fs::write(output_path, data)?;
    }

    if json {
        let report = CliGroupReport {
            image_count: sources.len(),
            paths: image_paths
                .iter()
                .map(|path| path.to_string_lossy().into_owned())
                .collect(),
            groups: grouping_result
                .groups
                .iter()
                .map(|group| CliGroupEntry {
                    source_indices: group.source_indices.clone(),
                    paths: group
                        .source_indices
                        .iter()
                        .map(|&index| image_paths[index].to_string_lossy().into_owned())
                        .collect(),
                    confidence: group.confidence,
                })
                .collect(),
            ungrouped: grouping_result.ungrouped.clone(),
            ungrouped_paths: grouping_result
                .ungrouped
                .iter()
                .map(|&index| image_paths[index].to_string_lossy().into_owned())
                .collect(),
            pair_evidence: grouping_result.pair_evidence,
        };
        println!("{}", serde_json::to_string_pretty(&report)?);
        return Ok(());
    }

    println!("Found {} images in {} groups", sources.len(), groups.len());
    for (g_idx, group) in groups.iter().enumerate() {
        println!("\nGroup {} ({} images):", g_idx + 1, group.len());
        for &idx in group {
            println!("  {}", image_paths[idx].display());
        }
    }
    if !grouping_result.ungrouped.is_empty() {
        println!("\nUngrouped ({}):", grouping_result.ungrouped.len());
        for &idx in &grouping_result.ungrouped {
            println!("  {}", image_paths[idx].display());
        }
    }

    Ok(())
}

fn resolve_export_format(
    format: CliExportFormat,
    quality: u8,
) -> Result<ExportFormat, anyhow::Error> {
    match format {
        CliExportFormat::Png => Ok(ExportFormat::Png),
        CliExportFormat::Jpeg => {
            if !(1..=100).contains(&quality) {
                anyhow::bail!("--quality must be between 1 and 100");
            }
            Ok(ExportFormat::Jpeg(quality))
        }
        CliExportFormat::Webp => Ok(ExportFormat::Webp),
        CliExportFormat::Pdf => Ok(ExportFormat::Pdf),
        CliExportFormat::Slices => Ok(ExportFormat::SlicedPng),
    }
}

fn cmd_stitch_project_silent(
    directory: &Path,
    output: &Path,
    mode: CompositionMode,
    order: Option<&[usize]>,
) -> Result<(), anyhow::Error> {
    cmd_stitch_project_with_options(
        directory,
        output,
        StitchCommandOptions {
            mode,
            order,
            format: CliExportFormat::Png,
            quality: 92,
            max_dimension: None,
            slice_height: None,
            floating_mode: FloatingControlMode::RemoveRepeated,
            auto_order: false,
            announce: false,
        },
    )
}

fn cmd_stitch_project_with_options(
    directory: &Path,
    output: &Path,
    options: StitchCommandOptions<'_>,
) -> Result<(), anyhow::Error> {
    if options.max_dimension == Some(0) {
        anyhow::bail!("--max-dimension must be greater than zero");
    }
    if options.slice_height == Some(0) {
        anyhow::bail!("--slice-height must be greater than zero");
    }
    let export_format = resolve_export_format(options.format, options.quality)?;

    let mut image_paths = collect_image_paths(directory)?;
    image_paths.retain(|path| !same_file_path(path, output));
    if image_paths.len() < 2 {
        anyhow::bail!("Need at least 2 images, found {}", image_paths.len());
    }
    if let Some(order) = options.order {
        image_paths = reorder_paths(&image_paths, order)?;
    }

    let (mut document, mut images) = transient_document(&image_paths, options.mode)?;
    if options.auto_order && options.order.is_none() {
        let inferred = infer_auto_order(&document.sources, &image_paths);
        let reordered_sources: Vec<SourceAsset> = inferred
            .iter()
            .map(|&idx| document.sources[idx].clone())
            .collect();
        let reordered_images: Vec<DynamicImage> =
            inferred.iter().map(|&idx| images[idx].clone()).collect();
        document.sources = reordered_sources;
        images = reordered_images;
        document.rebuild_source_placements();
    }

    document.floating_control_mode = options.floating_mode;
    document.export_settings.format = export_format;
    document.export_settings.max_dimension = options.max_dimension;
    document.export_settings.slice_height = options.slice_height;

    if options.mode == CompositionMode::SmartVertical {
        document.stitches = analyze_transient_stitches(&document.sources, &images)?;
        document.rebuild_source_placements();
    }

    let composite_options = stitch_render::CompositeOptions {
        enable_annotations: true,
        enable_seams: true,
        enable_floating_removal: true,
        ..stitch_render::CompositeOptions::default()
    };
    stitch_render::tiled_canvas::render_to_file(
        Path::new("."),
        &document,
        output,
        &composite_options,
    )
    .map_err(|error| anyhow::anyhow!("render: {error}"))?;
    if options.announce {
        println!(
            "Stitched {} images via transient project ({:?}, {:?}) to {}",
            document.sources.len(),
            options.mode,
            document.export_settings.format,
            output.display()
        );
    }
    Ok(())
}

fn infer_auto_order(sources: &[SourceAsset], image_paths: &[PathBuf]) -> Vec<usize> {
    let result = grouping::group_screenshots_detailed(sources, image_paths);
    if result.groups.is_empty() {
        eprintln!(
            "Warning: --auto-order found no visual sequence groups; falling back to timestamp order"
        );
        return grouping::time_based_sort(sources);
    }
    let mut order = Vec::with_capacity(sources.len());
    let mut seen = vec![false; sources.len()];
    let mut groups = result.groups;
    groups.sort_by(|left, right| {
        right
            .source_indices
            .len()
            .cmp(&left.source_indices.len())
            .then_with(|| right.confidence.total_cmp(&left.confidence))
    });
    for group in groups {
        for idx in group.source_indices {
            if idx < seen.len() && !seen[idx] {
                seen[idx] = true;
                order.push(idx);
            }
        }
    }
    for idx in grouping::time_based_sort(sources) {
        if !seen[idx] {
            seen[idx] = true;
            order.push(idx);
        }
    }
    order
}

fn canonicalize_best_effort(path: &Path) -> PathBuf {
    if let Ok(canonical) = std::fs::canonicalize(path) {
        return canonical;
    }
    if let (Some(parent), Some(file_name)) = (path.parent(), path.file_name()) {
        let base = if parent.as_os_str().is_empty() {
            Path::new(".")
        } else {
            parent
        };
        if let Ok(canonical_parent) = std::fs::canonicalize(base) {
            return canonical_parent.join(file_name);
        }
    }
    path.to_path_buf()
}

fn same_file_path(left: &Path, right: &Path) -> bool {
    left == right || canonicalize_best_effort(left) == canonicalize_best_effort(right)
}

fn transient_document(
    image_paths: &[PathBuf],
    mode: CompositionMode,
) -> Result<(ProjectDocument, Vec<DynamicImage>), anyhow::Error> {
    let mut document = ProjectDocument::empty();
    document.composition_mode = mode;
    let mut images = Vec::with_capacity(image_paths.len());
    for (index, path) in image_paths.iter().enumerate() {
        let decoded = stitch_formats::decode_image_with_metadata(path)
            .map_err(|error| anyhow::anyhow!("failed to decode {}: {error}", path.display()))?;
        let canonical = path
            .canonicalize()
            .map_err(|error| anyhow::anyhow!("canonicalize {}: {error}", path.display()))?;
        let source = SourceAsset {
            id: uuid::Uuid::from_u128((index + 1) as u128),
            content_hash: String::new(),
            local_path: canonical.to_string_lossy().into_owned(),
            original_reference: Some(path.to_string_lossy().into_owned()),
            captured_at_utc: decoded.metadata.captured_at_utc,
            width: decoded.image.width(),
            height: decoded.image.height(),
            orientation: decoded.metadata.orientation,
            mime_type: decoded.metadata.mime_type,
            source_platform: "cli".into(),
        };
        document.sources.push(source);
        images.push(decoded.image);
    }
    document.rebuild_source_placements();
    Ok((document, images))
}

fn analyze_transient_stitches(
    sources: &[SourceAsset],
    images: &[DynamicImage],
) -> Result<Vec<Stitch>, anyhow::Error> {
    let mut stitches = Vec::with_capacity(images.len().saturating_sub(1));
    for (index, pair) in images.windows(2).enumerate() {
        let alignment = alignment::align_pair(&pair[0], &pair[1], &AlignmentOptions::default())
            .map_err(|error| anyhow::anyhow!("pair {} alignment failed: {error}", index + 1))?;
        if alignment.status.is_rejected() {
            anyhow::bail!(
                "pair {} was rejected ({:?}); refusing to create a composite",
                index + 1,
                alignment.status
            );
        }

        let above_luma = pair[0].to_luma8();
        let below_luma = pair[1].to_luma8();
        let automatic_seam = if alignment.status == AlignmentStatus::Accepted {
            seam::compute_auto_seam_path(
                &above_luma,
                &below_luma,
                alignment.offset_y,
                alignment.offset_x,
            )
        } else {
            Vec::new()
        };
        let detected_masks = if alignment.status == AlignmentStatus::Accepted {
            let masks = floating::classify_tiles(
                &above_luma,
                &below_luma,
                alignment.offset_y,
                alignment.offset_x,
                32,
            );
            floating::expand_masks_edge_aware(&masks, &above_luma, 32)
        } else {
            Vec::new()
        };
        let mut stitch = analysis::merge_analyzed_stitch(
            None,
            sources[index].id,
            sources[index + 1].id,
            alignment,
            automatic_seam,
            detected_masks,
        );
        // CLI smart stitching historically composites reviewable matches. Keep
        // that behavior while still refusing hard alignment rejections.
        stitch.enabled = true;
        stitches.push(stitch);
    }
    Ok(stitches)
}

fn collect_image_paths(directory: &Path) -> Result<Vec<PathBuf>, anyhow::Error> {
    if !directory.is_dir() {
        anyhow::bail!("{} is not a directory", directory.display());
    }

    let mut paths = Vec::new();
    let mut skipped = Vec::new();
    for entry in std::fs::read_dir(directory)? {
        let path = entry?.path();
        if !path.is_file() {
            continue;
        }
        if is_decodable_image_path(&path) {
            paths.push(path);
        } else if is_unsupported_container_path(&path) {
            skipped.push(path);
        }
    }
    skipped.sort();
    for path in skipped {
        eprintln!(
            "Skipping unsupported image {} (no native decoder in this build)",
            path.display()
        );
    }
    paths.sort();
    Ok(paths)
}

fn is_decodable_image_path(path: &Path) -> bool {
    path.extension()
        .and_then(|extension| extension.to_str())
        .is_some_and(|extension| {
            matches!(
                extension.to_ascii_lowercase().as_str(),
                "png" | "jpg" | "jpeg" | "webp"
            )
        })
}

fn is_unsupported_container_path(path: &Path) -> bool {
    path.extension()
        .and_then(|extension| extension.to_str())
        .is_some_and(|extension| {
            matches!(
                extension.to_ascii_lowercase().as_str(),
                "avif" | "heic" | "heif"
            )
        })
}

fn reorder_paths(paths: &[PathBuf], order: &[usize]) -> Result<Vec<PathBuf>, anyhow::Error> {
    if order.len() != paths.len() {
        anyhow::bail!(
            "--order must contain exactly {} indexes, received {}",
            paths.len(),
            order.len()
        );
    }

    let mut seen = vec![false; paths.len()];
    let mut reordered = Vec::with_capacity(paths.len());
    for &index in order {
        if index >= paths.len() {
            anyhow::bail!("--order index {index} is out of range");
        }
        if seen[index] {
            anyhow::bail!("--order contains duplicate index {index}");
        }
        seen[index] = true;
        reordered.push(paths[index].clone());
    }
    Ok(reordered)
}

const CURRENT_BENCHMARK_SCHEMA_VERSION: u32 = 2;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct BenchmarkCategoryResult {
    category: String,
    source_count: usize,
    group_count: usize,
    expected_group_count: usize,
    group_order: Vec<Vec<usize>>,
    statuses: Vec<AlignmentStatus>,
    offsets_y: Vec<i32>,
    seam_hashes: Vec<String>,
    decode_millis: f64,
    grouping_millis: f64,
    alignment_millis: f64,
    stitch_millis: f64,
    total_millis: f64,
    expected_match: bool,
    /// Process-wide RSS high-water growth attributed to this category
    /// (VmHWM delta in KiB). Monotonic across categories; None off Linux.
    #[serde(default)]
    rss_high_water_delta_kib: Option<u64>,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct BenchmarkMetricStats {
    sample_count: usize,
    median_millis: f64,
    p90_millis: f64,
    p95_millis: f64,
    mad_millis: f64,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct BenchmarkCategoryTiming {
    category: String,
    decode: BenchmarkMetricStats,
    grouping: BenchmarkMetricStats,
    alignment: BenchmarkMetricStats,
    stitch: BenchmarkMetricStats,
    total: BenchmarkMetricStats,
    /// Maximum observed process-wide VmHWM increase while this category ran.
    /// VmHWM is monotonic for a process, so this is a diagnostic high-water
    /// delta, not an isolated per-category allocation measurement.
    rss_high_water_delta_kib: Option<u64>,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct BenchmarkMetadata {
    profile: String,
    operating_system: String,
    architecture: String,
    rust_toolchain: String,
    parallelism: String,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct BenchmarkTimingReport {
    metadata: BenchmarkMetadata,
    warmup_samples: usize,
    measured_samples: usize,
    /// Wall-clock duration for the full command, including discarded warm-up
    /// runs and cancellation probes. Stage statistics below exclude those
    /// unrelated control phases.
    wall_clock_millis: f64,
    total: BenchmarkMetricStats,
    categories: Vec<BenchmarkCategoryTiming>,
    /// Process-wide VmHWM after all benchmark samples, in KiB.
    peak_rss_kib: Option<u64>,
    /// Process-wide VmHWM increase from the first measured RSS snapshot, in
    /// KiB. Warm-up allocations are intentionally included in this process
    /// lifetime value and are not misrepresented as per-sample allocations.
    peak_rss_delta_kib: Option<u64>,
    cancellation: Option<BenchmarkMetricStats>,
    cancellation_probe_category: Option<String>,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct BenchmarkReport {
    /// Version 1 is the historical single-run report. Version 2 adds the
    /// explicit warmed timing summary; old reports remain readable because
    /// benchmark artifacts are diagnostics, not project documents.
    #[serde(default = "default_benchmark_schema_version")]
    benchmark_schema_version: u32,
    fixture_count: usize,
    category_count: usize,
    total_millis: f64,
    categories: Vec<BenchmarkCategoryResult>,
    /// RSS immediately before the benchmark started (VmRSS, KiB).
    #[serde(default)]
    baseline_rss_kib: Option<u64>,
    /// Process peak RSS over the whole benchmark run (VmHWM, KiB).
    #[serde(default)]
    peak_rss_kib: Option<u64>,
    /// Render-side cancellation latency measured by `--cancel-probe`.
    #[serde(default)]
    cancellation_latency_millis: Option<f64>,
    /// Fixture category the cancellation probe ran against.
    #[serde(default)]
    cancellation_probe_category: Option<String>,
    /// Present for both one-run diagnostics and warmed release evidence. A
    /// one-run debug report is intentionally labelled as such and is not a
    /// release performance claim.
    #[serde(default)]
    timing: Option<BenchmarkTimingReport>,
}

fn default_benchmark_schema_version() -> u32 {
    1
}

/// Current resident set size in KiB, from `/proc/self/status` on Linux.
fn current_rss_kib() -> Option<u64> {
    rss_status_field("VmRSS")
}

/// Peak resident set size (high-water mark) in KiB, from `/proc/self/status`.
fn peak_rss_kib() -> Option<u64> {
    rss_status_field("VmHWM")
}

fn rss_status_field(field: &str) -> Option<u64> {
    let status = std::fs::read_to_string("/proc/self/status").ok()?;
    let prefix = format!("{field}:");
    for line in status.lines() {
        if let Some(value) = line.strip_prefix(&prefix) {
            return value
                .trim()
                .strip_suffix("kB")
                .and_then(|value| value.trim().parse().ok());
        }
    }
    None
}

fn run_benchmark_once(fixtures_dir: &Path) -> Result<BenchmarkReport, anyhow::Error> {
    if !fixtures_dir.is_dir() {
        anyhow::bail!("Fixtures directory not found: {}", fixtures_dir.display());
    }

    let benchmark_start = std::time::Instant::now();
    let baseline_rss = current_rss_kib();
    let manifests = discover_manifests(fixtures_dir)?;
    if manifests.is_empty() {
        anyhow::bail!(
            "No fixture manifests found below {}; generate fixtures before benchmarking",
            fixtures_dir.display()
        );
    }

    let mut cancellation_probe: Option<(String, f64)> = None;
    let mut categories = Vec::with_capacity(manifests.len());
    for (category_path, manifest_path) in manifests {
        let category_start = std::time::Instant::now();
        let hwm_before = peak_rss_kib();
        let manifest =
            FixtureManifest::load(&manifest_path).map_err(|error| anyhow::anyhow!("{error}"))?;
        let fixture_dir = manifest_path.parent().ok_or_else(|| {
            anyhow::anyhow!("manifest has no parent: {}", manifest_path.display())
        })?;
        let paths: Vec<PathBuf> = manifest
            .sources
            .iter()
            .map(|source| fixture_dir.join(&source.file))
            .collect();
        for path in &paths {
            if !path.is_file() {
                anyhow::bail!("fixture source is missing: {}", path.display());
            }
        }

        let decode_start = std::time::Instant::now();
        let images = paths
            .iter()
            .map(|path| {
                stitch_formats::decode_image(path).map_err(|error| {
                    anyhow::anyhow!("failed to decode fixture {}: {error}", path.display())
                })
            })
            .collect::<Result<Vec<_>, _>>()?;
        let decode_millis = decode_start.elapsed().as_secs_f64() * 1000.0;

        let sources = manifest
            .sources
            .iter()
            .zip(&images)
            .enumerate()
            .map(|(index, (source, image))| SourceAsset {
                id: uuid::Uuid::from_u128((index + 1) as u128),
                content_hash: format!("sha256:{:032x}", index + 1),
                local_path: paths[index].to_string_lossy().into_owned(),
                original_reference: None,
                captured_at_utc: Utc.timestamp_opt(source.order as i64, 0).single(),
                width: image.width(),
                height: image.height(),
                orientation: 1,
                mime_type: "image/png".into(),
                source_platform: "fixture".into(),
            })
            .collect::<Vec<_>>();

        let grouping_start = std::time::Instant::now();
        let grouping_result = grouping::group_screenshots_detailed(&sources, &paths);
        let grouping_millis = grouping_start.elapsed().as_secs_f64() * 1000.0;
        let group_order: Vec<Vec<usize>> = grouping_result
            .groups
            .iter()
            .map(|group| group.source_indices.clone())
            .collect();
        if !grouping_result.ungrouped.is_empty() {
            anyhow::bail!(
                "fixture {} left sources ungrouped: {:?}",
                manifest.category,
                grouping_result.ungrouped
            );
        }
        if grouping_result.groups.len() != manifest.expected_group_count {
            anyhow::bail!(
                "fixture {} expected {} groups, found {}",
                manifest.category,
                manifest.expected_group_count,
                grouping_result.groups.len()
            );
        }
        if group_order.first() != Some(&manifest.expected_order) {
            anyhow::bail!(
                "fixture {} expected order {:?}, found {:?}",
                manifest.category,
                manifest.expected_order,
                group_order.first()
            );
        }

        let alignment_start = std::time::Instant::now();
        let options = AlignmentOptions::default();
        let mut statuses = Vec::with_capacity(manifest.expected_order.len() - 1);
        let mut offsets_y = Vec::with_capacity(manifest.expected_order.len() - 1);
        let mut seam_hashes = Vec::with_capacity(manifest.expected_order.len() - 1);
        for pair in manifest.expected_order.windows(2) {
            let result = alignment::align_pair(&images[pair[0]], &images[pair[1]], &options)
                .map_err(|error| {
                    anyhow::anyhow!("alignment failed in {}: {error}", manifest.category)
                })?;
            let pair_index = statuses.len();
            if result.status != manifest.expected_statuses[pair_index] {
                anyhow::bail!(
                    "fixture {} pair {} expected status {:?}, found {:?}",
                    manifest.category,
                    pair_index + 1,
                    manifest.expected_statuses[pair_index],
                    result.status
                );
            }
            let expected_offset = manifest.sources[pair[1]].offset_y.unwrap_or_default();
            if (result.offset_y - expected_offset).abs() > manifest.offset_tolerance {
                anyhow::bail!(
                    "fixture {} pair {} expected offsetY {} +/- {}, found {}",
                    manifest.category,
                    pair_index + 1,
                    expected_offset,
                    manifest.offset_tolerance,
                    result.offset_y
                );
            }
            statuses.push(result.status);
            offsets_y.push(result.offset_y);
            let seam = if result.status == AlignmentStatus::Accepted {
                seam::compute_auto_seam_path(
                    &images[pair[0]].to_luma8(),
                    &images[pair[1]].to_luma8(),
                    result.offset_y,
                    result.offset_x,
                )
            } else {
                Vec::new()
            };
            let seam_hash = canonical_seam_hash(&seam).map_err(|error| {
                anyhow::anyhow!(
                    "fixture {} pair {} seam hash failed: {error}",
                    manifest.category,
                    pair_index + 1
                )
            })?;
            if seam_hash != manifest.expected_seam_hashes[pair_index] {
                anyhow::bail!(
                    "fixture {} pair {} expected seam hash {}, found {}",
                    manifest.category,
                    pair_index + 1,
                    manifest.expected_seam_hashes[pair_index],
                    seam_hash
                );
            }
            seam_hashes.push(seam_hash);
        }
        let alignment_millis = alignment_start.elapsed().as_secs_f64() * 1000.0;

        let stitch_start = std::time::Instant::now();
        let temporary = tempfile::tempdir().context("create benchmark output directory")?;
        let actual = temporary.path().join("stitched.png");
        cmd_stitch_project_silent(
            fixture_dir,
            &actual,
            CompositionMode::SmartVertical,
            Some(&manifest.expected_order),
        )?;
        let expected = fixture_dir.join(&manifest.expected_output);
        cmd_compare_quiet(&actual, &expected, manifest.comparison_tolerance).map_err(|error| {
            anyhow::anyhow!(
                "fixture {} stitched output mismatch: {error}",
                manifest.category
            )
        })?;
        let stitch_millis = stitch_start.elapsed().as_secs_f64() * 1000.0;
        let total_millis = category_start.elapsed().as_secs_f64() * 1000.0;
        let rss_high_water_delta_kib = match (peak_rss_kib(), hwm_before) {
            (Some(after), Some(before)) => Some(after.saturating_sub(before)),
            _ => None,
        };
        // Remember the most source-heavy category for the cancellation probe.
        if cancellation_probe
            .as_ref()
            .is_none_or(|(_, count)| paths.len() > *count as usize)
        {
            cancellation_probe = Some((category_path.clone(), paths.len() as f64));
        }
        categories.push(BenchmarkCategoryResult {
            category: category_path,
            source_count: paths.len(),
            group_count: grouping_result.groups.len(),
            expected_group_count: manifest.expected_group_count,
            group_order,
            statuses,
            offsets_y,
            seam_hashes,
            decode_millis,
            grouping_millis,
            alignment_millis,
            stitch_millis,
            total_millis,
            expected_match: true,
            rss_high_water_delta_kib,
        });
    }

    let peak_rss = peak_rss_kib();
    let cancellation_probe_category = cancellation_probe.map(|(category, _)| category);

    let report = BenchmarkReport {
        benchmark_schema_version: CURRENT_BENCHMARK_SCHEMA_VERSION,
        fixture_count: categories
            .iter()
            .map(|category| category.source_count)
            .sum(),
        category_count: categories.len(),
        total_millis: benchmark_start.elapsed().as_secs_f64() * 1000.0,
        categories,
        baseline_rss_kib: baseline_rss,
        peak_rss_kib: peak_rss,
        cancellation_latency_millis: None,
        cancellation_probe_category,
        timing: None,
    };
    Ok(report)
}

fn cmd_benchmark(fixtures_dir: &Path, options: BenchmarkOptions<'_>) -> Result<(), anyhow::Error> {
    validate_benchmark_options(
        options.baseline_tolerance,
        options.warmup_samples,
        options.samples,
        options.release_timing,
        options.cancel_probe,
        options.cancel_samples,
        options.max_regression,
    )?;

    let benchmark_start = std::time::Instant::now();
    for _ in 0..options.warmup_samples {
        run_benchmark_once(fixtures_dir)?;
    }

    let mut runs = Vec::with_capacity(options.samples);
    for _ in 0..options.samples {
        runs.push(run_benchmark_once(fixtures_dir)?);
    }

    let cancellation_category = runs
        .first()
        .and_then(|run| run.cancellation_probe_category.clone());
    let cancellation_latencies = if options.cancel_probe {
        let category = cancellation_category
            .as_deref()
            .context("no fixture category available for the cancellation probe")?;
        for _ in 0..options.warmup_samples {
            run_cancellation_probe(fixtures_dir, category)?;
        }
        let mut latencies = Vec::with_capacity(options.cancel_samples);
        for _ in 0..options.cancel_samples {
            latencies.push(run_cancellation_probe(fixtures_dir, category)?);
        }
        Some(latencies)
    } else {
        None
    };

    let profile = if options.release_timing {
        "release"
    } else if cfg!(debug_assertions) {
        "debug"
    } else {
        "release-unprofiled"
    };
    let report = aggregate_benchmark_runs(
        &runs,
        options.warmup_samples,
        profile,
        cancellation_latencies.as_deref().unwrap_or(&[]),
        benchmark_start.elapsed().as_secs_f64() * 1000.0,
    )?;
    let baseline_file = options
        .baseline_path
        .map(PathBuf::from)
        .unwrap_or_else(|| fixtures_dir.join("benchmark-baseline.json"));
    if let Some(action) = options.baseline {
        match action {
            BaselineAction::Save => {
                atomic_write_json(&baseline_file, &report)?;
                eprintln!("Saved benchmark baseline to {}", baseline_file.display());
            }
            BaselineAction::Compare => {
                let bytes = std::fs::read(&baseline_file).map_err(|error| {
                    anyhow::anyhow!(
                        "read benchmark baseline {}: {error}",
                        baseline_file.display()
                    )
                })?;
                let expected: BenchmarkReport =
                    serde_json::from_slice(&bytes).map_err(|error| {
                        anyhow::anyhow!(
                            "parse benchmark baseline {}: {error}",
                            baseline_file.display()
                        )
                    })?;
                compare_benchmark_baseline(
                    &expected,
                    &report,
                    options.baseline_tolerance,
                    options.max_regression,
                )?;
                eprintln!("Benchmark baseline matches {}", baseline_file.display());
            }
        }
    }
    let report_json = serde_json::to_string_pretty(&report)?;
    if options.json {
        println!("{report_json}");
    } else {
        println!(
            "Benchmark passed: {} categories, {} sources in {:.2} ms",
            report.category_count, report.fixture_count, report.total_millis
        );
        if let (Some(baseline), Some(peak)) = (report.baseline_rss_kib, report.peak_rss_kib) {
            println!(
                "RSS: baseline {:.1} MiB, peak {:.1} MiB ({} MiB high-water)",
                baseline as f64 / 1024.0,
                peak as f64 / 1024.0,
                peak.saturating_sub(baseline) as f64 / 1024.0
            );
        }
        println!("Benchmark results JSON:\n{report_json}");
    }
    Ok(())
}

fn validate_benchmark_options(
    baseline_tolerance: f64,
    warmup_samples: usize,
    samples: usize,
    release_timing: bool,
    cancel_probe: bool,
    cancel_samples: usize,
    max_regression: f64,
) -> Result<(), anyhow::Error> {
    if !baseline_tolerance.is_finite() || baseline_tolerance < 0.0 {
        anyhow::bail!("baseline tolerance must be finite and non-negative");
    }
    if !max_regression.is_finite() || max_regression < 0.0 {
        anyhow::bail!("max regression must be finite and non-negative");
    }
    if samples == 0 {
        anyhow::bail!("--samples must be at least 1");
    }
    if cancel_samples == 0 {
        anyhow::bail!("--cancel-samples must be at least 1");
    }
    let repeated = warmup_samples > 0 || samples > 1 || (cancel_probe && cancel_samples > 1);
    if repeated && !release_timing {
        anyhow::bail!(
            "repeated timing requires --release-timing; invoke the CLI through `cargo run --release`"
        );
    }
    if release_timing {
        if cfg!(debug_assertions) {
            anyhow::bail!(
                "--release-timing requires an optimized binary; invoke the CLI through `cargo run --release`"
            );
        }
        if warmup_samples == 0 {
            anyhow::bail!("--release-timing requires at least one warm-up sample");
        }
        if samples < 3 {
            anyhow::bail!("--release-timing requires at least three measured samples");
        }
        if cancel_probe && cancel_samples < 3 {
            anyhow::bail!(
                "--release-timing requires at least three cancellation samples when --cancel-probe is used"
            );
        }
    }
    Ok(())
}

fn run_cancellation_probe(fixtures_dir: &Path, category: &str) -> Result<f64, anyhow::Error> {
    let manifest = FixtureManifest::load(&fixtures_dir.join(category).join("manifest.json"))
        .map_err(|error| anyhow::anyhow!("{error}"))?;
    let fixture_dir = fixtures_dir.join(category);
    let paths: Vec<PathBuf> = manifest
        .sources
        .iter()
        .map(|source| fixture_dir.join(&source.file))
        .collect();
    let (mut document, images) = transient_document(&paths, CompositionMode::SmartVertical)?;
    document.stitches = analyze_transient_stitches(&document.sources, &images)?;
    document.rebuild_source_placements();

    // Force a multi-slice, tight-memory render so cancellation triggers
    // genuinely mid-render (after the first slice, well before 100% completion)
    // even on compact benchmark fixtures.
    let canvas_height = document.total_canvas_height();
    let slice_height = (canvas_height / 4)
        .clamp(16, 256)
        .min(canvas_height.saturating_sub(1).max(1));
    document.export_settings.format = ExportFormat::SlicedPng;
    document.export_settings.slice_height = Some(slice_height);

    let temporary = tempfile::tempdir().context("create cancellation probe directory")?;
    let output = temporary.path().join("probe-slices");
    let options = stitch_render::CompositeOptions {
        memory_budget_mb: 16,
        enable_annotations: true,
        enable_seams: true,
        enable_floating_removal: true,
        ..stitch_render::CompositeOptions::default()
    };
    let cancel_flag = AtomicBool::new(false);
    let mut cancel_requested_at: Option<std::time::Instant> = None;
    let mut cancelled_at_rows: Option<(u32, u32)> = None;
    let probe_start = std::time::Instant::now();
    let result = stitch_render::tiled_canvas::render_to_file_cancellable(
        Path::new("."),
        &document,
        &output,
        &options,
        |completed, total| {
            // The initial tick reports completed == 0. Request cancellation on
            // the first non-zero slice/stripe completion so we measure real
            // mid-render unwind with remaining work still queued.
            if completed > 0 {
                cancel_requested_at.get_or_insert_with(std::time::Instant::now);
                cancelled_at_rows.get_or_insert((completed, total));
                cancel_flag.store(true, Ordering::Relaxed);
                false
            } else {
                true
            }
        },
        || cancel_flag.load(Ordering::Relaxed),
    );
    let probe_finished = std::time::Instant::now();
    let latency = cancel_requested_at
        .map(|requested| probe_finished.duration_since(requested).as_secs_f64() * 1000.0)
        .unwrap_or_else(|| probe_start.elapsed().as_secs_f64() * 1000.0);
    match result {
        Err(stitch_render::RenderError::Cancelled) => {}
        Ok(_) => anyhow::bail!(
            "cancellation probe finished instead of cancelling ({} category)",
            category
        ),
        Err(error) => anyhow::bail!(
            "cancellation probe failed unexpectedly in {}: {error}",
            category
        ),
    }
    if let Some((completed, total)) =
        cancelled_at_rows.filter(|&(completed, total)| total > 1 && completed >= total)
    {
        anyhow::bail!(
            "cancellation probe triggered after 100% completion ({completed}/{total} rows) in {category}"
        );
    }
    if !latency.is_finite() || latency < 0.0 {
        anyhow::bail!("cancellation probe produced an invalid latency sample");
    }
    eprintln!(
        "Cancellation probe on {}: {:.2} ms from cancel request to unwind",
        category, latency
    );
    Ok(latency)
}

fn aggregate_benchmark_runs(
    runs: &[BenchmarkReport],
    warmup_samples: usize,
    profile: &str,
    cancellation_latencies: &[f64],
    wall_clock_millis: f64,
) -> Result<BenchmarkReport, anyhow::Error> {
    let first = runs
        .first()
        .ok_or_else(|| anyhow::anyhow!("benchmark produced no measured samples"))?;
    if !wall_clock_millis.is_finite() || wall_clock_millis < 0.0 {
        anyhow::bail!("benchmark wall-clock duration is invalid");
    }
    for run in runs.iter().skip(1) {
        if run.fixture_count != first.fixture_count
            || run.category_count != first.category_count
            || run.categories.len() != first.categories.len()
        {
            anyhow::bail!("benchmark sample fixture contract changed between runs");
        }
    }

    let total_samples: Vec<f64> = runs.iter().map(|run| run.total_millis).collect();
    let total = summarize_millis(&total_samples)?;
    let mut report = first.clone();
    let mut timing_categories = Vec::with_capacity(first.categories.len());
    for (category_index, first_category) in first.categories.iter().enumerate() {
        let categories: Vec<&BenchmarkCategoryResult> = runs
            .iter()
            .map(|run| &run.categories[category_index])
            .collect();
        for category in &categories {
            if category.category != first_category.category
                || category.source_count != first_category.source_count
                || category.group_count != first_category.group_count
                || category.group_order != first_category.group_order
                || category.statuses != first_category.statuses
                || category.offsets_y != first_category.offsets_y
                || category.seam_hashes != first_category.seam_hashes
            {
                anyhow::bail!(
                    "benchmark sample correctness contract changed for category {}",
                    first_category.category
                );
            }
        }
        let decode = summarize_millis(
            &categories
                .iter()
                .map(|category| category.decode_millis)
                .collect::<Vec<_>>(),
        )?;
        let grouping = summarize_millis(
            &categories
                .iter()
                .map(|category| category.grouping_millis)
                .collect::<Vec<_>>(),
        )?;
        let alignment = summarize_millis(
            &categories
                .iter()
                .map(|category| category.alignment_millis)
                .collect::<Vec<_>>(),
        )?;
        let stitch = summarize_millis(
            &categories
                .iter()
                .map(|category| category.stitch_millis)
                .collect::<Vec<_>>(),
        )?;
        let total_category = summarize_millis(
            &categories
                .iter()
                .map(|category| category.total_millis)
                .collect::<Vec<_>>(),
        )?;
        let rss_high_water_delta_kib = categories
            .iter()
            .filter_map(|category| category.rss_high_water_delta_kib)
            .max();
        timing_categories.push(BenchmarkCategoryTiming {
            category: first_category.category.clone(),
            decode: decode.clone(),
            grouping: grouping.clone(),
            alignment: alignment.clone(),
            stitch: stitch.clone(),
            total: total_category.clone(),
            rss_high_water_delta_kib,
        });

        let category = &mut report.categories[category_index];
        category.decode_millis = decode.median_millis;
        category.grouping_millis = grouping.median_millis;
        category.alignment_millis = alignment.median_millis;
        category.stitch_millis = stitch.median_millis;
        category.total_millis = total_category.median_millis;
        category.rss_high_water_delta_kib = rss_high_water_delta_kib;
    }

    let baseline_rss_kib = first.baseline_rss_kib;
    let process_peak_rss_kib =
        peak_rss_kib().or_else(|| runs.iter().filter_map(|run| run.peak_rss_kib).max());
    let peak_rss_delta_kib = baseline_rss_kib
        .zip(process_peak_rss_kib)
        .map(|(baseline, peak)| peak.saturating_sub(baseline));
    let cancellation = if cancellation_latencies.is_empty() {
        None
    } else {
        Some(summarize_millis(cancellation_latencies)?)
    };
    let cancellation_probe_category = report.cancellation_probe_category.clone();
    report.benchmark_schema_version = CURRENT_BENCHMARK_SCHEMA_VERSION;
    report.total_millis = total.median_millis;
    report.baseline_rss_kib = baseline_rss_kib;
    report.peak_rss_kib = process_peak_rss_kib;
    report.cancellation_latency_millis = cancellation.as_ref().map(|stats| stats.median_millis);
    report.cancellation_probe_category = cancellation_probe_category.clone();
    report.timing = Some(BenchmarkTimingReport {
        metadata: benchmark_metadata(profile),
        warmup_samples,
        measured_samples: runs.len(),
        wall_clock_millis,
        total,
        categories: timing_categories,
        peak_rss_kib: process_peak_rss_kib,
        peak_rss_delta_kib,
        cancellation,
        cancellation_probe_category,
    });
    Ok(report)
}

fn benchmark_metadata(profile: &str) -> BenchmarkMetadata {
    let rust_toolchain = std::env::var("RUSTUP_TOOLCHAIN")
        .or_else(|_| std::env::var("RUST_VERSION"))
        .unwrap_or_else(|_| "unknown".into());
    BenchmarkMetadata {
        profile: profile.into(),
        operating_system: std::env::consts::OS.into(),
        architecture: std::env::consts::ARCH.into(),
        rust_toolchain,
        parallelism: "serial (one measured sample at a time)".into(),
    }
}

fn summarize_millis(samples: &[f64]) -> Result<BenchmarkMetricStats, anyhow::Error> {
    if samples.is_empty() {
        anyhow::bail!("cannot summarize an empty benchmark sample set");
    }
    if samples
        .iter()
        .any(|sample| !sample.is_finite() || *sample < 0.0)
    {
        anyhow::bail!("benchmark sample contains a non-finite or negative duration");
    }
    let mut sorted = samples.to_vec();
    sorted.sort_by(|left, right| left.partial_cmp(right).unwrap_or(std::cmp::Ordering::Equal));
    let median_millis = interpolate_percentile(&sorted, 0.50);
    let deviations: Vec<f64> = sorted
        .iter()
        .map(|sample| (sample - median_millis).abs())
        .collect();
    let mut sorted_deviations = deviations;
    sorted_deviations
        .sort_by(|left, right| left.partial_cmp(right).unwrap_or(std::cmp::Ordering::Equal));
    Ok(BenchmarkMetricStats {
        sample_count: samples.len(),
        median_millis,
        p90_millis: interpolate_percentile(&sorted, 0.90),
        p95_millis: interpolate_percentile(&sorted, 0.95),
        mad_millis: interpolate_percentile(&sorted_deviations, 0.50),
    })
}

fn interpolate_percentile(sorted_samples: &[f64], percentile: f64) -> f64 {
    debug_assert!(!sorted_samples.is_empty());
    debug_assert!((0.0..=1.0).contains(&percentile));
    if sorted_samples.len() == 1 {
        return sorted_samples[0];
    }
    let position = percentile * (sorted_samples.len() - 1) as f64;
    let lower = position.floor() as usize;
    let upper = position.ceil() as usize;
    if lower == upper {
        sorted_samples[lower]
    } else {
        let fraction = position - lower as f64;
        sorted_samples[lower] + (sorted_samples[upper] - sorted_samples[lower]) * fraction
    }
}

fn discover_manifests(root: &Path) -> Result<Vec<(String, PathBuf)>, anyhow::Error> {
    let mut paths = Vec::new();
    discover_manifests_recursive(root, root, &mut paths)?;
    paths.sort_by(|left, right| left.0.cmp(&right.0));
    Ok(paths)
}

fn compare_benchmark_baseline(
    expected: &BenchmarkReport,
    actual: &BenchmarkReport,
    tolerance: f64,
    max_regression: f64,
) -> Result<(), anyhow::Error> {
    if expected.fixture_count != actual.fixture_count
        || expected.category_count != actual.category_count
    {
        anyhow::bail!(
            "benchmark baseline fixture counts differ (expected {} sources/{} categories, found {} sources/{} categories)",
            expected.fixture_count,
            expected.category_count,
            actual.fixture_count,
            actual.category_count
        );
    }
    if expected.categories.len() != actual.categories.len() {
        anyhow::bail!("benchmark baseline category count differs");
    }
    for (expected_category, actual_category) in expected.categories.iter().zip(&actual.categories) {
        if expected_category.category != actual_category.category
            || expected_category.source_count != actual_category.source_count
            || expected_category.group_count != actual_category.group_count
            || expected_category.expected_group_count != actual_category.expected_group_count
            || expected_category.group_order != actual_category.group_order
            || expected_category.statuses != actual_category.statuses
            || expected_category.offsets_y != actual_category.offsets_y
            || expected_category.seam_hashes != actual_category.seam_hashes
        {
            anyhow::bail!(
                "benchmark baseline result differs for category {}",
                actual_category.category
            );
        }
    }

    if let Some(expected_timing) = expected.timing.as_ref() {
        let actual_timing = actual.timing.as_ref().ok_or_else(|| {
            anyhow::anyhow!(
                "warmed benchmark baseline requires a warmed timing report; rerun with --release-timing"
            )
        })?;
        compare_warmed_timing_baseline(expected_timing, actual_timing, max_regression)?;
        return Ok(());
    }

    for (expected_category, actual_category) in expected.categories.iter().zip(&actual.categories) {
        for (label, expected_millis, actual_millis) in [
            (
                "decode",
                expected_category.decode_millis,
                actual_category.decode_millis,
            ),
            (
                "grouping",
                expected_category.grouping_millis,
                actual_category.grouping_millis,
            ),
            (
                "alignment",
                expected_category.alignment_millis,
                actual_category.alignment_millis,
            ),
            (
                "stitch",
                expected_category.stitch_millis,
                actual_category.stitch_millis,
            ),
            (
                "total",
                expected_category.total_millis,
                actual_category.total_millis,
            ),
        ] {
            if expected_millis < 100.0 {
                // Sub-100ms samples are dominated by process and planner
                // warm-up rather than the benchmarked pipeline.
                continue;
            }
            // Small fixture timings are dominated by decoder/FFT warm-up; use
            // a modest absolute floor so baselines remain useful without
            // becoming flaky across machines.
            let allowed = expected_millis.abs().max(100.0) * tolerance;
            if (actual_millis - expected_millis).abs() > allowed {
                anyhow::bail!(
                    "benchmark baseline {label} timing for {} changed from {:.2}ms to {:.2}ms (tolerance {:.1}%)",
                    actual_category.category,
                    expected_millis,
                    actual_millis,
                    tolerance * 100.0
                );
            }
        }
    }
    Ok(())
}

fn compare_warmed_timing_baseline(
    expected: &BenchmarkTimingReport,
    actual: &BenchmarkTimingReport,
    max_regression: f64,
) -> Result<(), anyhow::Error> {
    if expected.metadata.profile != actual.metadata.profile {
        anyhow::bail!(
            "warmed benchmark profile differs (expected {}, found {})",
            expected.metadata.profile,
            actual.metadata.profile
        );
    }
    if expected.warmup_samples != actual.warmup_samples {
        anyhow::bail!(
            "warmed benchmark warm-up count differs (expected {}, found {})",
            expected.warmup_samples,
            actual.warmup_samples
        );
    }
    if expected.measured_samples != actual.measured_samples {
        anyhow::bail!(
            "warmed benchmark sample count differs (expected {}, found {})",
            expected.measured_samples,
            actual.measured_samples
        );
    }
    if expected.categories.len() != actual.categories.len() {
        anyhow::bail!("warmed benchmark category count differs");
    }
    compare_metric_stats("total", &expected.total, &actual.total, max_regression)?;
    for (expected_category, actual_category) in expected.categories.iter().zip(&actual.categories) {
        if expected_category.category != actual_category.category {
            anyhow::bail!(
                "warmed benchmark category order differs (expected {}, found {})",
                expected_category.category,
                actual_category.category
            );
        }
        for (label, expected_stats, actual_stats) in [
            ("decode", &expected_category.decode, &actual_category.decode),
            (
                "grouping",
                &expected_category.grouping,
                &actual_category.grouping,
            ),
            (
                "alignment",
                &expected_category.alignment,
                &actual_category.alignment,
            ),
            ("stitch", &expected_category.stitch, &actual_category.stitch),
            ("total", &expected_category.total, &actual_category.total),
        ] {
            compare_metric_stats(
                &format!("{} {}", actual_category.category, label),
                expected_stats,
                actual_stats,
                max_regression,
            )?;
        }
        compare_optional_regression(
            &format!("{} RSS high-water delta", actual_category.category),
            expected_category.rss_high_water_delta_kib,
            actual_category.rss_high_water_delta_kib,
            max_regression,
        )?;
    }
    compare_optional_regression(
        "peak RSS",
        expected.peak_rss_kib,
        actual.peak_rss_kib,
        max_regression,
    )?;
    compare_optional_regression(
        "peak RSS delta",
        expected.peak_rss_delta_kib,
        actual.peak_rss_delta_kib,
        max_regression,
    )?;
    match (&expected.cancellation, &actual.cancellation) {
        (Some(expected_stats), Some(actual_stats)) => compare_metric_stats(
            "cancellation latency",
            expected_stats,
            actual_stats,
            max_regression,
        )?,
        (None, None) => {}
        (Some(_), None) | (None, Some(_)) => {
            anyhow::bail!("cancellation timing presence differs between baselines")
        }
    }
    Ok(())
}

fn compare_metric_stats(
    label: &str,
    expected: &BenchmarkMetricStats,
    actual: &BenchmarkMetricStats,
    max_regression: f64,
) -> Result<(), anyhow::Error> {
    for (stat_label, expected_value, actual_value) in [
        ("median", expected.median_millis, actual.median_millis),
        ("p90", expected.p90_millis, actual.p90_millis),
        ("p95", expected.p95_millis, actual.p95_millis),
    ] {
        if !expected_value.is_finite() || !actual_value.is_finite() {
            anyhow::bail!("warmed benchmark {label} {stat_label} is non-finite");
        }
        let allowance = expected_value.abs().max(1.0) * max_regression;
        if actual_value > expected_value + allowance {
            anyhow::bail!(
                "warmed benchmark {label} {stat_label} regressed from {:.3}ms to {:.3}ms (one-sided allowance {:.1}%)",
                expected_value,
                actual_value,
                max_regression * 100.0
            );
        }
    }
    if !expected.mad_millis.is_finite() || !actual.mad_millis.is_finite() {
        anyhow::bail!("warmed benchmark {label} MAD is non-finite");
    }
    Ok(())
}

fn compare_optional_regression(
    label: &str,
    expected: Option<u64>,
    actual: Option<u64>,
    max_regression: f64,
) -> Result<(), anyhow::Error> {
    match (expected, actual) {
        (Some(expected), Some(actual)) => {
            let allowance = ((expected as f64).max(1024.0) * max_regression) as u64;
            if actual > expected.saturating_add(allowance) {
                anyhow::bail!(
                    "warmed benchmark {label} regressed from {} KiB to {} KiB (one-sided allowance {:.1}%)",
                    expected,
                    actual,
                    max_regression * 100.0
                );
            }
        }
        (None, None) => {}
        (Some(_), None) | (None, Some(_)) => {
            anyhow::bail!("warmed benchmark {label} availability differs between baselines")
        }
    }
    Ok(())
}

fn atomic_write_json<T: serde::Serialize>(path: &Path, value: &T) -> Result<(), anyhow::Error> {
    let parent = path.parent().unwrap_or_else(|| Path::new("."));
    std::fs::create_dir_all(parent)?;
    let bytes = serde_json::to_vec_pretty(value)?;
    let mut temporary = tempfile::NamedTempFile::new_in(parent)?;
    temporary.as_file_mut().write_all(&bytes)?;
    temporary.as_file().sync_all()?;
    match temporary.persist(path) {
        Ok(_) => Ok(()),
        Err(error) if path.exists() => {
            std::fs::remove_file(path)?;
            error
                .file
                .persist(path)
                .map(|_| ())
                .map_err(|persist_error| persist_error.error.into())
        }
        Err(error) => Err(error.error.into()),
    }
}

fn discover_manifests_recursive(
    root: &Path,
    current: &Path,
    paths: &mut Vec<(String, PathBuf)>,
) -> Result<(), anyhow::Error> {
    for entry in std::fs::read_dir(current)? {
        let path = entry?.path();
        if path.is_dir() {
            // The fixture tree also contains authoritative contracts for
            // annotations, codecs, color/OpenCV references, and recordings.
            // They intentionally have different schemas and are exercised by
            // their own tests; feeding them to the grouping benchmark produces
            // a misleading parse failure instead of running the image categories.
            let directory_name = path.file_name().and_then(|name| name.to_str());
            if matches!(
                directory_name,
                Some("annotations" | "codecs" | "color-reference" | "opencv-reference" | "video")
            ) {
                continue;
            }
            discover_manifests_recursive(root, &path, paths)?;
        } else if path.is_file()
            && path.file_name().and_then(|name| name.to_str()) == Some("manifest.json")
        {
            let relative = path
                .parent()
                .and_then(|parent| parent.strip_prefix(root).ok())
                .filter(|relative| !relative.as_os_str().is_empty())
                .ok_or_else(|| {
                    anyhow::anyhow!("manifest must be below fixture root: {}", path.display())
                })?;
            paths.push((relative.to_string_lossy().replace('\\', "/"), path));
        }
    }
    Ok(())
}

fn cmd_compare(actual: &Path, expected: &Path, tolerance: f64) -> Result<(), anyhow::Error> {
    compare_images(actual, expected, tolerance, true)
}

fn cmd_compare_quiet(actual: &Path, expected: &Path, tolerance: f64) -> Result<(), anyhow::Error> {
    compare_images(actual, expected, tolerance, false)
}

fn compare_images(
    actual: &Path,
    expected: &Path,
    tolerance: f64,
    verbose: bool,
) -> Result<(), anyhow::Error> {
    if !tolerance.is_finite() || !(0.0..=1.0).contains(&tolerance) {
        anyhow::bail!("tolerance must be between 0 and 1");
    }
    let a = stitch_formats::decode_image(actual)
        .map_err(|e| anyhow::anyhow!("failed to open actual: {}", e))?;
    let e = stitch_formats::decode_image(expected)
        .map_err(|e| anyhow::anyhow!("failed to open expected: {}", e))?;

    if a.width() != e.width() || a.height() != e.height() {
        anyhow::bail!(
            "dimensions differ ({}x{} vs {}x{})",
            a.width(),
            a.height(),
            e.width(),
            e.height()
        );
    }

    let actual_rgba = a.to_rgba8();
    let expected_rgba = e.to_rgba8();

    let mut total_diff = 0.0f64;
    let mut max_diff = 0.0f64;
    let count = f64::from(actual_rgba.width()) * f64::from(actual_rgba.height()) * 4.0;

    for (actual, expected) in actual_rgba.pixels().zip(expected_rgba.pixels()) {
        for channel in 0..4 {
            let difference = (f64::from(actual[channel]) - f64::from(expected[channel])).abs();
            total_diff += difference;
            if difference > max_diff {
                max_diff = difference;
            }
        }
    }

    let mean_diff = total_diff / count / 255.0;

    if verbose {
        println!("Comparison: {} vs {}", actual.display(), expected.display());
        println!("  mean pixel difference: {:.6}", mean_diff);
        println!("  max pixel difference:  {:.6}", max_diff / 255.0);
        println!("  tolerance: {:.6}", tolerance);
    }

    if mean_diff <= tolerance {
        if verbose {
            println!("  MATCH");
        }
    } else {
        anyhow::bail!(
            "mean normalized RGBA difference {mean_diff:.6} exceeds tolerance {tolerance:.6}"
        );
    }

    Ok(())
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct SweepResult {
    min_overlap_ratio: f64,
    confidence_threshold: f64,
    max_horizontal_shift: i32,
    elapsed_millis: f64,
    result: AlignmentResult,
}

fn cmd_sweep(
    above: &Path,
    below: &Path,
    min_overlap: &[f64],
    confidence: &[f64],
    max_horizontal_shift: &[i32],
    json: bool,
) -> Result<(), anyhow::Error> {
    if min_overlap.is_empty() || confidence.is_empty() || max_horizontal_shift.is_empty() {
        anyhow::bail!("every sweep parameter list must contain at least one value");
    }
    if min_overlap.iter().any(|value| !(0.0..1.0).contains(value))
        || confidence.iter().any(|value| !(0.0..=1.0).contains(value))
        || max_horizontal_shift.iter().any(|value| *value < 0)
    {
        anyhow::bail!("sweep parameters are outside the supported ranges");
    }

    let above_image = stitch_formats::decode_image(above)
        .map_err(|error| anyhow::anyhow!("failed to decode {}: {error}", above.display()))?;
    let below_image = stitch_formats::decode_image(below)
        .map_err(|error| anyhow::anyhow!("failed to decode {}: {error}", below.display()))?;
    let mut results = Vec::new();
    for &min_overlap_ratio in min_overlap {
        for &confidence_threshold in confidence {
            for &horizontal_shift in max_horizontal_shift {
                let options = AlignmentOptions {
                    min_overlap_ratio,
                    confidence_threshold,
                    max_horizontal_shift: horizontal_shift,
                    ..AlignmentOptions::default()
                };
                let start = std::time::Instant::now();
                let result = alignment::align_pair(&above_image, &below_image, &options)
                    .map_err(|error| anyhow::anyhow!("alignment sweep failed: {error}"))?;
                results.push(SweepResult {
                    min_overlap_ratio,
                    confidence_threshold,
                    max_horizontal_shift: horizontal_shift,
                    elapsed_millis: start.elapsed().as_secs_f64() * 1000.0,
                    result,
                });
            }
        }
    }

    if json {
        println!("{}", serde_json::to_string_pretty(&results)?);
    } else {
        for entry in &results {
            println!(
                "overlap={:.2} confidence={:.2} horizontal={} => {:?} score={:.4} offset=({}, {}) {:.2}ms",
                entry.min_overlap_ratio,
                entry.confidence_threshold,
                entry.max_horizontal_shift,
                entry.result.status,
                entry.result.confidence,
                entry.result.offset_x,
                entry.result.offset_y,
                entry.elapsed_millis,
            );
        }
    }
    Ok(())
}

fn cmd_align(
    above: &Path,
    below: &Path,
    json: bool,
    dump_directory: Option<&Path>,
) -> Result<(), anyhow::Error> {
    let img_above =
        stitch_formats::decode_image(above).map_err(|e| anyhow::anyhow!("open above: {}", e))?;
    let img_below =
        stitch_formats::decode_image(below).map_err(|e| anyhow::anyhow!("open below: {}", e))?;

    let options = AlignmentOptions::default();
    let result = alignment::align_pair(&img_above, &img_below, &options)
        .map_err(|e| anyhow::anyhow!("align: {:?}", e))?;

    if let Some(directory) = dump_directory {
        dump_alignment_diagnostics(&img_above, &img_below, &result, directory)?;
        eprintln!("Wrote alignment diagnostics to {}", directory.display());
    }

    if json {
        println!("{}", serde_json::to_string_pretty(&result)?);
    } else {
        println!("{} -> {}", above.display(), below.display());
        println!("  status:      {:?}", result.status);
        println!("  offset:      ({}, {})", result.offset_x, result.offset_y);
        println!("  confidence:  {:.4}", result.confidence);
        println!("  ambiguity:   {:.4}", result.ambiguity);
        println!("  overlap:     {}px", result.overlap_height);
        println!("  content:     {:.2}", result.content_coverage);
        println!("  fixed ui:    {:.2}", result.fixed_overlay_coverage);
    }

    Ok(())
}

fn dump_alignment_diagnostics(
    above: &DynamicImage,
    below: &DynamicImage,
    result: &AlignmentResult,
    directory: &Path,
) -> Result<(), anyhow::Error> {
    std::fs::create_dir_all(directory)?;
    // Mirror `align_pair`: convert to Rec.709 luminance, build gradient-domain
    // pyramid levels, and run phase correlation on the coarsest pyramid level
    // so `correlation-peaks.png` reflects the true search plane.
    let above_gray = to_rec709_gray_cli(above);
    let below_gray = to_rec709_gray_cli(below);
    let above_grad = gradient_domain_cli(&above_gray);
    let below_grad = gradient_domain_cli(&below_gray);
    let levels = diagnostic_pyramid_levels(
        above_gray.width().min(below_gray.width()),
        above_gray.height().min(below_gray.height()),
        AlignmentOptions::default().pyramid_levels,
    );
    let pyr_above = alignment::pyramid::build_pyramid(&above_grad, levels);
    let pyr_below = alignment::pyramid::build_pyramid(&below_grad, levels);
    let coarsest = pyr_above.len().min(pyr_below.len()).saturating_sub(1);
    let phase =
        alignment::phase_correlation::phase_correlate(&pyr_above[coarsest], &pyr_below[coarsest]);
    let motion = alignment::compute_local_motion(
        &above_gray,
        &below_gray,
        result.offset_y,
        result.offset_x,
        32,
    );

    stitch_render::atomic_save_png(
        &build_difference_diagnostic(&above_gray, &below_gray, result),
        &directory.join("diff.png"),
    )
    .map_err(|error| anyhow::anyhow!("save PNG: {error}"))?;
    stitch_render::atomic_save_png(
        &build_correlation_diagnostic(&phase),
        &directory.join("correlation-peaks.png"),
    )
    .map_err(|error| anyhow::anyhow!("save PNG: {error}"))?;
    stitch_render::atomic_save_png(
        &build_seam_diagnostic(above, below, &above_gray, &below_gray, result),
        &directory.join("seam-overlay.png"),
    )
    .map_err(|error| anyhow::anyhow!("save PNG: {error}"))?;
    stitch_render::atomic_save_png(
        &build_motion_diagnostic(&above.to_rgba8(), &motion, result),
        &directory.join("motion-classification.png"),
    )
    .map_err(|error| anyhow::anyhow!("save PNG: {error}"))?;
    Ok(())
}

fn to_rec709_gray_cli(image: &DynamicImage) -> GrayImage {
    let rgba = image.to_rgba8();
    let mut gray = GrayImage::new(rgba.width(), rgba.height());
    for (x, y, pixel) in rgba.enumerate_pixels() {
        let luma = (f64::from(pixel[0]) * 0.2126
            + f64::from(pixel[1]) * 0.7152
            + f64::from(pixel[2]) * 0.0722)
            .round() as u8;
        gray.put_pixel(x, y, image::Luma([luma]));
    }
    gray
}

fn gradient_domain_cli(image: &GrayImage) -> GrayImage {
    let width = image.width();
    let height = image.height();
    let mut output = GrayImage::new(width, height);
    if width == 0 || height == 0 {
        return output;
    }
    for y in 0..height {
        for x in 0..width {
            let left = i16::from(image.get_pixel(x.saturating_sub(1), y)[0]);
            let right = i16::from(image.get_pixel((x + 1).min(width - 1), y)[0]);
            let above = i16::from(image.get_pixel(x, y.saturating_sub(1))[0]);
            let below = i16::from(image.get_pixel(x, (y + 1).min(height - 1))[0]);
            let magnitude = (right - left).abs().saturating_add((below - above).abs());
            output.put_pixel(x, y, image::Luma([magnitude.min(255) as u8]));
        }
    }
    output
}

fn diagnostic_pyramid_levels(width: u32, height: u32, requested: u32) -> u32 {
    let mut required = 1;
    let mut w = width;
    let mut h = height;
    while w.max(h) > 768 {
        let next_w = w / 2;
        let next_h = h / 2;
        if next_w < 16 || next_h < 16 {
            break;
        }
        w = next_w;
        h = next_h;
        required += 1;
    }
    requested.max(required).clamp(1, 32)
}

fn build_difference_diagnostic(
    above: &GrayImage,
    below: &GrayImage,
    result: &AlignmentResult,
) -> RgbaImage {
    let mut output = RgbaImage::from_pixel(above.width(), above.height(), Rgba([20, 20, 20, 255]));
    if let Some(overlap) =
        alignment::fine_match::overlap_geometry(above, below, result.offset_y, result.offset_x)
    {
        for y in 0..overlap.height {
            for x in 0..overlap.width {
                let left = above.get_pixel(overlap.above_x + x, overlap.above_y + y)[0];
                let right = below.get_pixel(overlap.below_x + x, overlap.below_y + y)[0];
                let difference = left.abs_diff(right);
                output.put_pixel(
                    overlap.above_x + x,
                    overlap.above_y + y,
                    Rgba([difference.saturating_mul(3), 0, 0, 255]),
                );
            }
        }
    }
    output
}

fn build_correlation_diagnostic(
    phase: &alignment::phase_correlation::PhaseCorrelationResult,
) -> RgbaImage {
    let height = phase.correlation_map.len() as u32;
    let width = phase.correlation_map.first().map_or(1, Vec::len) as u32;
    if height == 0 || width == 0 {
        return RgbaImage::from_pixel(1, 1, Rgba([0, 0, 0, 255]));
    }
    let (minimum, maximum) = phase.correlation_map.iter().flatten().fold(
        (f64::INFINITY, f64::NEG_INFINITY),
        |(minimum, maximum), value| (minimum.min(*value), maximum.max(*value)),
    );
    let range = (maximum - minimum).max(f64::EPSILON);
    let mut output = RgbaImage::from_fn(width, height, |x, y| {
        let value = phase.correlation_map[y as usize][x as usize];
        let intensity = (((value - minimum) / range) * 255.0).round() as u8;
        Rgba([intensity, intensity, intensity, 255])
    });
    for (index, peak) in phase.peaks.iter().enumerate() {
        let x = signed_peak_coordinate(peak.peak_x, width);
        let y = signed_peak_coordinate(peak.peak_y, height);
        draw_cross(
            &mut output,
            x,
            y,
            if index == 0 {
                Rgba([0, 255, 0, 255])
            } else {
                Rgba([255, 80, 0, 255])
            },
        );
    }
    output
}

fn build_seam_diagnostic(
    above: &DynamicImage,
    below: &DynamicImage,
    above_gray: &GrayImage,
    below_gray: &GrayImage,
    result: &AlignmentResult,
) -> RgbaImage {
    let mut output = above.to_rgba8();
    if result.status == AlignmentStatus::Accepted {
        let masks =
            floating::classify_tiles(above_gray, below_gray, result.offset_y, result.offset_x, 32);
        let expanded = floating::expand_masks_residual_aware(
            &masks,
            above_gray,
            below_gray,
            result.offset_y,
            result.offset_x,
            32,
        );
        let seam_path = seam::compute_auto_seam_path_rgb(
            above,
            below,
            result.offset_y,
            result.offset_x,
            &expanded,
        );
        draw_polyline(&mut output, &seam_path, Rgba([255, 0, 255, 255]));
    }
    output
}

fn build_motion_diagnostic(
    above: &RgbaImage,
    field: &alignment::MotionField,
    result: &AlignmentResult,
) -> RgbaImage {
    let mut output = above.clone();
    let expected_is_motion = result.offset_y.abs().max(result.offset_x.abs()) >= 4;
    for (grid_y, row) in field.displacements.iter().enumerate() {
        for (grid_x, &(displacement_y, displacement_x, score)) in row.iter().enumerate() {
            let color = if score < 0.5 {
                Rgba([40, 100, 255, 220])
            } else if expected_is_motion
                && displacement_y.abs() <= 2.0
                && displacement_x.abs() <= 2.0
            {
                Rgba([255, 60, 60, 255])
            } else if (displacement_y - result.offset_y as f32).abs() <= 3.0
                && (displacement_x - result.offset_x as f32).abs() <= 3.0
            {
                Rgba([60, 240, 90, 255])
            } else {
                Rgba([255, 190, 40, 255])
            };
            draw_rect_outline(
                &mut output,
                grid_x as u32 * field.tile_size,
                grid_y as u32 * field.tile_size,
                field.tile_size,
                field.tile_size,
                color,
            );
        }
    }
    output
}

fn signed_peak_coordinate(value: i32, dimension: u32) -> u32 {
    if value < 0 {
        dimension.saturating_sub(value.unsigned_abs())
    } else {
        (value as u32).min(dimension.saturating_sub(1))
    }
}

fn draw_cross(image: &mut RgbaImage, x: u32, y: u32, color: Rgba<u8>) {
    for delta in -3i32..=3 {
        let horizontal = x as i32 + delta;
        let vertical = y as i32 + delta;
        if horizontal >= 0 && horizontal < image.width() as i32 {
            image.put_pixel(horizontal as u32, y, color);
        }
        if vertical >= 0 && vertical < image.height() as i32 {
            image.put_pixel(x, vertical as u32, color);
        }
    }
}

fn draw_polyline(image: &mut RgbaImage, points: &[(f64, f64)], color: Rgba<u8>) {
    for pair in points.windows(2) {
        let (x0, y0) = (pair[0].0.round() as i32, pair[0].1.round() as i32);
        let (x1, y1) = (pair[1].0.round() as i32, pair[1].1.round() as i32);
        let steps = (x1 - x0).abs().max((y1 - y0).abs()).max(1);
        for step in 0..=steps {
            let fraction = step as f64 / steps as f64;
            let x = (x0 as f64 + (x1 - x0) as f64 * fraction).round() as i32;
            let y = (y0 as f64 + (y1 - y0) as f64 * fraction).round() as i32;
            if x >= 0 && y >= 0 && x < image.width() as i32 && y < image.height() as i32 {
                image.put_pixel(x as u32, y as u32, color);
            }
        }
    }
}

fn draw_rect_outline(
    image: &mut RgbaImage,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    color: Rgba<u8>,
) {
    if width == 0 || height == 0 {
        return;
    }
    let right = x
        .saturating_add(width)
        .saturating_sub(1)
        .min(image.width().saturating_sub(1));
    let bottom = y
        .saturating_add(height)
        .saturating_sub(1)
        .min(image.height().saturating_sub(1));
    for horizontal in x.min(right)..=right {
        if y < image.height() {
            image.put_pixel(horizontal, y, color);
        }
        if bottom < image.height() {
            image.put_pixel(horizontal, bottom, color);
        }
    }
    for vertical in y.min(bottom)..=bottom {
        if x < image.width() {
            image.put_pixel(x, vertical, color);
        }
        if right < image.width() {
            image.put_pixel(right, vertical, color);
        }
    }
}

fn cmd_render(
    project_dir: &Path,
    output: &Path,
    options: &RenderCommandOptions,
) -> Result<(), anyhow::Error> {
    if !(1..=8192).contains(&options.memory_budget_mb) {
        anyhow::bail!("--memory-budget-mb must be between 1 and 8192");
    }
    if options.max_dimension == Some(0) {
        anyhow::bail!("--max-dimension must be greater than zero");
    }
    if options.slice_height == Some(0) {
        anyhow::bail!("--slice-height must be greater than zero");
    }

    let mut doc =
        project::load_project(project_dir).map_err(|e| anyhow::anyhow!("load project: {:?}", e))?;

    if let Some(format) = options.format {
        let quality = options.quality.unwrap_or(92);
        doc.export_settings.format = resolve_export_format(format, quality)?;
    } else if let Some(quality) = options.quality {
        if !(1..=100).contains(&quality) {
            anyhow::bail!("--quality must be between 1 and 100");
        }
        match doc.export_settings.format {
            ExportFormat::Jpeg(_) => doc.export_settings.format = ExportFormat::Jpeg(quality),
            _ => anyhow::bail!(
                "--quality requires --format jpeg or a project configured for JPEG export"
            ),
        }
    }
    if let Some(max_dimension) = options.max_dimension {
        doc.export_settings.max_dimension = Some(max_dimension);
    }
    if let Some(slice_height) = options.slice_height {
        doc.export_settings.slice_height = Some(slice_height);
    }
    if options.borders {
        doc.export_settings.include_borders = true;
    } else if options.no_borders {
        doc.export_settings.include_borders = false;
    }

    let enable_annotations = if options.no_annotations {
        false
    } else {
        doc.export_settings.flatten_annotations
    };
    let composite_options = stitch_render::CompositeOptions {
        memory_budget_mb: options.memory_budget_mb,
        enable_annotations,
        enable_seams: true,
        enable_floating_removal: true,
        ..stitch_render::CompositeOptions::default()
    };

    stitch_render::tiled_canvas::render_to_file(project_dir, &doc, output, &composite_options)
        .map_err(|e| anyhow::anyhow!("render: {}", e))?;

    println!("Rendered to {}", output.display());
    Ok(())
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct CliMockupReport {
    mockup_id: String,
    width: u32,
    height: u32,
    output_path: String,
}

fn cmd_mockup(
    input: &Path,
    preset: stitch_render::mockup::DeviceMockupPreset,
    output: &Path,
    fit: stitch_render::mockup::MockupFitMode,
    include_annotations: bool,
    memory_budget_mb: usize,
    json: bool,
) -> Result<(), anyhow::Error> {
    if !(32..=8192).contains(&memory_budget_mb) {
        anyhow::bail!("--memory-budget-mb must be between 32 and 8192");
    }
    let result = if input.is_dir() {
        let doc = project::load_project(input)
            .map_err(|e| anyhow::anyhow!("load project {}: {:?}", input.display(), e))?;
        stitch_render::mockup::render_project_mockup(
            &doc,
            input,
            preset,
            fit,
            include_annotations,
            output,
            memory_budget_mb * 1024 * 1024,
        )
        .map_err(|e| anyhow::anyhow!("render project mockup: {}", e))?
    } else {
        stitch_render::mockup::render_image_file_mockup(input, preset, fit, output)
            .map_err(|e| anyhow::anyhow!("render image mockup: {}", e))?
    };

    if json {
        let report = CliMockupReport {
            mockup_id: result.mockup_id,
            width: result.width,
            height: result.height,
            output_path: result.output_path.to_string_lossy().into_owned(),
        };
        println!("{}", serde_json::to_string_pretty(&report)?);
    } else {
        println!(
            "Rendered {} mockup ({}x{}) to {}",
            result.mockup_id,
            result.width,
            result.height,
            result.output_path.display()
        );
    }
    Ok(())
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct CliVideoReport {
    frames: Vec<String>,
    selection: video::VideoKeyframeSelection,
}

fn cmd_video(frames_dir: &Path, options: &VideoCommandOptions) -> Result<(), anyhow::Error> {
    if options.frame_interval_ms == 0 {
        anyhow::bail!("--frame-interval-ms must be greater than zero");
    }
    let frame_paths = collect_image_paths(frames_dir)?;
    if frame_paths.is_empty() {
        anyhow::bail!("No decodable frames found in {}", frames_dir.display());
    }
    let decoded_images: Vec<DynamicImage> = frame_paths
        .iter()
        .map(|path| {
            stitch_formats::decode_image(path)
                .map_err(|error| anyhow::anyhow!("failed to decode {}: {error}", path.display()))
        })
        .collect::<Result<Vec<_>, _>>()?;
    let borrowed: Vec<video::DecodedVideoFrame<'_>> = decoded_images
        .iter()
        .enumerate()
        .map(|(index, image)| video::DecodedVideoFrame {
            timestamp_ms: (index as u64).saturating_mul(options.frame_interval_ms),
            image,
        })
        .collect();
    let kf_options = video::VideoKeyframeOptions {
        minimum_overlap_ratio: options.min_overlap,
        maximum_overlap_ratio: options.max_overlap,
        pause_duration_ms: options.pause_ms,
        accept_review_recommended: options.accept_review,
        ..video::VideoKeyframeOptions::default()
    };
    let selection = video::select_video_keyframes(&borrowed, &kf_options)
        .map_err(|error| anyhow::anyhow!("video keyframe analysis failed: {error}"))?;

    if options.json {
        let report = CliVideoReport {
            frames: frame_paths
                .iter()
                .map(|path| path.to_string_lossy().into_owned())
                .collect(),
            selection,
        };
        println!("{}", serde_json::to_string_pretty(&report)?);
        return Ok(());
    }

    println!(
        "Analyzed {} frames ({} duplicates removed) -> {} keyframes across {} segments",
        selection.input_frame_count,
        selection.removed_duplicate_count,
        selection.selected_frame_indices.len(),
        selection.segments.len()
    );
    for (idx, segment) in selection.segments.iter().enumerate() {
        println!(
            "  Segment {} ({:?}, {}ms..{}ms): {} keyframes",
            idx + 1,
            segment.direction,
            segment.start_timestamp_ms,
            segment.end_timestamp_ms,
            segment.keyframe_indices.len()
        );
        for &frame_idx in &segment.keyframe_indices {
            println!("    [{}] {}", frame_idx, frame_paths[frame_idx].display());
        }
    }
    if !selection.boundaries.is_empty() {
        println!("Boundaries ({}):", selection.boundaries.len());
        for boundary in &selection.boundaries {
            println!(
                "  {:?} {} -> {} at {}ms ({:?} -> {:?})",
                boundary.kind,
                boundary.from_frame_index,
                boundary.to_frame_index,
                boundary.timestamp_ms,
                boundary.from_direction,
                boundary.to_direction
            );
        }
    }
    Ok(())
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct CliAnalyzeStitchSummary {
    id: uuid::Uuid,
    above_source_id: uuid::Uuid,
    below_source_id: uuid::Uuid,
    status: AlignmentStatus,
    offset_x: i32,
    offset_y: i32,
    confidence: f64,
    seam_origin: SeamOrigin,
    floating_mask_count: usize,
    enabled: bool,
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct CliProjectAnalyzeReport {
    project_dir: String,
    source_count: usize,
    canvas_width: u32,
    canvas_height: u32,
    crop_cleared: bool,
    stitches: Vec<CliAnalyzeStitchSummary>,
}

fn resolve_project_source_path(project_dir: &Path, local_path: &str) -> PathBuf {
    let path = Path::new(local_path);
    if path.is_absolute() {
        path.to_path_buf()
    } else {
        project_dir.join(path)
    }
}

fn cmd_project_analyze(project_dir: &Path, json: bool) -> Result<(), anyhow::Error> {
    let mut doc =
        project::load_project(project_dir).map_err(|e| anyhow::anyhow!("load project: {:?}", e))?;
    let prior_stitches = doc.stitches.clone();
    let images: Vec<DynamicImage> = doc
        .sources
        .iter()
        .map(|source| {
            let path = resolve_project_source_path(project_dir, &source.local_path);
            stitch_formats::decode_image(&path).map_err(|error| {
                anyhow::anyhow!("failed to decode source {}: {error}", path.display())
            })
        })
        .collect::<Result<Vec<_>, _>>()?;

    let mut analyzed_stitches = Vec::with_capacity(images.len().saturating_sub(1));
    let options = AlignmentOptions::default();
    for (index, pair) in images.windows(2).enumerate() {
        let above_source = &doc.sources[index];
        let below_source = &doc.sources[index + 1];
        let alignment_result = alignment::align_pair(&pair[0], &pair[1], &options)
            .map_err(|error| anyhow::anyhow!("pair {} alignment failed: {error}", index + 1))?;

        let above_gray = to_rec709_gray_cli(&pair[0]);
        let below_gray = to_rec709_gray_cli(&pair[1]);
        let detected_masks = if alignment_result.status == AlignmentStatus::Accepted {
            let masks = floating::classify_tiles(
                &above_gray,
                &below_gray,
                alignment_result.offset_y,
                alignment_result.offset_x,
                32,
            );
            floating::expand_masks_residual_aware(
                &masks,
                &above_gray,
                &below_gray,
                alignment_result.offset_y,
                alignment_result.offset_x,
                32,
            )
        } else {
            Vec::new()
        };
        let automatic_seam = if alignment_result.status == AlignmentStatus::Accepted {
            seam::compute_auto_seam_path_rgb(
                &pair[0],
                &pair[1],
                alignment_result.offset_y,
                alignment_result.offset_x,
                &detected_masks,
            )
        } else {
            Vec::new()
        };

        let previous = prior_stitches.iter().find(|stitch| {
            stitch.above_source_id == above_source.id && stitch.below_source_id == below_source.id
        });
        let mut merged = analysis::merge_analyzed_stitch(
            previous,
            above_source.id,
            below_source.id,
            alignment_result,
            automatic_seam,
            detected_masks,
        );
        analysis::reconcile_manual_stitch_geometry(
            &mut merged,
            above_source.width,
            above_source.height,
            below_source.width,
            below_source.height,
        );
        analyzed_stitches.push(merged);
    }

    doc.stitches = analyzed_stitches;
    doc.rebuild_source_placements();
    let total_width = doc.total_canvas_width();
    let total_height = doc.total_canvas_height();
    let mut crop_cleared = false;
    if let Some(crop) = doc.crop {
        let out_of_bounds = crop.width == 0
            || crop.height == 0
            || crop
                .x
                .checked_add(crop.width)
                .is_none_or(|r| r > total_width)
            || crop
                .y
                .checked_add(crop.height)
                .is_none_or(|b| b > total_height);
        if out_of_bounds {
            doc.crop = None;
            crop_cleared = true;
        }
    }

    project::save_project(&doc, project_dir)
        .map_err(|error| anyhow::anyhow!("save analyzed project: {error}"))?;

    let summaries: Vec<CliAnalyzeStitchSummary> = doc
        .stitches
        .iter()
        .map(|st| CliAnalyzeStitchSummary {
            id: st.id,
            above_source_id: st.above_source_id,
            below_source_id: st.below_source_id,
            status: st.alignment.status,
            offset_x: st.alignment.offset_x,
            offset_y: st.alignment.offset_y,
            confidence: st.alignment.confidence,
            seam_origin: st.seam_origin,
            floating_mask_count: st.floating_masks.len(),
            enabled: st.enabled,
        })
        .collect();

    if json {
        let report = CliProjectAnalyzeReport {
            project_dir: project_dir.to_string_lossy().into_owned(),
            source_count: doc.sources.len(),
            canvas_width: total_width,
            canvas_height: total_height,
            crop_cleared,
            stitches: summaries,
        };
        println!("{}", serde_json::to_string_pretty(&report)?);
    } else {
        println!(
            "Analyzed project {} ({} sources, {} stitches, canvas {}x{})",
            project_dir.display(),
            doc.sources.len(),
            summaries.len(),
            total_width,
            total_height
        );
        for (idx, st) in summaries.iter().enumerate() {
            println!(
                "  Join {}: {:?} offset=({}, {}) conf={:.3} origin={:?} masks={} enabled={}",
                idx + 1,
                st.status,
                st.offset_x,
                st.offset_y,
                st.confidence,
                st.seam_origin,
                st.floating_mask_count,
                st.enabled
            );
        }
    }
    Ok(())
}

fn cmd_project_create(paths: &[PathBuf], output: Option<&Path>) -> Result<(), anyhow::Error> {
    let proj_dir = if let Some(out) = output {
        out.to_path_buf()
    } else {
        PathBuf::from("project")
    };

    let sources = paths
        .iter()
        .map(|path| IngestSource {
            source_path: path.to_string_lossy().into(),
            source_platform: "cli".into(),
            original_reference: None,
            captured_at_utc: None,
        })
        .collect::<Vec<_>>();

    let doc = project::create_project(&sources, &proj_dir, true, CompositionMode::SmartVertical)
        .map_err(|e| anyhow::anyhow!("create: {:?}", e))?;

    println!(
        "Created project at {} with {} sources",
        proj_dir.display(),
        doc.sources.len()
    );
    for s in &doc.sources {
        println!("  {} {}x{}", s.local_path, s.width, s.height);
    }

    Ok(())
}

fn cmd_project_load(path: &Path) -> Result<(), anyhow::Error> {
    let doc = project::load_project(path).map_err(|e| anyhow::anyhow!("load: {:?}", e))?;

    println!("Project v{} (engine v{})", doc.version, doc.engine_version);
    println!("Sources: {}", doc.sources.len());
    println!("Stitches: {}", doc.stitches.len());
    println!("Annotations: {}", doc.annotations.len());
    println!(
        "Canvas: {}x{}",
        doc.total_canvas_width(),
        doc.total_canvas_height()
    );

    let positions = project::compute_source_positions_i64(&doc);
    for (id, x, y) in &positions {
        if let Some(s) = doc.sources.iter().find(|s| &s.id == id) {
            println!(
                "  {} at ({}, {}) {}x{}",
                s.local_path, x, y, s.width, s.height
            );
        }
    }

    Ok(())
}

fn cmd_project_validate(path: &Path) -> Result<(), anyhow::Error> {
    let doc = project::load_project(path)
        .map_err(|error| anyhow::anyhow!("project is invalid: {error}"))?;
    project::validate_project(&doc)
        .map_err(|error| anyhow::anyhow!("project is invalid: {error}"))?;
    println!("Project is valid");
    Ok(())
}

fn cmd_project_recover(path: &Path) -> Result<(), anyhow::Error> {
    let doc = project::recover_project(path).map_err(|e| anyhow::anyhow!("recover: {:?}", e))?;
    println!("Recovered project with {} sources", doc.sources.len());
    Ok(())
}

fn cmd_project_info(path: &Path) -> Result<(), anyhow::Error> {
    let doc = project::load_project(path).map_err(|e| anyhow::anyhow!("load: {:?}", e))?;

    println!("== Project Info ==");
    println!("Version: {}", doc.version);
    println!("Engine:  {}", doc.engine_version);
    println!();

    println!("-- Sources ({}) --", doc.sources.len());
    for s in &doc.sources {
        println!(
            "  {} :: {} {}x{} orientation={}",
            s.id, s.local_path, s.width, s.height, s.orientation
        );
        let hash_preview: String = s.content_hash.chars().take(24).collect();
        if !hash_preview.is_empty() {
            println!("    hash: {}...", hash_preview);
        }
    }

    println!();
    println!("-- Stitches ({}) --", doc.stitches.len());
    for st in &doc.stitches {
        println!("  {}", st.id);
        println!(
            "    {}/{:?} conf={:.3} overlap={}",
            st.above_source_id,
            st.alignment.status,
            st.alignment.confidence,
            st.alignment.overlap_height
        );
        println!(
            "    offset=({},{}) adjustment=({},{})",
            st.alignment.offset_x,
            st.alignment.offset_y,
            st.manual_offset_adjustment.0,
            st.manual_offset_adjustment.1
        );
        if !st.floating_masks.is_empty() {
            println!("    floating masks: {}", st.floating_masks.len());
        }
    }

    println!();
    println!("-- Annotations ({}) --", doc.annotations.len());
    for a in &doc.annotations {
        println!(
            "  {} {:?} pos=({},{}) visible={}",
            a.id, a.annotation_type, a.geometry.x, a.geometry.y, a.visible
        );
    }

    println!();
    println!("-- Export --");
    println!("  format: {:?}", doc.export_settings.format);
    println!("  borders: {}", doc.export_settings.include_borders);

    let positions = project::compute_source_positions_i64(&doc);
    println!();
    println!("-- Computed Layout --");
    for (_id, x, y) in &positions {
        println!("  ({}, {})", x, y);
    }
    println!(
        "  Total canvas: {}x{}",
        doc.total_canvas_width(),
        doc.total_canvas_height()
    );

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rss_status_field_parses_kib_values() {
        assert_eq!(
            rss_status_field("VmRSS"),
            current_rss_kib(),
            "VmRSS parsing must match the live reader"
        );
        assert_eq!(
            rss_status_field("VmHWM"),
            peak_rss_kib(),
            "VmHWM parsing must match the live reader"
        );
        assert!(current_rss_kib().is_some_and(|value| value > 0));
    }

    #[test]
    fn benchmark_stats_use_interpolated_percentiles_and_mad() {
        let stats = summarize_millis(&[1.0, 2.0, 3.0, 4.0]).unwrap();
        assert_eq!(stats.sample_count, 4);
        assert_eq!(stats.median_millis, 2.5);
        assert!((stats.p90_millis - 3.7).abs() < f64::EPSILON);
        assert!((stats.p95_millis - 3.85).abs() < f64::EPSILON * 4.0);
        assert_eq!(stats.mad_millis, 1.0);

        let singleton = summarize_millis(&[12.0]).unwrap();
        assert_eq!(singleton.median_millis, 12.0);
        assert_eq!(singleton.p90_millis, 12.0);
        assert_eq!(singleton.p95_millis, 12.0);
        assert_eq!(singleton.mad_millis, 0.0);
    }

    #[test]
    fn benchmark_stats_reject_empty_non_finite_and_negative_samples() {
        assert!(summarize_millis(&[]).is_err());
        assert!(summarize_millis(&[f64::NAN]).is_err());
        assert!(summarize_millis(&[f64::INFINITY]).is_err());
        assert!(summarize_millis(&[-1.0]).is_err());
    }

    #[test]
    fn repeated_benchmark_samples_require_explicit_release_mode() {
        let error = validate_benchmark_options(0.5, 1, 3, false, false, 1, 0.1).unwrap_err();
        assert!(error.to_string().contains("--release-timing"));
        let error = validate_benchmark_options(0.5, 0, 1, false, true, 2, 0.1).unwrap_err();
        assert!(error.to_string().contains("--release-timing"));
    }

    #[test]
    fn historical_benchmark_baseline_remains_readable() {
        let bytes = std::fs::read("../../fixtures/baseline.json").unwrap();
        let mut value: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        let object = value.as_object_mut().unwrap();
        object.remove("benchmarkSchemaVersion");
        object.remove("timing");
        let report: BenchmarkReport = serde_json::from_value(value).unwrap();
        assert_eq!(report.benchmark_schema_version, 1);
        assert!(report.timing.is_none());
        assert_eq!(report.category_count, 6);
    }

    #[test]
    fn warmed_report_serializes_explicit_profile_and_statistics() {
        let stats = summarize_millis(&[1.0, 2.0, 3.0]).unwrap();
        let timing = BenchmarkTimingReport {
            metadata: benchmark_metadata("release"),
            warmup_samples: 2,
            measured_samples: 3,
            wall_clock_millis: 20.0,
            total: stats.clone(),
            categories: Vec::new(),
            peak_rss_kib: Some(1024),
            peak_rss_delta_kib: Some(256),
            cancellation: Some(stats),
            cancellation_probe_category: Some("ordinary-scrolls/light".into()),
        };
        let json = serde_json::to_value(&timing).unwrap();
        assert_eq!(json["metadata"]["profile"], "release");
        assert_eq!(json["warmupSamples"], 2);
        assert_eq!(json["measuredSamples"], 3);
        assert!(json["total"]["p95Millis"].is_number());
        assert_eq!(json["peakRssDeltaKib"], 256);
    }

    #[test]
    fn warmed_baseline_comparison_is_one_sided() {
        let expected = summarize_millis(&[10.0, 10.0, 10.0]).unwrap();
        let improvement = summarize_millis(&[8.0, 8.0, 8.0]).unwrap();
        assert!(compare_metric_stats("test", &expected, &improvement, 0.10).is_ok());

        let regression = summarize_millis(&[10.0, 10.0, 12.0]).unwrap();
        let error = compare_metric_stats("test", &expected, &regression, 0.10).unwrap_err();
        assert!(error.to_string().contains("regressed"));
    }

    struct TestDirectory(PathBuf);

    impl TestDirectory {
        fn new() -> Self {
            let path =
                std::env::temp_dir().join(format!("stitch-cli-test-{}", uuid::Uuid::new_v4()));
            std::fs::create_dir(&path).unwrap();
            Self(path)
        }

        fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for TestDirectory {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn make_test_image(path: &Path, width: u32, height: u32, color: [u8; 4]) {
        let image = image::RgbaImage::from_pixel(width, height, image::Rgba(color));
        image.save(path).unwrap();
    }

    fn synthetic_benchmark_report(total_millis: f64) -> BenchmarkReport {
        BenchmarkReport {
            benchmark_schema_version: CURRENT_BENCHMARK_SCHEMA_VERSION,
            fixture_count: 1,
            category_count: 1,
            total_millis,
            categories: vec![BenchmarkCategoryResult {
                category: "synthetic".into(),
                source_count: 1,
                group_count: 1,
                expected_group_count: 1,
                group_order: vec![vec![0]],
                statuses: Vec::new(),
                offsets_y: Vec::new(),
                seam_hashes: Vec::new(),
                decode_millis: total_millis / 5.0,
                grouping_millis: total_millis / 5.0,
                alignment_millis: total_millis / 5.0,
                stitch_millis: total_millis / 5.0,
                total_millis,
                expected_match: true,
                rss_high_water_delta_kib: Some(4),
            }],
            baseline_rss_kib: Some(100),
            peak_rss_kib: Some(120),
            cancellation_latency_millis: None,
            cancellation_probe_category: Some("synthetic".into()),
            timing: None,
        }
    }

    #[test]
    fn warmed_aggregation_excludes_discarded_warmup_runs() {
        let measured = vec![
            synthetic_benchmark_report(10.0),
            synthetic_benchmark_report(20.0),
        ];
        let report = aggregate_benchmark_runs(&measured, 3, "release", &[], 42.0).unwrap();
        let timing = report.timing.unwrap();
        assert_eq!(timing.warmup_samples, 3);
        assert_eq!(timing.measured_samples, 2);
        assert_eq!(timing.total.median_millis, 15.0);
        assert_eq!(report.total_millis, 15.0);
    }

    #[test]
    fn benchmark_accepts_the_documented_positional_fixture_directory() {
        let cli = Cli::try_parse_from(["stitch-cli", "benchmark", "custom-fixtures"]).unwrap();

        let Commands::Benchmark {
            fixtures_dir,
            json,
            baseline,
            baseline_path,
            baseline_tolerance,
            cancel_probe,
            warmup_samples,
            samples,
            release_timing,
            cancel_samples,
            max_regression,
        } = cli.command
        else {
            panic!("expected benchmark command");
        };
        assert_eq!(fixtures_dir, PathBuf::from("custom-fixtures"));
        assert!(!json);
        assert!(baseline.is_none());
        assert!(baseline_path.is_none());
        assert_eq!(baseline_tolerance, 0.50);
        assert!(!cancel_probe);
        assert_eq!(warmup_samples, 0);
        assert_eq!(samples, 1);
        assert!(!release_timing);
        assert_eq!(cancel_samples, 1);
        assert_eq!(max_regression, 0.10);
    }

    #[test]
    fn benchmark_accepts_json_flag() {
        let cli = Cli::try_parse_from(["stitch-cli", "benchmark", "--json"]).unwrap();

        let Commands::Benchmark { json, .. } = cli.command else {
            panic!("expected benchmark command");
        };
        assert!(json);
    }

    #[test]
    fn align_accepts_diagnostic_dump_directory() {
        let cli = Cli::try_parse_from([
            "stitch-cli",
            "align",
            "above.png",
            "below.png",
            "--dump",
            "diagnostics",
        ])
        .unwrap();

        let Commands::Align { dump, .. } = cli.command else {
            panic!("expected align command");
        };
        assert_eq!(dump, Some(PathBuf::from("diagnostics")));
    }

    #[test]
    fn benchmark_rejects_fixture_directory_without_manifests() {
        let directory = TestDirectory::new();
        let error = cmd_benchmark(
            directory.path(),
            BenchmarkOptions {
                json: true,
                baseline: None,
                baseline_path: None,
                baseline_tolerance: 0.2,
                cancel_probe: false,
                warmup_samples: 0,
                samples: 1,
                release_timing: false,
                cancel_samples: 1,
                max_regression: 0.1,
            },
        )
        .unwrap_err();
        assert!(error.to_string().contains("No fixture manifests found"));
    }

    #[test]
    fn sweep_accepts_comma_delimited_parameter_sets() {
        let cli = Cli::try_parse_from([
            "stitch-cli",
            "sweep",
            "above.png",
            "below.png",
            "--min-overlap",
            "0.1,0.25",
            "--confidence",
            "0.6,0.9",
            "--max-horizontal-shift",
            "2,8",
        ])
        .unwrap();

        let Commands::Sweep {
            min_overlap,
            confidence,
            max_horizontal_shift,
            ..
        } = cli.command
        else {
            panic!("expected sweep command");
        };
        assert_eq!(min_overlap, vec![0.1, 0.25]);
        assert_eq!(confidence, vec![0.6, 0.9]);
        assert_eq!(max_horizontal_shift, vec![2, 8]);
    }

    #[test]
    fn compare_detects_alpha_channel_differences() {
        let directory = TestDirectory::new();
        let actual = directory.path().join("actual.png");
        let expected = directory.path().join("expected.png");
        make_test_image(&actual, 2, 2, [10, 20, 30, 255]);
        make_test_image(&expected, 2, 2, [10, 20, 30, 0]);

        let error = cmd_compare(&actual, &expected, 0.0).unwrap_err();

        assert!(error.to_string().contains("exceeds tolerance"));
    }

    #[test]
    fn align_dump_writes_all_diagnostic_pngs() {
        let directory = TestDirectory::new();
        let above = directory.path().join("above.png");
        let below = directory.path().join("below.png");
        let dump = directory.path().join("diagnostics");
        let pattern = image::RgbaImage::from_fn(32, 32, |x, y| {
            image::Rgba([
                ((x * 17 + y * 3) % 255) as u8,
                ((x * 5 + y * 19) % 255) as u8,
                ((x * 11 + y * 7) % 255) as u8,
                255,
            ])
        });
        pattern.save(&above).unwrap();
        pattern.save(&below).unwrap();

        cmd_align(&above, &below, false, Some(&dump)).unwrap();

        for name in [
            "diff.png",
            "correlation-peaks.png",
            "seam-overlay.png",
            "motion-classification.png",
        ] {
            assert!(dump.join(name).is_file(), "missing diagnostic {name}");
        }
    }

    #[test]
    fn stitch_rejects_a_corrupt_image_instead_of_substituting_a_placeholder() {
        let test_directory = TestDirectory::new();
        let input_directory = test_directory.path().join("input");
        std::fs::create_dir(&input_directory).unwrap();
        std::fs::write(input_directory.join("broken.png"), b"not an image").unwrap();
        make_test_image(&input_directory.join("valid.png"), 32, 32, [1, 2, 3, 255]);

        let result = cmd_stitch_project_silent(
            &input_directory,
            &test_directory.path().join("output.png"),
            CompositionMode::Vertical,
            None,
        );

        assert!(result.unwrap_err().to_string().contains("failed to decode"));
    }

    #[test]
    fn smart_stitch_refuses_a_rejected_alignment() {
        let test_directory = TestDirectory::new();
        let input_directory = test_directory.path().join("input");
        std::fs::create_dir(&input_directory).unwrap();
        make_test_image(&input_directory.join("01.png"), 8, 8, [1, 2, 3, 255]);
        make_test_image(&input_directory.join("02.png"), 8, 8, [4, 5, 6, 255]);

        let result = cmd_stitch_project_silent(
            &input_directory,
            &test_directory.path().join("output.png"),
            CompositionMode::SmartVertical,
            None,
        );

        assert!(result.unwrap_err().to_string().contains("was rejected"));
    }

    #[test]
    fn smart_transient_second_join_keeps_signed_auto_seam_source_local_through_render() {
        let test_directory = TestDirectory::new();
        let input_directory = test_directory.path().join("input");
        std::fs::create_dir(&input_directory).unwrap();
        let source = GrayImage::from_fn(100, 240, |x, y| {
            let mut value = x
                .wrapping_mul(747_796_405)
                .wrapping_add(y.wrapping_mul(2_891_336_453))
                .wrapping_add(17);
            value ^= value >> 16;
            value = value.wrapping_mul(2_246_822_519);
            image::Luma([(value ^ (value >> 13)) as u8])
        });
        let frame_origins = [(0, 0), (4, 40), (0, 80)];
        let paths = frame_origins.map(|(x, y)| {
            let path = input_directory.join(format!("{y:03}.png"));
            image::imageops::crop_imm(&source, x, y, 96, 160)
                .to_image()
                .save(&path)
                .unwrap();
            path
        });
        let (mut document, images) =
            transient_document(&paths, CompositionMode::SmartVertical).unwrap();

        let stitches = analyze_transient_stitches(&document.sources, &images).unwrap();

        assert_eq!(stitches.len(), 2);
        let second = &stitches[1];
        assert_eq!(second.above_source_id, document.sources[1].id);
        assert_eq!(second.alignment.offset_x, -4);
        let expected_second_seam = seam::compute_auto_seam_path(
            &images[1].to_luma8(),
            &images[2].to_luma8(),
            second.alignment.offset_y,
            second.alignment.offset_x,
        );
        assert!(!expected_second_seam.is_empty());
        assert_eq!(second.seam_path, expected_second_seam);
        let seam_point = expected_second_seam[expected_second_seam.len() / 2];

        for (path, color) in
            paths
                .iter()
                .zip([[255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255]])
        {
            make_test_image(path, 96, 160, color);
        }

        document.stitches = stitches;
        document.rebuild_source_placements();
        let above_placement = document
            .resolved_source_placements()
            .into_iter()
            .find(|placement| placement.source_id == document.sources[1].id)
            .unwrap();
        let bounds = document.canvas_bounds();
        let seam_x = above_placement.x - bounds.min_x + seam_point.0.round() as i64;
        let seam_y = above_placement.y - bounds.min_y + seam_point.1.round() as i64;
        let output = test_directory.path().join("second-join.png");
        let options = stitch_render::CompositeOptions {
            memory_budget_mb: 8,
            enable_floating_removal: false,
            enable_annotations: false,
            ..stitch_render::CompositeOptions::default()
        };

        stitch_render::tiled_canvas::render_to_file(Path::new("."), &document, &output, &options)
            .unwrap();

        let rendered = image::open(output).unwrap().into_rgba8();
        assert_eq!(rendered.width(), document.total_canvas_width());
        assert_eq!(rendered.height(), document.total_canvas_height());
        assert_eq!(
            *rendered.get_pixel(seam_x as u32, (seam_y - 1) as u32),
            image::Rgba([0, 255, 0, 255])
        );
        assert_eq!(
            *rendered.get_pixel(seam_x as u32, seam_y as u32),
            image::Rgba([0, 0, 255, 255])
        );
    }

    #[test]
    fn vertical_stitch_writes_a_vertically_composed_image() {
        let test_directory = TestDirectory::new();
        let input_directory = test_directory.path().join("input");
        std::fs::create_dir(&input_directory).unwrap();
        make_test_image(&input_directory.join("01.png"), 4, 2, [1, 2, 3, 255]);
        make_test_image(&input_directory.join("02.png"), 3, 5, [4, 5, 6, 255]);
        let output = test_directory.path().join("vertical.png");

        cmd_stitch_project_silent(&input_directory, &output, CompositionMode::Vertical, None)
            .unwrap();

        let rendered = image::open(output).unwrap();
        assert_eq!((rendered.width(), rendered.height()), (4, 7));
    }

    #[test]
    fn horizontal_stitch_writes_a_horizontally_composed_image() {
        let test_directory = TestDirectory::new();
        let input_directory = test_directory.path().join("input");
        std::fs::create_dir(&input_directory).unwrap();
        make_test_image(&input_directory.join("01.png"), 4, 2, [1, 2, 3, 255]);
        make_test_image(&input_directory.join("02.png"), 3, 5, [4, 5, 6, 255]);
        let output = test_directory.path().join("horizontal.png");

        cmd_stitch_project_silent(&input_directory, &output, CompositionMode::Horizontal, None)
            .unwrap();

        let rendered = image::open(output).unwrap();
        assert_eq!((rendered.width(), rendered.height()), (7, 5));
    }

    #[test]
    fn reorder_paths_rejects_duplicate_indexes() {
        let paths = vec![PathBuf::from("a.png"), PathBuf::from("b.png")];

        let result = reorder_paths(&paths, &[0, 0]);

        assert!(result.unwrap_err().to_string().contains("duplicate index"));
    }

    #[test]
    fn mockup_subcommand_parses_flags_and_renders_image_and_project() {
        let cli = Cli::try_parse_from([
            "stitch-cli",
            "mockup",
            "--input",
            "in.png",
            "--preset",
            "browser-window",
            "--output",
            "out.png",
            "--fit",
            "cover",
            "--no-annotations",
        ])
        .expect("mockup CLI args should parse");
        assert!(matches!(
            cli.command,
            Commands::Mockup {
                preset: CliMockupPreset::BrowserWindow,
                fit: CliMockupFitMode::Cover,
                no_annotations: true,
                ..
            }
        ));
        assert!(Cli::try_parse_from([
            "stitch-cli",
            "mockup",
            "--input",
            "in.png",
            "--preset",
            "invalid-device",
            "--output",
            "out.png",
        ])
        .is_err());

        let dir = TestDirectory::new();
        let standalone = dir.path().join("standalone.png");
        make_test_image(&standalone, 304, 628, [25, 190, 220, 255]);
        let image_out = dir.path().join("phone.png");
        cmd_mockup(
            &standalone,
            stitch_render::mockup::DeviceMockupPreset::PhonePortrait,
            &image_out,
            stitch_render::mockup::MockupFitMode::CoverTop,
            true,
            256,
            false,
        )
        .expect("standalone image mockup");
        let rendered_image = image::open(&image_out).unwrap().into_rgba8();
        assert_eq!(
            (rendered_image.width(), rendered_image.height()),
            (800, 1600)
        );
        let phone_spec = stitch_render::mockup::DeviceMockupPreset::PhonePortrait.spec();
        assert_eq!(
            *rendered_image.get_pixel(
                phone_spec.screen_left + phone_spec.screen_width / 2,
                phone_spec.screen_top + phone_spec.screen_height / 2
            ),
            image::Rgba([25, 190, 220, 255])
        );

        let laptop_out = dir.path().join("laptop.png");
        cmd_mockup(
            &standalone,
            stitch_render::mockup::DeviceMockupPreset::DesktopLaptop,
            &laptop_out,
            stitch_render::mockup::MockupFitMode::Contain,
            true,
            256,
            true,
        )
        .expect("desktop-laptop mockup with JSON output");
        let rendered_laptop = image::open(&laptop_out).unwrap().into_rgba8();
        assert_eq!(
            (rendered_laptop.width(), rendered_laptop.height()),
            (1800, 1160)
        );

        let project_dir = dir.path().join("project");
        let source_path = dir.path().join("source.png");
        make_test_image(&source_path, 936, 596, [40, 80, 160, 255]);
        let mut doc = project::create_project(
            &[IngestSource {
                source_path: source_path.to_string_lossy().into(),
                source_platform: "cli".into(),
                original_reference: None,
                captured_at_utc: None,
            }],
            &project_dir,
            true,
            CompositionMode::Vertical,
        )
        .expect("create test project");
        doc.annotations.push(Annotation {
            id: uuid::Uuid::new_v4(),
            annotation_type: AnnotationType::Rectangle,
            geometry: AnnotationGeometry {
                x: 200.0,
                y: 100.0,
                width: 536.0,
                height: 396.0,
                points: None,
                rotation: 0.0,
            },
            style: AnnotationStyle {
                color: "#00ff00".into(),
                stroke_width: 4.0,
                fill_color: Some("#00ff00".into()),
                font_size: None,
                opacity: 1.0,
                blur_radius: 0.0,
                pixelate_block_size: 1.0,
            },
            text: None,
            z_order: 0,
            visible: true,
        });
        project::save_project(&doc, &project_dir).expect("save project");

        let browser_spec = stitch_render::mockup::DeviceMockupPreset::BrowserWindow.spec();
        let cx = browser_spec.screen_left + browser_spec.screen_width / 2;
        let cy = browser_spec.screen_top + browser_spec.screen_height / 2;

        let proj_out_ann = dir.path().join("browser-ann.png");
        cmd_mockup(
            &project_dir,
            stitch_render::mockup::DeviceMockupPreset::BrowserWindow,
            &proj_out_ann,
            stitch_render::mockup::MockupFitMode::Contain,
            true,
            256,
            false,
        )
        .expect("project mockup with annotations");
        let img_ann = image::open(&proj_out_ann).unwrap().into_rgba8();
        assert_eq!((img_ann.width(), img_ann.height()), (1600, 1120));
        assert_eq!(*img_ann.get_pixel(cx, cy), image::Rgba([0, 255, 0, 255]));

        let proj_out_no_ann = dir.path().join("browser-no-ann.png");
        cmd_mockup(
            &project_dir,
            stitch_render::mockup::DeviceMockupPreset::BrowserWindow,
            &proj_out_no_ann,
            stitch_render::mockup::MockupFitMode::Contain,
            false,
            256,
            false,
        )
        .expect("project mockup without annotations");
        let img_no_ann = image::open(&proj_out_no_ann).unwrap().into_rgba8();
        assert_eq!(
            *img_no_ann.get_pixel(cx, cy),
            image::Rgba([40, 80, 160, 255])
        );
    }

    #[test]
    fn render_command_honors_flatten_annotations_and_export_override_flags() {
        let cli = Cli::try_parse_from([
            "stitch-cli",
            "render",
            "proj",
            "--output",
            "out.webp",
            "--format",
            "webp",
            "--max-dimension",
            "512",
            "--borders",
            "--no-annotations",
            "--memory-budget-mb",
            "64",
        ])
        .expect("render CLI flags should parse");
        assert!(matches!(
            cli.command,
            Commands::Render {
                format: Some(CliExportFormat::Webp),
                max_dimension: Some(512),
                borders: true,
                no_annotations: true,
                memory_budget_mb: 64,
                ..
            }
        ));

        let dir = TestDirectory::new();
        let project_dir = dir.path().join("project");
        let src = dir.path().join("src.png");
        make_test_image(&src, 64, 64, [20, 40, 80, 255]);
        let mut doc = project::create_project(
            &[IngestSource {
                source_path: src.to_string_lossy().into(),
                source_platform: "cli".into(),
                original_reference: None,
                captured_at_utc: None,
            }],
            &project_dir,
            true,
            CompositionMode::Vertical,
        )
        .expect("create project");
        doc.annotations.push(Annotation {
            id: uuid::Uuid::new_v4(),
            annotation_type: AnnotationType::Rectangle,
            geometry: AnnotationGeometry {
                x: 8.0,
                y: 8.0,
                width: 48.0,
                height: 48.0,
                points: None,
                rotation: 0.0,
            },
            style: AnnotationStyle {
                color: "#00ff00".into(),
                stroke_width: 2.0,
                fill_color: Some("#00ff00".into()),
                font_size: None,
                opacity: 1.0,
                blur_radius: 0.0,
                pixelate_block_size: 1.0,
            },
            text: None,
            z_order: 0,
            visible: true,
        });
        // Persist flatten_annotations = false; default render must honor it.
        doc.export_settings.flatten_annotations = false;
        project::save_project(&doc, &project_dir).expect("save project");

        let unflattened_out = dir.path().join("unflattened.png");
        cmd_render(
            &project_dir,
            &unflattened_out,
            &RenderCommandOptions::default(),
        )
        .expect("render with flatten_annotations=false");
        let unflattened = image::open(&unflattened_out).unwrap().into_rgba8();
        assert_eq!(*unflattened.get_pixel(32, 32), Rgba([20, 40, 80, 255]));

        // Persist flatten_annotations = true; render as WebP, and verify --no-annotations overrides.
        doc.export_settings.flatten_annotations = true;
        project::save_project(&doc, &project_dir).expect("save project");
        let webp_out = dir.path().join("flattened.webp");
        cmd_render(
            &project_dir,
            &webp_out,
            &RenderCommandOptions {
                format: Some(CliExportFormat::Webp),
                ..RenderCommandOptions::default()
            },
        )
        .expect("render WebP");
        let probed = stitch_formats::probe_image_metadata(&webp_out).expect("probe WebP");
        assert_eq!(probed.mime_type, "image/webp");
        let webp_img = stitch_formats::decode_image(&webp_out)
            .unwrap()
            .into_rgba8();
        assert_eq!(*webp_img.get_pixel(32, 32), Rgba([0, 255, 0, 255]));

        let suppressed_out = dir.path().join("suppressed.png");
        cmd_render(
            &project_dir,
            &suppressed_out,
            &RenderCommandOptions {
                no_annotations: true,
                ..RenderCommandOptions::default()
            },
        )
        .expect("render with --no-annotations");
        let suppressed = image::open(&suppressed_out).unwrap().into_rgba8();
        assert_eq!(*suppressed.get_pixel(32, 32), Rgba([20, 40, 80, 255]));
    }

    fn patterned_scroll_source(width: u32, height: u32) -> GrayImage {
        GrayImage::from_fn(width, height, |x, y| {
            let mut value = x
                .wrapping_mul(747_796_405)
                .wrapping_add(y.wrapping_mul(2_891_336_453))
                .wrapping_add(29);
            value ^= value >> 16;
            value = value.wrapping_mul(2_246_822_519);
            image::Luma([(value ^ (value >> 13)) as u8])
        })
    }

    #[test]
    fn stitch_supports_webp_floating_mode_auto_order_and_skips_unsupported_containers() {
        let cli = Cli::try_parse_from([
            "stitch-cli",
            "stitch",
            "shots",
            "--output",
            "out.webp",
            "--format",
            "webp",
            "--floating-mode",
            "keep-one",
            "--auto-order",
        ])
        .expect("stitch CLI flags should parse");
        assert!(matches!(
            cli.command,
            Commands::Stitch {
                format: CliExportFormat::Webp,
                floating_mode: CliFloatingMode::KeepOne,
                auto_order: true,
                ..
            }
        ));

        let dir = TestDirectory::new();
        let input_dir = dir.path().join("input");
        std::fs::create_dir(&input_dir).unwrap();
        let doc_img = patterned_scroll_source(96, 240);
        // Deliberately save out of lexicographical order (bottom slice named "a", top named "b").
        image::imageops::crop_imm(&doc_img, 0, 40, 96, 160)
            .to_image()
            .save(input_dir.join("a_second.png"))
            .unwrap();
        image::imageops::crop_imm(&doc_img, 0, 0, 96, 160)
            .to_image()
            .save(input_dir.join("b_first.png"))
            .unwrap();
        // Unsupported containers in the same directory must be skipped with a warning,
        // not abort the batch.
        std::fs::write(input_dir.join("ignored.avif"), b"not-decoded").unwrap();
        std::fs::write(input_dir.join("ignored.heic"), b"not-decoded").unwrap();

        let output = input_dir.join("stitched.webp");
        // Seed an existing output file inside input_dir to verify canonical exclusion.
        make_test_image(&output, 4, 4, [255, 0, 0, 255]);
        let non_canonical_output = input_dir.join(".").join("stitched.webp");

        cmd_stitch_project_with_options(
            &input_dir,
            &non_canonical_output,
            StitchCommandOptions {
                mode: CompositionMode::SmartVertical,
                order: None,
                format: CliExportFormat::Webp,
                quality: 92,
                max_dimension: None,
                slice_height: None,
                floating_mode: FloatingControlMode::KeepOneRepresentative,
                auto_order: true,
                announce: false,
            },
        )
        .expect("auto-order WebP stitch should succeed");

        let probed = stitch_formats::probe_image_metadata(&output).expect("probe stitched WebP");
        assert_eq!(probed.mime_type, "image/webp");
        assert_eq!(probed.width, 96);
        assert!((probed.height as i32 - 200).abs() <= 2, "got {:?}", probed);
    }

    #[test]
    fn project_analyze_and_video_and_group_json_commands_work_end_to_end() {
        let cli_analyze =
            Cli::try_parse_from(["stitch-cli", "project", "analyze", "proj", "--json"])
                .expect("project analyze args");
        assert!(matches!(
            cli_analyze.command,
            Commands::Project {
                cmd: ProjectCommand::Analyze { json: true, .. }
            }
        ));
        let cli_video = Cli::try_parse_from([
            "stitch-cli",
            "video",
            "frames",
            "--frame-interval-ms",
            "150",
            "--json",
        ])
        .expect("video args");
        assert!(matches!(
            cli_video.command,
            Commands::Video {
                frame_interval_ms: 150,
                json: true,
                ..
            }
        ));
        let cli_group = Cli::try_parse_from(["stitch-cli", "group", "shots", "--json"])
            .expect("group --json args");
        assert!(matches!(
            cli_group.command,
            Commands::Group { json: true, .. }
        ));
        let cli_laptop = Cli::try_parse_from([
            "stitch-cli",
            "mockup",
            "--input",
            "in.png",
            "--preset",
            "desktop-laptop",
            "--output",
            "out.png",
            "--json",
        ])
        .expect("mockup desktop-laptop --json args");
        assert!(matches!(
            cli_laptop.command,
            Commands::Mockup {
                preset: CliMockupPreset::DesktopLaptop,
                json: true,
                ..
            }
        ));

        let dir = TestDirectory::new();
        let doc_img = patterned_scroll_source(96, 260);
        let frames_dir = dir.path().join("frames");
        std::fs::create_dir(&frames_dir).unwrap();
        let f0 = frames_dir.join("00.png");
        let f1 = frames_dir.join("01.png");
        let f2 = frames_dir.join("02.png");
        let f3 = frames_dir.join("03.png");
        image::imageops::crop_imm(&doc_img, 0, 0, 96, 160)
            .to_image()
            .save(&f0)
            .unwrap();
        image::imageops::crop_imm(&doc_img, 0, 0, 96, 160)
            .to_image()
            .save(&f1)
            .unwrap();
        image::imageops::crop_imm(&doc_img, 0, 40, 96, 160)
            .to_image()
            .save(&f2)
            .unwrap();
        image::imageops::crop_imm(&doc_img, 0, 80, 96, 160)
            .to_image()
            .save(&f3)
            .unwrap();
        // Unsupported container should be skipped cleanly in video/group scans.
        std::fs::write(frames_dir.join("99.heif"), b"unsupported").unwrap();

        cmd_video(
            &frames_dir,
            &VideoCommandOptions {
                frame_interval_ms: 100,
                min_overlap: 0.35,
                max_overlap: 0.90,
                pause_ms: 500,
                accept_review: false,
                json: true,
            },
        )
        .expect("video command should analyze frames");

        cmd_group(&frames_dir, None, true).expect("group --json should succeed");

        let project_dir = dir.path().join("analyzed-project");
        let initial = project::create_project(
            &[
                IngestSource {
                    source_path: f0.to_string_lossy().into(),
                    source_platform: "cli".into(),
                    original_reference: None,
                    captured_at_utc: None,
                },
                IngestSource {
                    source_path: f2.to_string_lossy().into(),
                    source_platform: "cli".into(),
                    original_reference: None,
                    captured_at_utc: None,
                },
            ],
            &project_dir,
            true,
            CompositionMode::SmartVertical,
        )
        .expect("create project for analyze");
        assert!(initial.stitches.is_empty());

        cmd_project_analyze(&project_dir, true).expect("project analyze should succeed");
        let analyzed = project::load_project(&project_dir).expect("reload analyzed project");
        assert_eq!(analyzed.stitches.len(), 1);
        assert_eq!(
            analyzed.stitches[0].alignment.status,
            AlignmentStatus::Accepted
        );
        assert!((analyzed.stitches[0].alignment.offset_y - 40).abs() <= 1);
        assert!(!analyzed.stitches[0].seam_path.is_empty());
        assert_eq!(analyzed.total_canvas_height(), 200);
    }
}
