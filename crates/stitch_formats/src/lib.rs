use image::DynamicImage;
use std::path::Path;

pub use stitch_core::color::{ColorNormalizer, ColorSource, HdrTransfer};
pub use stitch_core::decode::{
    color_source_for_path, decode_image_region, probe_image_metadata, DecodedImage, ImageMetadata,
    ProbedImageMetadata,
};

pub mod pdf;

pub fn decode_image_with_metadata(path: &Path) -> Result<DecodedImage, String> {
    stitch_core::decode::decode_image_with_metadata(path)
}

pub fn decode_image(path: &Path) -> Result<DynamicImage, String> {
    Ok(decode_image_with_metadata(path)?.image)
}
