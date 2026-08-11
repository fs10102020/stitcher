use image::DynamicImage;
use std::error::Error;
use std::io;
use std::path::Path;

/// Errors returned by image and document format operations.
///
/// The variants are deliberately coarser than the underlying codec errors so
/// callers can make stable decisions without depending on a codec library's
/// error hierarchy. Underlying I/O and codec errors remain available as
/// sources where the dependency exposes them.
#[derive(Debug, thiserror::Error)]
pub enum FormatError {
    #[error("{0}")]
    InvalidInput(String),
    #[error("{0}")]
    UnsupportedFormat(String),
    #[error("{0}")]
    Metadata(String),
    #[error("{context}: {source}")]
    Io {
        context: String,
        #[source]
        source: io::Error,
    },
    #[error("{context}: {source}")]
    Encoding {
        context: String,
        #[source]
        source: Box<dyn Error + Send + Sync>,
    },
}

pub type FormatResult<T> = Result<T, FormatError>;

impl FormatError {
    pub fn invalid_input(message: impl Into<String>) -> Self {
        Self::InvalidInput(message.into())
    }

    pub fn unsupported_format(message: impl Into<String>) -> Self {
        Self::UnsupportedFormat(message.into())
    }

    pub fn metadata(message: impl Into<String>) -> Self {
        Self::Metadata(message.into())
    }

    pub fn io(context: impl Into<String>, source: io::Error) -> Self {
        Self::Io {
            context: context.into(),
            source,
        }
    }

    pub fn encoding<E>(context: impl Into<String>, source: E) -> Self
    where
        E: Error + Send + Sync + 'static,
    {
        Self::Encoding {
            context: context.into(),
            source: Box::new(source),
        }
    }

    pub(crate) fn image(context: impl Into<String>, source: image::ImageError) -> Self {
        let context = context.into();
        match source {
            image::ImageError::IoError(source) => Self::io(context, source),
            image::ImageError::Unsupported(source) => {
                Self::unsupported_format(format!("{context}: {source}"))
            }
            image::ImageError::Parameter(source) => {
                Self::invalid_input(format!("{context}: {source}"))
            }
            image::ImageError::Limits(source) => {
                Self::invalid_input(format!("{context}: {source}"))
            }
            source => Self::encoding(context, source),
        }
    }

    pub(crate) fn with_context(self, context: impl Into<String>) -> Self {
        let context = context.into();
        match self {
            Self::InvalidInput(message) => Self::invalid_input(format!("{context}: {message}")),
            Self::UnsupportedFormat(message) => {
                Self::unsupported_format(format!("{context}: {message}"))
            }
            Self::Metadata(message) => Self::metadata(format!("{context}: {message}")),
            Self::Io {
                context: inner,
                source,
            } => Self::io(format!("{context}: {inner}"), source),
            Self::Encoding {
                context: inner,
                source,
            } => Self::Encoding {
                context: format!("{context}: {inner}"),
                source,
            },
        }
    }
}

// Existing bridge and core contracts accept format errors as strings. Keep
// that conversion at the boundary while typed callers retain the enum.
impl From<FormatError> for String {
    fn from(error: FormatError) -> Self {
        error.to_string()
    }
}

pub mod color;
pub mod decode;
pub mod pdf;

pub use color::{
    linear_to_srgb, normalize_image, normalize_rgba8, srgb_to_linear, ColorNormalizer, ColorSource,
    HdrPrimaries, HdrTransfer,
};
pub use decode::{
    color_source_for_path, decode_image_region, decode_image_with_metadata, probe_image_metadata,
    write_bounded_thumbnail, DecodedImage, ImageMetadata, ProbedImageMetadata,
    MAX_DISCOVERY_THUMBNAIL_DIMENSION,
};

pub fn decode_image(path: &Path) -> FormatResult<DynamicImage> {
    Ok(decode_image_with_metadata(path)?.image)
}
