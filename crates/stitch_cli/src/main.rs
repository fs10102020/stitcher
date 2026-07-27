use anyhow::Context;
use chrono::{TimeZone, Utc};
use clap::{Parser, Subcommand, ValueEnum};
use image::{DynamicImage, GrayImage, Rgba, RgbaImage};
use std::io::Write;
use std::path::{Path, PathBuf};
use tracing_subscriber::EnvFilter;

use stitch_cli::fixture::{canonical_seam_hash, FixtureManifest};
use stitch_core::alignment;
use stitch_core::analysis;
use stitch_core::floating;
use stitch_core::grouping;
use stitch_core::project;
use stitch_core::seam;
use stitch_core::types::*;

type CanvasLayout = (Vec<(u32, u32)>, u32, u32);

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
    },
    Stitch {
        directory: PathBuf,
        #[arg(long, default_value = "result.png")]
        output: PathBuf,
        #[arg(long, value_enum, default_value = "smart-vertical")]
        mode: CliCompositionMode,
        #[arg(long)]
        order: Option<Vec<usize>>,
        /// Keep the legacy direct compositor instead of the transient project renderer.
        #[arg(long)]
        plain: bool,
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
        Commands::Group { directory, output } => cmd_group(&directory, output.as_deref()),
        Commands::Stitch {
            directory,
            output,
            mode,
            order,
            plain,
        } => cmd_stitch_command(&directory, &output, mode.into(), order.as_deref(), plain),
        Commands::Benchmark {
            fixtures_dir,
            json,
            baseline,
            baseline_path,
            baseline_tolerance,
        } => cmd_benchmark(
            &fixtures_dir,
            json,
            baseline,
            baseline_path.as_deref(),
            baseline_tolerance,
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
        } => cmd_render(&project_dir, &output),
        Commands::Project { cmd } => match cmd {
            ProjectCommand::Create { paths, output } => {
                cmd_project_create(&paths, output.as_deref())
            }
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
            Err(e) => println!("{}: ERROR {}", path.display(), e),
        }
        println!();
    }
    Ok(())
}

