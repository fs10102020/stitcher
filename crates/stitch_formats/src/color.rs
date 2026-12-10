//! Image color management: normalization of decoded pixels to the sRGB working space.
//!
//! Screenshots and exports are authored in sRGB, so the engine's working space
//! is sRGB (D65, piecewise 2.4 transfer). Inputs that declare a different
//! encoding are converted once at decode time:
//!
//! * PNG `iCCP` and JPEG `APP2` ICC profiles transform through a full ICC
//!   pipeline (tintbox, a differential-tested pure-Rust lcms2 implementation);
//!   profiles that already match sRGB resolve to the identity path.
//! * PNG `gAMA` without a profile is corrected with a gamma transfer curve.
//! * PNG `cICP` with a PQ or HLG transfer function runs the HDR pipeline:
//!   inverse EOTF, BT.2020 -> sRGB primaries matrix, ACES-fitted tone mapping,
//!   then the sRGB transfer.
//!
//! Because the normalization happens inside the shared decode path, managed
//! copies and their content hashes are always based on working-space pixels,
//! and the stored lossless copies re-decode through the identity fast path.

use image::RgbaImage;

/// Upper bound for an embedded ICC profile accepted by the decoder. ICC
/// profiles are metadata, not image content, so a corrupt or hostile profile
/// must not be allowed to grow without bound while it is being parsed.
pub(crate) const MAX_ICC_PROFILE_BYTES: usize = 4 * 1024 * 1024;

/// The working-space transfer functions.
pub fn srgb_to_linear(channel: u8) -> f64 {
    let c = f64::from(channel) / 255.0;
    if c <= 0.04045 {
        c / 12.92
    } else {
        ((c + 0.055) / 1.055).powf(2.4)
    }
}

pub fn linear_to_srgb(linear: f64) -> u8 {
    let c = linear.clamp(0.0, 1.0);
    let value = if c <= 0.003_130_8 {
        12.92 * c
    } else {
        1.055 * c.powf(1.0 / 2.4) - 0.055
    };
    (value * 255.0).round() as u8
}

/// How a file declares its color encoding. `Srgb`, `Gamma`, and `DisplayP3`
/// carry no payload so this can be reported from a cheap header scan.
#[derive(Debug, Clone, PartialEq)]
pub enum ColorSource {
    /// No declaration (or one that matches sRGB): treat pixels as sRGB.
    Srgb,
    /// PNG `gAMA` value `g` where `sample = linear.powf(1.0 / g)`.
    Gamma(f64),
    /// Embedded ICC profile bytes (PNG `iCCP`, JPEG `APP2`, or WebP `ICCP`).
    Icc(Vec<u8>),
    /// SDR Display P3 (D65, sRGB transfer), e.g. PNG `cICP` `(12, 13)`.
    DisplayP3,
    /// PNG `cICP` with a wide-gamut HDR transfer; pixels are 16-bit.
    Hdr(HdrTransfer),
}

/// The `cICP` transfer functions and primaries the HDR path understands.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HdrTransfer {
    /// SMPTE ST 2084 (PQ) with BT.2020 primaries, `cICP` `(9, 16)`.
    Pq,
    /// ARIB STD-B67 (HLG) with BT.2020 primaries, `cICP` `(9, 18)`.
    Hlg,
    /// PQ encoded BT.709 RGB, `cICP` `(1, 16)`.
    PqBt709,
    /// HLG encoded BT.709 RGB, `cICP` `(1, 18)`.
    HlgBt709,
    /// PQ encoded Display P3 RGB, `cICP` `(12, 16)`.
    PqDisplayP3,
    /// HLG encoded Display P3 RGB, `cICP` `(12, 18)`.
    HlgDisplayP3,
}

/// RGB primaries declared by the supported HDR `cICP` encodings.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HdrPrimaries {
    Bt709,
    DisplayP3,
    Bt2020,
}

impl HdrTransfer {
    pub const fn primaries(self) -> HdrPrimaries {
        match self {
            Self::Pq | Self::Hlg => HdrPrimaries::Bt2020,
            Self::PqDisplayP3 | Self::HlgDisplayP3 => HdrPrimaries::DisplayP3,
            Self::PqBt709 | Self::HlgBt709 => HdrPrimaries::Bt709,
        }
    }

    const fn is_pq(self) -> bool {
        matches!(self, Self::Pq | Self::PqBt709 | Self::PqDisplayP3)
    }
}

