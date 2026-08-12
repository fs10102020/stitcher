use std::fs;

use image::{ImageBuffer, Rgba};
use stitch_formats::{
    color_source_for_path, decode_image, probe_image_metadata, write_bounded_thumbnail, FormatError,
};
use tempfile::tempdir;

#[test]
fn invalid_input_is_reported_for_zero_thumbnail_bound() {
    let directory = tempdir().unwrap();
    let source = directory.path().join("source.png");
    ImageBuffer::from_pixel(1, 1, Rgba([1u8, 2, 3, 255]))
        .save(&source)
        .unwrap();

    assert!(matches!(
        write_bounded_thumbnail(&source, directory.path(), 0),
        Err(FormatError::InvalidInput(_))
    ));
}

#[test]
fn unsupported_input_is_reported_when_no_image_signature_is_present() {
    let directory = tempdir().unwrap();
    let path = directory.path().join("input.bin");
    fs::write(&path, b"not an image").unwrap();

    assert!(matches!(
        probe_image_metadata(&path),
        Err(FormatError::UnsupportedFormat(_))
    ));
}

#[test]
fn io_errors_retain_the_underlying_error() {
    let directory = tempdir().unwrap();
    let error = decode_image(&directory.path().join("missing.png")).unwrap_err();

    match error {
        FormatError::Io { source, .. } => {
            assert_eq!(source.kind(), std::io::ErrorKind::NotFound);
        }
        other => panic!("expected an I/O category, got {other:?}"),
    }
}

#[test]
fn malformed_color_metadata_is_reported_as_metadata() {
    let directory = tempdir().unwrap();
    let path = directory.path().join("metadata.png");
    fs::write(&path, malformed_iccp_png()).unwrap();

    assert!(matches!(
        color_source_for_path(&path),
        Err(FormatError::Metadata(_))
    ));
}

#[test]
fn malformed_codec_data_is_reported_as_encoding() {
    let directory = tempdir().unwrap();
    let path = directory.path().join("broken.png");
    fs::write(&path, malformed_png()).unwrap();

    let error = decode_image(&path).unwrap_err();
    assert!(
        matches!(error, FormatError::Encoding { .. }),
        "got {error:?}"
    );
}

fn malformed_iccp_png() -> Vec<u8> {
    const SIGNATURE: &[u8] = b"\x89PNG\r\n\x1a\n";
    let mut bytes = SIGNATURE.to_vec();
    bytes.extend_from_slice(&3u32.to_be_bytes());
    bytes.extend_from_slice(b"iCCP");
    bytes.extend_from_slice(b"bad");
    bytes.extend_from_slice(&[0; 4]);
    bytes.extend_from_slice(&0u32.to_be_bytes());
    bytes.extend_from_slice(b"IDAT");
    bytes
}

fn malformed_png() -> Vec<u8> {
    const SIGNATURE: &[u8] = b"\x89PNG\r\n\x1a\n";
    let mut bytes = SIGNATURE.to_vec();
    bytes.extend_from_slice(&13u32.to_be_bytes());
    bytes.extend_from_slice(b"IHDR");
    bytes.extend_from_slice(&[0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0]);
    bytes.extend_from_slice(&[0; 4]);
    bytes
}
