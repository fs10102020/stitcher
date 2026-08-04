//! Narrow, path-based API exposed to Flutter through `flutter_rust_bridge`.
//!
//! Full-resolution pixels stay in Rust-owned project directories. The public
//! API returns project metadata, bounded preview paths, and operation events.

mod frb_generated; /* AUTO INJECTED BY flutter_rust_bridge. */
mod project_access;

pub mod api;
pub mod operation;
pub mod watch;

pub use api::*;
pub use operation::*;
pub use watch::*;
