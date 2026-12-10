//! Typed render errors.
//!
//! Every public rendering entry point returns [`RenderError`] instead of a
//! string, so the bridge can map variants to wire codes exhaustively instead
//! of substring-matching formatted messages.

use std::path::Path;

/// A rendering failure with a stable category.
///
/// The variant set is the contract with `stitch_bridge`: adding a variant is a
/// breaking change for the error mapping and must update the bridge's match.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RenderError {
    /// The operation was cancelled between progress checks.
    Cancelled,
    /// Smart vertical composition found an adjacent pair with no enabled
    /// stitch; the renderer refuses to degrade to plain stacking.
    JoinRequiresReview {
        above_source: String,
        below_source: String,
    },
    /// JPEG cannot address axes beyond 65 535 pixels.
    JpegDimensionLimit { width: u32, height: u32 },
    /// Lossless WebP (VP8L) cannot address axes beyond 16 383 pixels.
    WebpDimensionLimit { width: u32, height: u32 },
    /// The shared render budget was exhausted or overflowed.
    MemoryBudgetExceeded(String),
    /// A source image could not be decoded or validated.
    SourceDecodeFailed { path: String, detail: String },
    /// Filesystem failure while opening, writing, or syncing a path.
    Io { path: String, detail: String },
    /// Invalid input, state, or geometry (empty canvases, interlaced PNGs,
    /// unsupported encodings, annotation geometry errors).
    Invalid(String),
    /// Arithmetic overflow on a size, offset, or count.
    Overflow(String),
}

impl RenderError {
    pub fn io(path: impl AsRef<Path>, detail: impl Into<String>) -> Self {
        Self::Io {
            path: path.as_ref().display().to_string(),
            detail: detail.into(),
        }
    }

    pub fn invalid(message: impl Into<String>) -> Self {
        Self::Invalid(message.into())
    }

    pub fn overflow(message: impl Into<String>) -> Self {
        Self::Overflow(message.into())
    }

    /// The wire code `stitch_bridge` maps this variant to.
    pub fn code(&self) -> &'static str {
        match self {
            RenderError::Cancelled => "operationCancelled",
            RenderError::JoinRequiresReview { .. } => "joinRequiresReview",
            RenderError::JpegDimensionLimit { .. } => "jpegDimensionLimit",
            RenderError::WebpDimensionLimit { .. } => "webpDimensionLimit",
            RenderError::MemoryBudgetExceeded(_) => "memoryBudgetExceeded",
            RenderError::SourceDecodeFailed { .. } => "sourceDecodeFailed",
            RenderError::Io { .. } | RenderError::Invalid(_) | RenderError::Overflow(_) => {
                "renderFailed"
            }
        }
    }

    /// Whether the failure is recoverable by changing user input (as opposed
    /// to a corrupted document or an engine bug).
    pub fn is_recoverable(&self) -> bool {
        matches!(
            self,
            RenderError::Cancelled
                | RenderError::JoinRequiresReview { .. }
                | RenderError::JpegDimensionLimit { .. }
                | RenderError::WebpDimensionLimit { .. }
                | RenderError::MemoryBudgetExceeded(_)
                | RenderError::Invalid(_)
        )
    }
}

impl std::fmt::Display for RenderError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            RenderError::Cancelled => write!(formatter, "operation cancelled"),
            RenderError::JoinRequiresReview {
                above_source,
                below_source,
            } => write!(
                formatter,
                "smart vertical pair {above_source}-{below_source} has no enabled stitch; refusing to stack"
            ),
            RenderError::JpegDimensionLimit { width, height } => write!(
                formatter,
                "JPEG export is limited to 65535 pixels per axis; requested {width}x{height}"
            ),
            RenderError::WebpDimensionLimit { width, height } => write!(
                formatter,
                "WebP export is limited to 16383 pixels per axis; requested {width}x{height}"
            ),
            RenderError::MemoryBudgetExceeded(detail) => {
                write!(formatter, "render memory budget exceeded: {detail}")
            }
            RenderError::SourceDecodeFailed { path, detail } => {
                write!(formatter, "failed to decode source {path}: {detail}")
            }
            RenderError::Io { path, detail } => {
                write!(formatter, "I/O failure at {path}: {detail}")
            }
            RenderError::Invalid(message) => write!(formatter, "{message}"),
            RenderError::Overflow(message) => write!(formatter, "{message}"),
        }
    }
}

impl std::error::Error for RenderError {}

/// Attaches the failing path to I/O-style errors, mirroring the previous
/// `format!("open {}: {error}", path.display())` conventions without losing
/// the typed category.
pub(crate) trait IoContext<T> {
    fn io_context(self, path: impl AsRef<Path>) -> Result<T, RenderError>;
}

impl<T, E: std::fmt::Display> IoContext<T> for Result<T, E> {
    fn io_context(self, path: impl AsRef<Path>) -> Result<T, RenderError> {
        self.map_err(|error| RenderError::io(path, error.to_string()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wire_codes_are_stable_and_exhaustive() {
        let cases = [
            (RenderError::Cancelled, "operationCancelled", true),
            (
                RenderError::JoinRequiresReview {
                    above_source: "a".into(),
                    below_source: "b".into(),
                },
                "joinRequiresReview",
                true,
            ),
            (
                RenderError::JpegDimensionLimit {
                    width: 70000,
                    height: 100,
                },
                "jpegDimensionLimit",
                true,
            ),
            (
                RenderError::WebpDimensionLimit {
                    width: 20000,
                    height: 100,
                },
                "webpDimensionLimit",
                true,
            ),
            (
                RenderError::MemoryBudgetExceeded("stripe".into()),
                "memoryBudgetExceeded",
                true,
            ),
            (
                RenderError::SourceDecodeFailed {
                    path: "s.png".into(),
                    detail: "bad".into(),
                },
                "sourceDecodeFailed",
                false,
            ),
            (
                RenderError::io("/tmp/out.png", "permission denied"),
                "renderFailed",
                false,
            ),
            (
                RenderError::invalid("slice height is zero"),
                "renderFailed",
                true,
            ),
            (
                RenderError::overflow("size overflow"),
                "renderFailed",
                false,
            ),
        ];
        for (error, expected_code, expected_recoverable) in cases {
            assert_eq!(error.code(), expected_code);
            assert_eq!(error.is_recoverable(), expected_recoverable);
        }
    }

    #[test]
    fn io_context_attaches_the_failing_path() {
        let failure: Result<(), std::io::Error> = Err(std::io::Error::new(
            std::io::ErrorKind::PermissionDenied,
            "denied",
        ));
        let error = failure.io_context("/tmp/out.png").unwrap_err();
        assert!(matches!(
            &error,
            RenderError::Io { path, detail }
                if path == "/tmp/out.png" && detail == "denied"
        ));
        assert!(error.to_string().contains("/tmp/out.png"));
    }

    #[test]
    fn join_requires_review_message_names_both_sources() {
        let error = RenderError::JoinRequiresReview {
            above_source: "src-a".into(),
            below_source: "src-b".into(),
        };
        let message = error.to_string();
        assert!(message.contains("src-a"));
        assert!(message.contains("src-b"));
        assert!(message.contains("no enabled stitch"));
    }
}