fn cmd_group(directory: &Path, output: Option<&Path>) -> Result<(), anyhow::Error> {
    let image_paths = collect_image_paths(directory)?;

    if image_paths.is_empty() {
        println!("No images found in {}", directory.display());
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

    let groups = grouping::group_screenshots(&sources, &image_paths);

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

    println!("Found {} images in {} groups", sources.len(), groups.len());
    for (g_idx, group) in groups.iter().enumerate() {
        println!("\nGroup {} ({} images):", g_idx + 1, group.len());
        for &idx in group {
            println!("  {}", image_paths[idx].display());
        }
    }

    Ok(())
}

fn cmd_stitch_plain(
    directory: &Path,
    output: &Path,
    mode: CompositionMode,
    order: Option<&[usize]>,
) -> Result<(), anyhow::Error> {
    let mut image_paths = collect_image_paths(directory)?;
    image_paths.retain(|path| path != output);

    if image_paths.len() < 2 {
        anyhow::bail!("Need at least 2 images, found {}", image_paths.len());
    }

    if let Some(order) = order {
        image_paths = reorder_paths(&image_paths, order)?;
    }

    println!("Loading {} images...", image_paths.len());
    let images = image_paths
        .iter()
        .map(|path| {
            stitch_formats::decode_image(path)
                .map_err(|error| anyhow::anyhow!("failed to decode {}: {error}", path.display()))
        })
        .collect::<Result<Vec<_>, _>>()?;

    let alignments = if mode == CompositionMode::SmartVertical {
        align_for_stitching(&images)?
    } else {
        Vec::new()
    };
    let (placements, canvas_width, canvas_height) = calculate_layout(&images, &alignments, mode)?;

    println!(
        "\nCompositing {:?} {}x{} canvas...",
        mode, canvas_width, canvas_height
    );

    let mut full = image::RgbaImage::from_pixel(
        canvas_width,
        canvas_height,
        image::Rgba([255, 255, 255, 255]),
    );
    for (image, &(destination_x, destination_y)) in images.iter().zip(&placements) {
        let rgba = image.to_rgba8();
        for (source_x, source_y, pixel) in rgba.enumerate_pixels() {
            full.put_pixel(destination_x + source_x, destination_y + source_y, *pixel);
        }
    }

    atomic_save_png(&full, output)?;
    println!("Saved to {}", output.display());
    Ok(())
}

fn cmd_stitch_command(
    directory: &Path,
    output: &Path,
    mode: CompositionMode,
    order: Option<&[usize]>,
    plain: bool,
) -> Result<(), anyhow::Error> {
    if plain {
        cmd_stitch_plain(directory, output, mode, order)
    } else {
        cmd_stitch_project(directory, output, mode, order)
    }
}

fn cmd_stitch_project(
    directory: &Path,
    output: &Path,
    mode: CompositionMode,
    order: Option<&[usize]>,
) -> Result<(), anyhow::Error> {
    cmd_stitch_project_with_announce(directory, output, mode, order, true)
}

fn cmd_stitch_project_silent(
    directory: &Path,
    output: &Path,
    mode: CompositionMode,
    order: Option<&[usize]>,
) -> Result<(), anyhow::Error> {
    cmd_stitch_project_with_announce(directory, output, mode, order, false)
}

fn cmd_stitch_project_with_announce(
    directory: &Path,
    output: &Path,
    mode: CompositionMode,
    order: Option<&[usize]>,
    announce: bool,
) -> Result<(), anyhow::Error> {
    let mut image_paths = collect_image_paths(directory)?;
    image_paths.retain(|path| path != output);
    if image_paths.len() < 2 {
        anyhow::bail!("Need at least 2 images, found {}", image_paths.len());
    }
    if let Some(order) = order {
        image_paths = reorder_paths(&image_paths, order)?;
    }

    let (mut document, images) = transient_document(&image_paths, mode)?;
    if mode == CompositionMode::SmartVertical {
        document.stitches = analyze_transient_stitches(&document.sources, &images)?;
        document.rebuild_source_placements();
    }

    let options = stitch_render::CompositeOptions {
        enable_annotations: false,
        enable_seams: false,
        enable_floating_removal: false,
        ..stitch_render::CompositeOptions::default()
    };
    stitch_render::tiled_canvas::render_to_file(Path::new("."), &document, output, &options)
        .map_err(|error| anyhow::anyhow!("render: {error}"))?;
    if announce {
        println!(
            "Stitched {} images via transient project ({:?}) to {}",
            document.sources.len(),
            mode,
            output.display()
        );
    }
    Ok(())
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
    for entry in std::fs::read_dir(directory)? {
        let path = entry?.path();
        if path.is_file() && is_supported_image_path(&path) {
            paths.push(path);
        }
    }
    paths.sort();
    Ok(paths)
}

fn is_supported_image_path(path: &Path) -> bool {
    path.extension()
        .and_then(|extension| extension.to_str())
        .is_some_and(|extension| {
            matches!(
                extension.to_ascii_lowercase().as_str(),
                "png" | "jpg" | "jpeg"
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

fn align_for_stitching(
    images: &[image::DynamicImage],
) -> Result<Vec<AlignmentResult>, anyhow::Error> {
    let options = AlignmentOptions {
        enable_floating_detection: true,
        ..Default::default()
    };

    println!("Aligning pairs...");
    let mut results = Vec::with_capacity(images.len().saturating_sub(1));
    for index in 0..images.len().saturating_sub(1) {
        print!("  Pair {}/{}: ", index + 1, images.len() - 1);
        let result = alignment::align_pair(&images[index], &images[index + 1], &options)
            .map_err(|error| anyhow::anyhow!("pair {} alignment failed: {error}", index + 1))?;
        println!(
            "{:?} confidence={:.3} overlap={}",
            result.status, result.confidence, result.overlap_height
        );
        if result.status.is_rejected() {
            anyhow::bail!(
                "pair {} was rejected ({:?}); refusing to create a composite",
                index + 1,
                result.status
            );
        }
        if result.status == AlignmentStatus::ReviewRecommended {
            println!(
                "  Pair {} should be reviewed before relying on this output",
                index + 1
            );
        }
        results.push(result);
    }
    Ok(results)
}

fn calculate_layout(
    images: &[image::DynamicImage],
    alignments: &[AlignmentResult],
    mode: CompositionMode,
) -> Result<CanvasLayout, anyhow::Error> {
    if images.is_empty() {
        anyhow::bail!("cannot calculate a layout without images");
    }
    if mode == CompositionMode::SmartVertical && alignments.len() != images.len().saturating_sub(1)
    {
        anyhow::bail!("smart vertical layout requires one alignment per adjacent pair");
    }

    let mut raw_positions = Vec::with_capacity(images.len());
    let mut current_x = 0i64;
    let mut current_y = 0i64;
    for (index, image) in images.iter().enumerate() {
        raw_positions.push((current_x, current_y));
        if index + 1 == images.len() {
            continue;
        }

        match mode {
            CompositionMode::Vertical => {
                current_y = current_y
                    .checked_add(i64::from(image.height()))
                    .ok_or_else(|| anyhow::anyhow!("vertical canvas height overflow"))?;
            }
            CompositionMode::Horizontal => {
                current_x = current_x
                    .checked_add(i64::from(image.width()))
                    .ok_or_else(|| anyhow::anyhow!("horizontal canvas width overflow"))?;
            }
            CompositionMode::SmartVertical => {
                let alignment = &alignments[index];
                current_x = current_x
                    .checked_add(i64::from(alignment.offset_x))
                    .ok_or_else(|| anyhow::anyhow!("smart layout horizontal offset overflow"))?;
                current_y = current_y
                    .checked_add(i64::from(alignment.offset_y))
                    .ok_or_else(|| anyhow::anyhow!("smart layout vertical offset overflow"))?;
            }
        }
    }

    let min_x = raw_positions.iter().map(|(x, _)| *x).min().unwrap_or(0);
    let min_y = raw_positions.iter().map(|(_, y)| *y).min().unwrap_or(0);
    let max_x = raw_positions
        .iter()
        .zip(images)
        .map(|((x, _), image)| x + i64::from(image.width()))
        .max()
        .unwrap_or(0);
    let max_y = raw_positions
        .iter()
        .zip(images)
        .map(|((_, y), image)| y + i64::from(image.height()))
        .max()
        .unwrap_or(0);

    let canvas_width = u32::try_from(max_x - min_x)
        .map_err(|_| anyhow::anyhow!("canvas width exceeds supported image dimensions"))?;
    let canvas_height = u32::try_from(max_y - min_y)
        .map_err(|_| anyhow::anyhow!("canvas height exceeds supported image dimensions"))?;
    if canvas_width == 0 || canvas_height == 0 {
        anyhow::bail!("calculated canvas has zero dimensions");
    }

    let placements = raw_positions
        .into_iter()
        .map(|(x, y)| {
            let x = u32::try_from(x - min_x)
                .map_err(|_| anyhow::anyhow!("invalid horizontal placement"))?;
            let y = u32::try_from(y - min_y)
                .map_err(|_| anyhow::anyhow!("invalid vertical placement"))?;
            Ok((x, y))
        })
        .collect::<Result<Vec<_>, anyhow::Error>>()?;

    Ok((placements, canvas_width, canvas_height))
}

#[derive(Debug, serde::Serialize, serde::Deserialize)]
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
}

#[derive(Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct BenchmarkReport {
    fixture_count: usize,
    category_count: usize,
    total_millis: f64,
    categories: Vec<BenchmarkCategoryResult>,
}

fn cmd_benchmark(
    fixtures_dir: &Path,
    json: bool,
    baseline: Option<BaselineAction>,
    baseline_path: Option<&Path>,
    baseline_tolerance: f64,
) -> Result<(), anyhow::Error> {
    if !fixtures_dir.is_dir() {
        anyhow::bail!("Fixtures directory not found: {}", fixtures_dir.display());
    }
    if !baseline_tolerance.is_finite() || baseline_tolerance < 0.0 {
        anyhow::bail!("baseline tolerance must be finite and non-negative");
    }

    let benchmark_start = std::time::Instant::now();
    let manifests = discover_manifests(fixtures_dir)?;
    if manifests.is_empty() {
        anyhow::bail!(
            "No fixture manifests found below {}; generate fixtures before benchmarking",
            fixtures_dir.display()
        );
    }

    let mut categories = Vec::with_capacity(manifests.len());
    for (category_path, manifest_path) in manifests {
        let category_start = std::time::Instant::now();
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
        });
    }

    let report = BenchmarkReport {
        fixture_count: categories
            .iter()
            .map(|category| category.source_count)
            .sum(),
        category_count: categories.len(),
        total_millis: benchmark_start.elapsed().as_secs_f64() * 1000.0,
        categories,
    };
    let baseline_file = baseline_path
        .map(PathBuf::from)
        .unwrap_or_else(|| fixtures_dir.join("benchmark-baseline.json"));
    if let Some(action) = baseline {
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
                compare_benchmark_baseline(&expected, &report, baseline_tolerance)?;
                eprintln!("Benchmark baseline matches {}", baseline_file.display());
            }
        }
    }
    let report_json = serde_json::to_string_pretty(&report)?;
    if json {
        println!("{report_json}");
    } else {
        println!(
            "Benchmark passed: {} categories, {} sources in {:.2} ms",
            report.category_count, report.fixture_count, report.total_millis
        );
        println!("Benchmark results JSON:\n{report_json}");
    }
    Ok(())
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
    let above_gray = above.to_luma8();
    let below_gray = below.to_luma8();
    let phase = alignment::phase_correlation::phase_correlate(&above_gray, &below_gray);
    let motion = alignment::compute_local_motion(
        &above_gray,
        &below_gray,
        result.offset_y,
        result.offset_x,
        32,
    );

    atomic_save_png(
        &build_difference_diagnostic(&above_gray, &below_gray, result),
        &directory.join("diff.png"),
    )?;
    atomic_save_png(
        &build_correlation_diagnostic(&phase),
        &directory.join("correlation-peaks.png"),
    )?;
    atomic_save_png(
        &build_seam_diagnostic(&above.to_rgba8(), &below_gray, result),
        &directory.join("seam-overlay.png"),
    )?;
    atomic_save_png(
        &build_motion_diagnostic(&above.to_rgba8(), &motion, result),
        &directory.join("motion-classification.png"),
    )?;
    Ok(())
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
    above: &RgbaImage,
    below: &GrayImage,
    result: &AlignmentResult,
) -> RgbaImage {
    let mut output = above.clone();
    if result.status == AlignmentStatus::Accepted {
        let seam_path = seam::compute_auto_seam_path(
            &image::DynamicImage::ImageRgba8(above.clone()).to_luma8(),
            below,
            result.offset_y,
            result.offset_x,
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

fn atomic_save_png(image: &RgbaImage, output: &Path) -> Result<(), anyhow::Error> {
    let parent = output.parent().unwrap_or_else(|| Path::new("."));
    std::fs::create_dir_all(parent)?;
    let mut temporary = tempfile::NamedTempFile::new_in(parent)?;
    DynamicImage::ImageRgba8(image.clone())
        .write_to(temporary.as_file_mut(), image::ImageFormat::Png)?;
    temporary.as_file().sync_all()?;
    match temporary.persist(output) {
        Ok(_) => Ok(()),
        Err(error) if output.exists() => {
            std::fs::remove_file(output)?;
            error
                .file
                .persist(output)
                .map(|_| ())
                .map_err(|persist_error| persist_error.error.into())
        }
        Err(error) => Err(error.error.into()),
    }
}

fn cmd_render(project_dir: &Path, output: &Path) -> Result<(), anyhow::Error> {
    let doc =
        project::load_project(project_dir).map_err(|e| anyhow::anyhow!("load project: {:?}", e))?;

    stitch_render::tiled_canvas::render_to_file(
        project_dir,
        &doc,
        output,
        &stitch_render::CompositeOptions::default(),
    )
    .map_err(|e| anyhow::anyhow!("render: {}", e))?;

    println!("Rendered to {}", output.display());
    Ok(())
}

fn cmd_project_create(paths: &[PathBuf], output: Option<&Path>) -> Result<(), anyhow::Error> {
    let proj_dir = if let Some(out) = output {
        out.to_path_buf()
    } else {
        PathBuf::from("project")
    };

    let ingest = IngestRequest {
        source_paths: paths.iter().map(|p| p.to_string_lossy().into()).collect(),
        source_platform: "cli".into(),
        original_references: None,
    };

    let doc = project::create_project(&ingest, &proj_dir)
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

    let positions = project::compute_source_positions(&doc);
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

    let positions = project::compute_source_positions(&doc);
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

    #[test]
    fn benchmark_accepts_the_documented_positional_fixture_directory() {
        let cli = Cli::try_parse_from(["stitch-cli", "benchmark", "custom-fixtures"]).unwrap();

        let Commands::Benchmark {
            fixtures_dir,
            json,
            baseline,
            baseline_path,
            baseline_tolerance,
        } = cli.command
        else {
            panic!("expected benchmark command");
        };
        assert_eq!(fixtures_dir, PathBuf::from("custom-fixtures"));
        assert!(!json);
        assert!(baseline.is_none());
        assert!(baseline_path.is_none());
        assert_eq!(baseline_tolerance, 0.50);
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
    fn stitch_accepts_plain_flag() {
        let cli = Cli::try_parse_from(["stitch-cli", "stitch", "screenshots", "--plain"]).unwrap();

        let Commands::Stitch { plain, .. } = cli.command else {
            panic!("expected stitch command");
        };
        assert!(plain);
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
        let error = cmd_benchmark(directory.path(), true, None, None, 0.2).unwrap_err();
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
    fn vertical_layout_places_images_top_to_bottom() {
        let images = vec![
            image::DynamicImage::new_rgba8(4, 2),
            image::DynamicImage::new_rgba8(3, 5),
        ];

        let layout = calculate_layout(&images, &[], CompositionMode::Vertical).unwrap();

        assert_eq!(layout, (vec![(0, 0), (0, 2)], 4, 7));
    }

    #[test]
    fn horizontal_layout_places_images_left_to_right() {
        let images = vec![
            image::DynamicImage::new_rgba8(4, 2),
            image::DynamicImage::new_rgba8(3, 5),
        ];

        let layout = calculate_layout(&images, &[], CompositionMode::Horizontal).unwrap();

        assert_eq!(layout, (vec![(0, 0), (4, 0)], 7, 5));
    }

    #[test]
    fn smart_layout_uses_document_offset_without_double_counting_overlap() {
        let images = vec![
            image::DynamicImage::new_rgba8(4, 10),
            image::DynamicImage::new_rgba8(4, 10),
        ];
        let alignments = vec![AlignmentResult {
            offset_y: 3,
            offset_x: 0,
            confidence: 1.0,
            ambiguity: 0.0,
            overlap_height: 7,
            content_coverage: 1.0,
            fixed_overlay_coverage: 0.0,
            status: AlignmentStatus::Accepted,
        }];

        let layout =
            calculate_layout(&images, &alignments, CompositionMode::SmartVertical).unwrap();

        assert_eq!(layout, (vec![(0, 0), (0, 3)], 4, 13));
    }

    #[test]
    fn stitch_rejects_a_corrupt_image_instead_of_substituting_a_placeholder() {
        let test_directory = TestDirectory::new();
        let input_directory = test_directory.path().join("input");
        std::fs::create_dir(&input_directory).unwrap();
        std::fs::write(input_directory.join("broken.png"), b"not an image").unwrap();
        make_test_image(&input_directory.join("valid.png"), 32, 32, [1, 2, 3, 255]);

        let result = cmd_stitch_plain(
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

        let result = cmd_stitch_plain(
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

        cmd_stitch_plain(&input_directory, &output, CompositionMode::Vertical, None).unwrap();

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

        cmd_stitch_plain(&input_directory, &output, CompositionMode::Horizontal, None).unwrap();

        let rendered = image::open(output).unwrap();
        assert_eq!((rendered.width(), rendered.height()), (7, 5));
    }

    #[test]
    fn reorder_paths_rejects_duplicate_indexes() {
        let paths = vec![PathBuf::from("a.png"), PathBuf::from("b.png")];

        let result = reorder_paths(&paths, &[0, 0]);

        assert!(result.unwrap_err().to_string().contains("duplicate index"));
    }
}