/// Detect whether an embedded ICC profile already encodes sRGB, by probing a
/// transform built from it against known sRGB colors. `None` means the profile
/// could not be parsed or transformed (the caller keeps the sRGB assumption);
/// `Some(true)` means the profile matches sRGB and `Some(false)` that it does
/// not and needs a real transform.
fn srgb_profile_from_icc(profile: &[u8]) -> Option<bool> {
    if profile.is_empty() || profile.len() > MAX_ICC_PROFILE_BYTES {
        return None;
    }
    let input = tintbox::profile::Profile::open(profile).ok()?;
    let output = build_srgb_profile()?;
    let transform = tintbox::transform::Transform::new_with_formats(
        &[&input, &output],
        &[
            tintbox::profile::RenderingIntent::RelativeColorimetric,
            tintbox::profile::RenderingIntent::RelativeColorimetric,
        ],
        &[false, false],
        &[1.0, 1.0],
        tintbox::transform::Flags::BLACKPOINTCOMPENSATION,
        tintbox::format::decode::TYPE_RGBA_8,
        tintbox::format::decode::TYPE_RGBA_8,
    )
    .ok()?;
    const PROBES: [[u8; 4]; 16] = [
        [0, 0, 0, 255],
        [255, 255, 255, 255],
        [255, 0, 0, 255],
        [0, 255, 0, 255],
        [0, 0, 255, 255],
        [128, 128, 128, 255],
        [255, 255, 0, 255],
        [0, 255, 255, 255],
        [255, 0, 255, 255],
        [32, 64, 96, 255],
        [200, 100, 50, 255],
        [10, 245, 128, 255],
        [200, 50, 30, 255],
        [40, 120, 200, 255],
        [100, 180, 60, 255],
        [180, 60, 140, 255],
    ];
    let mut input_bytes = Vec::with_capacity(PROBES.len() * 4);
    for probe in PROBES {
        input_bytes.extend_from_slice(&probe);
    }
    let mut output_bytes = vec![0u8; input_bytes.len()];
    transform.do_transform(&input_bytes, &mut output_bytes, PROBES.len());
    for (input, output) in PROBES.iter().zip(output_bytes.chunks_exact(4)) {
        for channel in 0..3 {
            if input[channel].abs_diff(output[channel]) > 1 {
                return Some(false);
            }
        }
    }
    Some(true)
}

/// A color declaration normalized to a concrete pixel transform.
pub enum ColorNormalizer {
    Identity,
    Gamma(Box<[u8; 256]>),
    DisplayP3,
    Icc(Box<tintbox::transform::Transform>),
    Hdr(HdrTransfer),
}

impl ColorSource {
    /// Classify embedded ICC profile bytes. Invalid profiles and profiles that
    /// already encode sRGB resolve to `Srgb`.
    pub fn from_icc(profile: &[u8]) -> ColorSource {
        if profile.is_empty() || profile.len() > MAX_ICC_PROFILE_BYTES {
            return ColorSource::Srgb;
        }
        match srgb_profile_from_icc(profile) {
            Some(false) => ColorSource::Icc(profile.to_vec()),
            _ => ColorSource::Srgb,
        }
    }

    pub fn build(&self) -> ColorNormalizer {
        match self {
            ColorSource::Srgb => ColorNormalizer::Identity,
            ColorSource::Gamma(gamma) => {
                if !gamma.is_finite() || *gamma <= 0.0 {
                    return ColorNormalizer::Identity;
                }
                let mut lookup = [0u8; 256];
                for (channel, entry) in lookup.iter_mut().enumerate() {
                    let linear = (f64::from(channel as u8) / 255.0).powf(1.0 / *gamma);
                    *entry = linear_to_srgb(linear);
                }
                ColorNormalizer::Gamma(Box::new(lookup))
            }
            ColorSource::Icc(profile) => {
                if profile.is_empty() || profile.len() > MAX_ICC_PROFILE_BYTES {
                    return ColorNormalizer::Identity;
                }
                let Some(input) = tintbox::profile::Profile::open(profile).ok() else {
                    return ColorNormalizer::Identity;
                };
                let Some(output) = build_srgb_profile() else {
                    return ColorNormalizer::Identity;
                };
                tintbox::transform::Transform::new_with_formats(
                    &[&input, &output],
                    &[
                        tintbox::profile::RenderingIntent::RelativeColorimetric,
                        tintbox::profile::RenderingIntent::RelativeColorimetric,
                    ],
                    &[false, false],
                    &[1.0, 1.0],
                    tintbox::transform::Flags::BLACKPOINTCOMPENSATION,
                    tintbox::format::decode::TYPE_RGBA_8,
                    tintbox::format::decode::TYPE_RGBA_8,
                )
                .map(|transform| ColorNormalizer::Icc(Box::new(transform)))
                .unwrap_or(ColorNormalizer::Identity)
            }
            ColorSource::DisplayP3 => ColorNormalizer::DisplayP3,
            ColorSource::Hdr(transfer) => ColorNormalizer::Hdr(*transfer),
        }
    }

