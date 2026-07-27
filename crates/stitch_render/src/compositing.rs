#[derive(Debug, Clone)]
pub struct CompositeOptions {
    pub canvas_width: Option<u32>,
    pub canvas_height: Option<u32>,
    pub memory_budget_mb: usize,
    pub enable_seams: bool,
    pub enable_floating_removal: bool,
    pub enable_annotations: bool,
    pub border_width: u32,
    pub border_color: [u8; 4],
    pub device_frame: Option<String>,
    pub background_color: [u8; 4],
}

impl Default for CompositeOptions {
    fn default() -> Self {
        Self {
            canvas_width: None,
            canvas_height: None,
            memory_budget_mb: 256,
            enable_seams: true,
            enable_floating_removal: true,
            enable_annotations: true,
            border_width: 0,
            border_color: [0, 0, 0, 255],
            device_frame: None,
            background_color: [255, 255, 255, 255],
        }
    }
}
