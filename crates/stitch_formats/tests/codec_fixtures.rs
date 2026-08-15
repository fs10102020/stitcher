use std::fs;
use std::path::PathBuf;

use image::GenericImageView;
use stitch_formats::{decode_image_with_metadata, probe_image_metadata, FormatError};
use tempfile::tempdir;

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/codecs")
        .join(name)
}

#[test]
fn lossless_webp_decodes_into_the_working_space() {
    let path = fixture("patterned-lossless.webp");
    let metadata = probe_image_metadata(&path).expect("probe WebP");
    assert_eq!(metadata.mime_type, "image/webp");
    assert_eq!((metadata.width, metadata.height), (96, 160));
    let decoded = decode_image_with_metadata(&path).expect("decode WebP");
    assert_eq!(decoded.metadata.mime_type, "image/webp");
    assert_eq!(decoded.metadata.orientation, 1);
    assert_eq!(decoded.image.dimensions(), (96, 160));
    assert_eq!(decoded.image.color(), image::ColorType::Rgba8);
}

#[test]
fn avif_probe_is_content_based_and_decode_reports_backend_gap() {
    let path = fixture("patterned-lossless.avif");
    let metadata = probe_image_metadata(&path).expect("probe AVIF");
    assert_eq!(metadata.mime_type, "image/avif");
    assert_eq!((metadata.width, metadata.height), (96, 160));
    let error = decode_image_with_metadata(&path).expect_err("native AV1 decoder is not cached");
    assert!(matches!(&error, FormatError::UnsupportedFormat(_)));
    assert!(error.to_string().contains("avif_decoder_unavailable"));
}

#[test]
fn malformed_webp_and_oversized_webp_are_rejected_before_decode() {
    let directory = tempdir().expect("temporary codec directory");
    let fixture = fs::read(fixture("patterned-lossless.webp")).expect("read WebP fixture");

    let malformed = directory.path().join("malformed.webp");
    fs::write(&malformed, &fixture[..24]).expect("write malformed WebP");
    assert!(probe_image_metadata(&malformed).is_err());

    // VP8L stores width and height as 14-bit values after the 0x2f
    // signature. Maxing both dimensions exercises the pre-decode pixel bound
    // without allocating a large image or generating a huge fixture.
    let mut oversized = fixture;
    oversized[21..25].copy_from_slice(&0x0fff_ffffu32.to_le_bytes());
    let oversized_path = directory.path().join("oversized.webp");
    fs::write(&oversized_path, oversized).expect("write oversized WebP");
    let error = probe_image_metadata(&oversized_path).expect_err("oversized WebP");
    assert!(matches!(error, FormatError::InvalidInput(_)));
    assert!(error.to_string().contains("image_dimensions_too_large"));
}

#[test]
fn oversized_avif_is_rejected_and_heif_is_not_relabelled() {
    let directory = tempdir().expect("temporary codec directory");
    let mut avif = fs::read(fixture("patterned-lossless.avif")).expect("read AVIF fixture");
    let ispe = avif
        .windows(4)
        .position(|window| window == b"ispe")
        .expect("AVIF ispe property");
    avif[ispe + 8..ispe + 12].copy_from_slice(&16_384u32.to_be_bytes());
    avif[ispe + 12..ispe + 16].copy_from_slice(&16_384u32.to_be_bytes());
    let oversized_path = directory.path().join("oversized.avif");
    fs::write(&oversized_path, avif).expect("write oversized AVIF");
    let error = probe_image_metadata(&oversized_path).expect_err("oversized AVIF");
    assert!(matches!(error, FormatError::InvalidInput(_)));
    assert!(error.to_string().contains("image_dimensions_too_large"));

    let mut heif = vec![0u8; 32];
    heif[4..8].copy_from_slice(b"ftyp");
    heif[8..12].copy_from_slice(b"heic");
    let heif_path = directory.path().join("unsupported.heic");
    fs::write(&heif_path, heif).expect("write HEIF signature");
    let error = probe_image_metadata(&heif_path).expect_err("HEIF backend gap");
    assert!(matches!(error, FormatError::UnsupportedFormat(_)));
    assert!(error.to_string().contains("heif_decoder_unavailable"));
    assert!(!error.to_string().contains("jpeg"));
}