    pub fn is_identity(&self) -> bool {
        matches!(self, ColorSource::Srgb)
    }
}

impl ColorNormalizer {
    /// Apply to an in-place RGBA8 pixel buffer. Identity is a no-op so managed
    /// copies re-decode with zero overhead.
    pub fn apply_rgba8(&self, pixels: &mut [u8]) {
        match self {
            ColorNormalizer::Identity => {}
            ColorNormalizer::Gamma(lookup) => {
                for pixel in pixels.chunks_exact_mut(4) {
                    for channel in 0..3 {
                        pixel[channel] = lookup[pixel[channel] as usize];
                    }
                }
            }
            ColorNormalizer::DisplayP3 => {
                for pixel in pixels.chunks_exact_mut(4) {
                    let linear = [
                        srgb_to_linear(pixel[0]),
                        srgb_to_linear(pixel[1]),
                        srgb_to_linear(pixel[2]),
                    ];
                    let converted = display_p3_to_srgb(linear);
                    for channel in 0..3 {
                        pixel[channel] = linear_to_srgb(converted[channel]);
                    }
                }
            }
            ColorNormalizer::Icc(transform) => {
                const CHUNK_PIXELS: usize = 4_096;
                const CHUNK_BYTES: usize = CHUNK_PIXELS * 4;
                let mut scratch = vec![0u8; pixels.len().min(CHUNK_BYTES)];
                for chunk in pixels.chunks_exact_mut(CHUNK_BYTES) {
                    transform.do_transform(chunk, &mut scratch, CHUNK_PIXELS);
                    chunk.copy_from_slice(&scratch);
                }
                let remainder = pixels.len() % CHUNK_BYTES;
                if remainder >= 4 {
                    let start = pixels.len() - remainder;
                    let tail = &mut pixels[start..start + (remainder - remainder % 4)];
                    let count = tail.len() / 4;
                    transform.do_transform(tail, &mut scratch[..tail.len()], count);
                    tail.copy_from_slice(&scratch[..tail.len()]);
                }
            }
            ColorNormalizer::Hdr(transfer) => {
                // 16-bit input is required for the HDR transfer functions.
                let mut rgba16 = Vec::with_capacity(pixels.len() * 2);
                for pixel in pixels.chunks_exact(4) {
                    for value in pixel {
                        rgba16.push(u16::from(*value).wrapping_mul(257));
                    }
                }
                let mut output = vec![0u8; pixels.len()];
                self.apply_rgba16_to_rgba8(&rgba16, &mut output, *transfer);
                pixels.copy_from_slice(&output);
            }
        }
    }

    /// Convert a 16-bit RGBA buffer to working-space RGBA8, tone mapping HDR
    /// transfers and clamping SDR channels.
    pub fn apply_rgba16_to_rgba8(&self, rgba16: &[u16], rgba8: &mut [u8], declared: HdrTransfer) {
        debug_assert_eq!(rgba16.len() / 4, rgba8.len() / 4);
        for (pixel16, pixel8) in rgba16.chunks_exact(4).zip(rgba8.chunks_exact_mut(4)) {
            let code = [
                f64::from(pixel16[0]) / 65535.0,
                f64::from(pixel16[1]) / 65535.0,
                f64::from(pixel16[2]) / 65535.0,
            ];
            let linear = if declared.is_pq() {
                code.map(pq_inverse_eotf)
            } else {
                code.map(hlg_inverse_eotf)
            };
            let linear = match declared.primaries() {
                HdrPrimaries::Bt709 => linear,
                HdrPrimaries::DisplayP3 => display_p3_to_srgb(linear),
                HdrPrimaries::Bt2020 => bt2020_to_srgb(linear),
            };
            let peak = if declared.is_pq() { HDR_PEAK_NITS } else { 1.0 };
            let tone_mapped = tone_map(linear, peak);
            for channel in 0..3 {
                pixel8[channel] = linear_to_srgb(tone_mapped[channel]);
            }
            pixel8[3] = ((u32::from(pixel16[3]) + 128) / 257) as u8;
        }
    }
}

