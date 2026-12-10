pub mod annotations;
pub mod compositing;
pub mod error;
mod inpaint;
pub mod mockup;
pub mod preview;
pub mod tiled_canvas;

pub use annotations::{render_annotations, render_annotations_with_assets, AnnotationAssetCache};
pub use compositing::CompositeOptions;
pub use error::RenderError;
pub use mockup::{
    render_image_file_mockup, render_image_in_mockup, render_project_mockup,
    render_project_mockup_cancellable, render_project_mockup_preview,
    render_project_mockup_preview_cancellable, DeviceMockupPreset, DeviceMockupSpec, MockupFitMode,
    MockupRenderResult, MAX_MOCKUP_PREVIEW_DIMENSION,
};
pub use preview::{render_preview, render_preview_with_options};
pub use tiled_canvas::{
    atomic_save_png, render_to_file_cancellable, validate_webp_output_dimensions,
    MAX_WEBP_DIMENSION,
};