/// Convert 16-bit normalized samples to the same 8-bit representation used by
/// the shared full-image and region decoders.
pub(crate) fn downconvert_rgba16_to_rgba8(rgba16: &[u16], rgba8: &mut [u8]) {
    debug_assert_eq!(rgba16.len(), rgba8.len());
    for (source, destination) in rgba16.iter().zip(rgba8.iter_mut()) {
        *destination = ((u32::from(*source) + 128) / 257) as u8;
    }
}

/// The serialized sRGB virtual profile used as the working-space output
/// profile, cached for the process lifetime.
fn srgb_profile_bytes() -> &'static [u8] {
    static PROFILE: std::sync::OnceLock<Vec<u8>> = std::sync::OnceLock::new();
    PROFILE.get_or_init(|| {
        let profile = tintbox::profile::virtuals::build_srgb_profile();
        tintbox::profile::serialize::save_to_mem(&profile)
            .expect("the built-in sRGB profile must serialize")
    })
}

fn build_srgb_profile() -> Option<tintbox::profile::Profile<'static>> {
    tintbox::profile::Profile::open(srgb_profile_bytes()).ok()
}

/// SMPTE ST 2084 inverse EOTF: code (0..=1) -> luminance in cd/m^2 (0..10000).
fn pq_inverse_eotf(code: f64) -> f64 {
    const M1: f64 = 2610.0 / 16384.0;
    const M2: f64 = 2523.0 / 4096.0 * 128.0;
    const C1: f64 = 3424.0 / 4096.0;
    const C2: f64 = 2413.0 / 4096.0 * 32.0;
    const C3: f64 = 2392.0 / 4096.0 * 32.0;
    const SCALE: f64 = 10_000.0;
    let power = code.powf(1.0 / M2);
    let normalized = ((power - C1).max(0.0) / (C2 - C3 * power).max(1e-12)).powf(1.0 / M1);
    normalized * SCALE
}

/// ARIB STD-B67 inverse EOTF (without the display OOTF): code (0..=1) ->
/// relative scene luminance.
fn hlg_inverse_eotf(code: f64) -> f64 {
    const A: f64 = 0.178_832_77;
    const B: f64 = 1.0 - 4.0 * A;
    const C: f64 = 0.559_910_73;
    if code <= 0.5 {
        code * code / 3.0
    } else {
        (((code - C) / A).exp() + B) / 12.0
    }
}

/// BT.2020 RGB -> sRGB RGB primaries matrix (ITU-R BT.2087).
const BT2020_TO_SRGB: [[f64; 3]; 3] = [
    [1.660_496_6, -0.587_656_1, -0.072_840_5],
    [-0.124_547_1, 1.132_895_6, -0.008_348_5],
    [-0.018_150_8, -0.100_578_7, 1.118_729_5],
];

fn bt2020_to_srgb(rgb: [f64; 3]) -> [f64; 3] {
    let mut output = [0.0f64; 3];
    for row in 0..3 {
        output[row] = BT2020_TO_SRGB[row][0] * rgb[0]
            + BT2020_TO_SRGB[row][1] * rgb[1]
            + BT2020_TO_SRGB[row][2] * rgb[2];
    }
    output
}

/// Display P3 (D65, SMPTE EG 432-1) RGB -> sRGB RGB primaries matrix.
const DISPLAY_P3_TO_SRGB: [[f64; 3]; 3] = [
    [1.224_940_2, -0.224_940_2, 0.0],
    [-0.042_057_0, 1.042_057_0, 0.0],
    [-0.019_637_6, -0.078_636_0, 1.098_273_6],
];

fn display_p3_to_srgb(rgb: [f64; 3]) -> [f64; 3] {
    let mut output = [0.0f64; 3];
    for row in 0..3 {
        output[row] = DISPLAY_P3_TO_SRGB[row][0] * rgb[0]
            + DISPLAY_P3_TO_SRGB[row][1] * rgb[1]
            + DISPLAY_P3_TO_SRGB[row][2] * rgb[2];
    }
    output
}

/// ACES fitted tone map. `aces(1.0) == 0.8038`, so the input is pre-exposed by
/// its reciprocal to keep reference white at white. Negative out-of-gamut
/// channels are clamped to zero before evaluating the rational polynomial so
/// they cannot wrap positive.
fn aces_fitted(x: f64) -> f64 {
    let x = x.max(0.0);
    (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14)
}

/// The PQ luminance (in cd/m^2) assumed to represent reference HDR white.
const HDR_PEAK_NITS: f64 = 1000.0;

/// Map linear-light luminance (cd/m^2 for PQ, relative for HLG) into the SDR
/// display range with an ACES-fitted curve. Inputs at `peak` land at white.
fn tone_map(linear: [f64; 3], peak: f64) -> [f64; 3] {
    const EXPOSURE: f64 = 1.0 / 0.803_818_5;
    linear.map(|channel| aces_fitted(channel.max(0.0) / peak * EXPOSURE))
}

/// Apply a normalizer to a decoded RGBA8 buffer (used by the region decoder
/// where the buffer is freshly decoded rows).
pub fn normalize_rgba8(pixels: &mut [u8], normalizer: &ColorNormalizer) {
    normalizer.apply_rgba8(pixels);
}

/// Convenience wrapper for callers that hold an `RgbaImage`.
pub fn normalize_image(image: &mut RgbaImage, normalizer: &ColorNormalizer) {
    normalizer.apply_rgba8(image.as_mut());
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn srgb_transfer_round_trips() {
        for channel in [0u8, 1, 17, 64, 128, 200, 254, 255] {
            let linear = srgb_to_linear(channel);
            let back = linear_to_srgb(linear);
            assert!(
                back.abs_diff(channel) <= 1,
                "channel {channel} round-tripped to {back}"
            );
        }
    }

    #[test]
    fn gamma_normalizer_applies_source_gamma() {
        let normalizer = ColorSource::Gamma(2.2).build();
        let mut pixels = [128u8, 128, 128, 255];
        normalizer.apply_rgba8(&mut pixels);
        // sample = linear^2.2, so linear = (128/255)^(1/2.2) ≈ 0.729;
        // sRGB encode ≈ 222.
        assert_eq!(pixels[0], 222);
        let mut black = [0u8, 0, 0, 255];
        normalizer.apply_rgba8(&mut black);
        assert_eq!(black[0], 0);
    }

    #[test]
    fn pq_inverse_eotf_endpoints_and_midpoint() {
        assert_eq!(pq_inverse_eotf(0.0), 0.0);
        assert!((pq_inverse_eotf(1.0) - 10_000.0).abs() < 1.0);
        // 50% PQ code is a well-known ~101 cd/m^2 anchor.
        let midpoint = pq_inverse_eotf(0.5);
        assert!((90.0..115.0).contains(&midpoint), "got {midpoint}");
    }

    #[test]
    fn hlg_inverse_eotf_anchors() {
        assert_eq!(hlg_inverse_eotf(0.0), 0.0);
        assert!((hlg_inverse_eotf(0.5) - 1.0 / 12.0).abs() < 1e-9);
        assert!((hlg_inverse_eotf(0.75) - 0.265_2).abs() < 1e-3);
    }

    #[test]
    fn aces_fitted_is_monotonic_and_anchored() {
        let mut previous = 0.0f64;
        for step in 0..=1000 {
            let x = f64::from(step) / 1000.0;
            let value = aces_fitted(x);
            assert!(value >= previous);
            previous = value;
        }
        assert!((aces_fitted(1.0) - 0.8038).abs() < 1e-3);
    }

    #[test]
    fn bt2020_primaries_convert_to_srgb_primaries() {
        let red = bt2020_to_srgb([1.0, 0.0, 0.0]);
        assert!((red[0] - 1.6605).abs() < 1e-4);
        assert!(red[1] < 0.0);
        assert!(red[2] < 0.0);
        let blue = bt2020_to_srgb([0.0, 0.0, 1.0]);
        assert!(blue[0] < 0.0 && blue[1] < 0.0);
        assert!((blue[2] - 1.1187).abs() < 1e-4);
    }

    /// Reads a committed raw rgb48be reference produced by
    /// `packaging/generate_color_reference.py` (FFmpeg zscale / libzimg).
    fn read_rgb48_reference(name: &str) -> Vec<[u16; 3]> {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/color-reference")
            .join(name);
        let bytes = std::fs::read(&path).unwrap_or_else(|_| {
            panic!("{name} fixture missing; run packaging/generate_color_reference.py")
        });
        assert_eq!(bytes.len() % 6, 0, "{name} must be rgb48 rows");
        bytes
            .chunks_exact(6)
            .map(|row| {
                [
                    u16::from_be_bytes([row[0], row[1]]),
                    u16::from_be_bytes([row[2], row[3]]),
                    u16::from_be_bytes([row[4], row[5]]),
                ]
            })
            .collect()
    }

    #[test]
    fn pq_inverse_eotf_matches_ffmpeg_zscale_reference() {
        // libzimg converts PQ to linear light with 100 cd/m^2 mapped to 1.0;
        // the product EOTF is BT.2100 absolute (10000 cd/m^2 peak), so the
        // reference is compared as EOTF / 100. Entries the reference clipped
        // at 1.0 (above 100 nits) are skipped.
        let ramp = read_rgb48_reference("pq-ramp.raw");
        let linear = read_rgb48_reference("pq-linear.raw");
        assert_eq!(ramp.len(), linear.len());
        assert_eq!(ramp.len(), 256);
        let mut compared = 0usize;
        for (code16, reference16) in ramp.iter().zip(&linear) {
            let reference = f64::from(reference16[0]) / 65535.0;
            if reference >= 1.0 {
                continue; // clipped in the reference; not comparable
            }
            let code = f64::from(code16[0]) / 65535.0;
            let ours = pq_inverse_eotf(code) / 100.0;
            let delta = (ours - reference).abs() * 65535.0;
            assert!(
                delta <= 8.0,
                "PQ code {code:.5}: product EOTF {ours:.6} vs libzimg {reference:.6} ({} units)",
                delta
            );
            compared += 1;
        }
        assert!(
            compared >= 128,
            "expected most of the ramp to be comparable, got {compared}"
        );
    }

    #[test]
    fn hlg_inverse_eotf_matches_ffmpeg_zscale_reference() {
        // libzimg applies the BT.2100 display OOTF (system gamma 1.2) and a
        // 100-nit normalization: reference = 10 * scene_eotf^1.2. The product
        // deliberately stores scene luminance without the OOTF, so the
        // reference is inverted to scene space before comparing.
        let ramp = read_rgb48_reference("pq-ramp.raw");
        let linear = read_rgb48_reference("hlg-linear.raw");
        assert_eq!(ramp.len(), linear.len());
        let mut compared = 0usize;
        for (code16, reference16) in ramp.iter().zip(&linear) {
            let reference = f64::from(reference16[0]) / 65535.0;
            if reference >= 1.0 {
                continue; // clipped in the reference
            }
            let scene = (reference / 10.0).powf(1.0 / 1.2);
            let code = f64::from(code16[0]) / 65535.0;
            let ours = hlg_inverse_eotf(code);
            let delta = (ours - scene).abs();
            assert!(
                delta <= 0.002,
                "HLG code {code:.5}: product EOTF {ours:.6} vs libzimg scene {scene:.6} (delta {delta:.6})"
            );
            compared += 1;
        }
        assert!(
            compared >= 128,
            "expected most of the ramp to be comparable, got {compared}"
        );
    }

    #[test]
    fn bt2020_to_srgb_matches_ffmpeg_primaries_reference() {
        // Linear-light BT.2020 patches converted by libzimg to linear sRGB
        // primaries; both implementations clamp out-of-gamut channels.
        let input = read_rgb48_reference("primaries-grid.raw");
        let reference = read_rgb48_reference("primaries-srgb-linear.raw");
        assert_eq!(input.len(), reference.len());
        for (index, (patch, reference16)) in input.iter().zip(&reference).enumerate() {
            let linear = [
                f64::from(patch[0]) / 65535.0,
                f64::from(patch[1]) / 65535.0,
                f64::from(patch[2]) / 65535.0,
            ];
            let ours = bt2020_to_srgb(linear).map(|channel| channel.clamp(0.0, 1.0));
            for channel in 0..3 {
                let expected = f64::from(reference16[channel]) / 65535.0;
                let delta = (ours[channel] - expected).abs() * 65535.0;
                assert!(
                    delta <= 8.0,
                    "patch {index} channel {channel}: product {:.6} vs libzimg {expected:.6} ({} units)",
                    ours[channel],
                    delta
                );
            }
        }
    }

    #[test]
    fn bt709_hdr_keeps_rgb_primaries_instead_of_using_bt2020_matrix() {
        let bt709 = ColorNormalizer::Hdr(HdrTransfer::PqBt709);
        let bt2020 = ColorNormalizer::Hdr(HdrTransfer::Pq);
        let bt709_pixel = [32_767u16, 26_214, 19_660, 65_535];
        let bt2020_pixel = [32_767u16, 26_214, 19_660, 65_535];
        let mut bt709_output = [0u8; 4];
        let mut bt2020_output = [0u8; 4];

        bt709.apply_rgba16_to_rgba8(&bt709_pixel, &mut bt709_output, HdrTransfer::PqBt709);
        bt2020.apply_rgba16_to_rgba8(&bt2020_pixel, &mut bt2020_output, HdrTransfer::Pq);

        assert_ne!(bt709_output, bt2020_output);
    }

    #[test]
    fn hdr_tone_map_bounds_output() {
        let map = tone_map([1000.0, 1000.0, 1000.0], HDR_PEAK_NITS);
        assert!(map[0] > 0.8 && map[0] < 1.0, "got {}", map[0]);
        let dark = tone_map([0.0, 0.0, 0.0], HDR_PEAK_NITS);
        assert_eq!(dark, [0.0, 0.0, 0.0]);
    }

    #[test]
    fn pq_pipeline_maps_mid_code_to_a_plausible_sdr_gray() {
        let normalizer = ColorNormalizer::Hdr(HdrTransfer::Pq);
        // 16-bit code 0.5 (PQ ~101 cd/m^2) with BT.2020 primaries.
        let mut rgba16 = vec![0u16; 4];
        rgba16[0] = 32767;
        rgba16[1] = 32767;
        rgba16[2] = 32767;
        rgba16[3] = 65535;
        let mut rgba8 = vec![0u8; 4];
        normalizer.apply_rgba16_to_rgba8(&rgba16, &mut rgba8, HdrTransfer::Pq);
        assert!(
            (100..130).contains(&rgba8[0]),
            "PQ 0.5 must map near a mid SDR gray, got {}",
            rgba8[0]
        );
        assert_eq!(rgba8[0], rgba8[1]);
        assert_eq!(rgba8[0], rgba8[2]);
    }

    #[test]
    fn hlg_reference_white_maps_to_a_bright_sdr_gray() {
        let normalizer = ColorNormalizer::Hdr(HdrTransfer::Hlg);
        // HLG reference white (E' = 0.75 -> E = 0.2652) should be bright.
        let code = (0.75 * 65_535.0) as u16;
        let mut rgba16 = vec![0u16; 4];
        rgba16[0] = code;
        rgba16[1] = code;
        rgba16[2] = code;
        rgba16[3] = 65_535;
        let mut rgba8 = vec![0u8; 4];
        normalizer.apply_rgba16_to_rgba8(&rgba16, &mut rgba8, HdrTransfer::Hlg);
        assert!(
            (170..215).contains(&rgba8[0]),
            "HLG reference white must map bright, got {}",
            rgba8[0]
        );
        assert_eq!(rgba8[0], rgba8[1]);
        assert_eq!(rgba8[0], rgba8[2]);
    }

    #[test]
    fn srgb_icc_profile_resolves_to_identity() {
        let source = ColorSource::from_icc(&srgb_icc_bytes());
        assert_eq!(source, ColorSource::Srgb);
    }

    #[test]
    fn display_p3_profile_transforms_to_srgb() {
        let profile = display_p3_profile_bytes();
        let source = ColorSource::from_icc(&profile);
        match source {
            ColorSource::Icc(_) => {}
            other => panic!("P3 profile must be classified as Icc, got {other:?}"),
        }
        let normalizer = source.build();
        // A mid-saturation color stays in gamut and must shift measurably.
        let mut color = [200u8, 50, 30, 255];
        normalizer.apply_rgba8(&mut color);
        let shift = color[0].abs_diff(200) + color[1].abs_diff(50) + color[2].abs_diff(30);
        assert!(shift > 20, "P3 transform shifted {shift} levels: {color:?}");
        assert!(color[0] > 180, "red channel must dominate, got {color:?}");
    }

    #[test]
    fn hdr_bt2020_out_of_gamut_green_and_red_do_not_invert_negative_channels() {
        let normalizer = ColorNormalizer::Hdr(HdrTransfer::Pq);

        // Saturated BT.2020 green produces strongly negative linear R after
        // BT.2020 -> sRGB matrix conversion; ACES must clamp >= 0.0 instead of
        // wrapping negative inputs positive.
        let pure_green = [0u16, 49_152, 0, 65_535];
        let mut green_out = [0u8; 4];
        normalizer.apply_rgba16_to_rgba8(&pure_green, &mut green_out, HdrTransfer::Pq);
        assert_eq!(
            green_out[0], 0,
            "negative R from BT.2020 green must stay clamped at 0, got {green_out:?}"
        );
        assert!(
            green_out[1] > 200,
            "G must remain bright, got {green_out:?}"
        );
        assert_eq!(
            green_out[2], 0,
            "negative B from BT.2020 green must stay clamped at 0, got {green_out:?}"
        );
        assert_eq!(green_out[3], 255);

        let pure_red = [49_152u16, 0, 0, 65_535];
        let mut red_out = [0u8; 4];
        normalizer.apply_rgba16_to_rgba8(&pure_red, &mut red_out, HdrTransfer::Pq);
        assert!(red_out[0] > 200, "R must remain bright, got {red_out:?}");
        assert_eq!(red_out[1], 0, "negative G must stay 0, got {red_out:?}");
        assert_eq!(red_out[2], 0, "negative B must stay 0, got {red_out:?}");
        assert_eq!(red_out[3], 255);
    }

    #[test]
    fn hdr_alpha_downconversion_rounds_consistently_with_sdr() {
        let normalizer = ColorNormalizer::Hdr(HdrTransfer::Pq);
        // 32768 / 257 truncates to 127, whereas rounded (32768 + 128) / 257 == 128.
        let rgba16 = [32_767u16, 32_767, 32_767, 32_768];
        let mut hdr_out = [0u8; 4];
        normalizer.apply_rgba16_to_rgba8(&rgba16, &mut hdr_out, HdrTransfer::Pq);
        let mut sdr_out = [0u8; 4];
        downconvert_rgba16_to_rgba8(&rgba16, &mut sdr_out);
        assert_eq!(hdr_out[3], sdr_out[3]);
        assert_eq!(hdr_out[3], 128);
    }

    #[test]
    fn display_p3_cicp_normalizes_sdr_and_hdr_primaries() {
        let sdr_p3 = ColorSource::DisplayP3.build();
        let mut pixel = [200u8, 60, 40, 255];
        sdr_p3.apply_rgba8(&mut pixel);
        assert!(pixel[0] > 200, "P3 red expands in sRGB, got {pixel:?}");
        assert!(
            pixel[1] < 60,
            "P3 red-shifted green contracts, got {pixel:?}"
        );

        let pq_p3 = ColorNormalizer::Hdr(HdrTransfer::PqDisplayP3);
        let pq_709 = ColorNormalizer::Hdr(HdrTransfer::PqBt709);
        let sample = [32_767u16, 26_214, 19_660, 65_535];
        let mut out_p3 = [0u8; 4];
        let mut out_709 = [0u8; 4];
        pq_p3.apply_rgba16_to_rgba8(&sample, &mut out_p3, HdrTransfer::PqDisplayP3);
        pq_709.apply_rgba16_to_rgba8(&sample, &mut out_709, HdrTransfer::PqBt709);
        assert_ne!(out_p3, out_709);
    }

    fn srgb_icc_bytes() -> Vec<u8> {
        let profile = tintbox::profile::virtuals::build_srgb_profile();
        tintbox::profile::serialize::save_to_mem(&profile).expect("serialize sRGB")
    }

    fn display_p3_profile_bytes() -> Vec<u8> {
        use tintbox::prelude::{CIExyY, CIExyYTriple};
        use tintbox::profile::virtuals::build_rgb_profile;
        let d65 = CIExyY {
            x: 0.3127,
            y: 0.3290,
            yy: 1.0,
        };
        let primaries = CIExyYTriple {
            red: CIExyY {
                x: 0.680,
                y: 0.320,
                yy: 1.0,
            },
            green: CIExyY {
                x: 0.265,
                y: 0.690,
                yy: 1.0,
            },
            blue: CIExyY {
                x: 0.150,
                y: 0.060,
                yy: 1.0,
            },
        };
        let profile = build_rgb_profile(
            d65,
            primaries,
            &tintbox::curve::build_gamma(2.2),
            "Display P3 test",
        );
        tintbox::profile::serialize::save_to_mem(&profile).expect("serialize P3")
    }
}
