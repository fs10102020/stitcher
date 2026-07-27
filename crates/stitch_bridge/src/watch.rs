use std::collections::{HashMap, VecDeque};
use std::path::Path;
use std::sync::{Arc, Mutex, OnceLock};

use chrono::{DateTime, Utc};
use notify::{EventKind, RecommendedWatcher, RecursiveMode, Watcher};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::BridgeError;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderWatchHandle {
    pub watch_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderChangeEvent {
    pub paths: Vec<String>,
    pub kind: String,
    pub error: Option<String>,
    pub created_at_utc: DateTime<Utc>,
}

struct WatchRegistration {
    _watcher: RecommendedWatcher,
    events: Arc<Mutex<VecDeque<FolderChangeEvent>>>,
}

static WATCHES: OnceLock<Mutex<HashMap<Uuid, WatchRegistration>>> = OnceLock::new();

fn watches() -> &'static Mutex<HashMap<Uuid, WatchRegistration>> {
    WATCHES.get_or_init(|| Mutex::new(HashMap::new()))
}

pub fn start_folder_watch(paths: Vec<String>) -> Result<FolderWatchHandle, BridgeError> {
    if paths.is_empty() {
        return Err(BridgeError::recoverable(
            "watchFoldersEmpty",
            "choose at least one folder to watch",
        ));
    }
    for path in &paths {
        if !Path::new(path).is_dir() {
            return Err(BridgeError::recoverable(
                "watchFolderUnavailable",
                format!("folder is unavailable: {path}"),
            ));
        }
    }

    let id = Uuid::new_v4();
    let events = Arc::new(Mutex::new(VecDeque::new()));
    let callback_events = Arc::clone(&events);
    let mut watcher = notify::recommended_watcher(move |result: notify::Result<notify::Event>| {
        let event = match result {
            Ok(event) => FolderChangeEvent {
                paths: event
                    .paths
                    .into_iter()
                    .filter(|path| is_supported_image(path))
                    .map(|path| path.to_string_lossy().into_owned())
                    .collect(),
                kind: wire_event_kind(&event.kind).into(),
                error: None,
                created_at_utc: Utc::now(),
            },
            Err(error) => FolderChangeEvent {
                paths: Vec::new(),
                kind: "error".into(),
                error: Some(error.to_string()),
                created_at_utc: Utc::now(),
            },
        };
        if event.paths.is_empty() && event.error.is_none() {
            return;
        }
        if let Ok(mut queue) = callback_events.lock() {
            const MAX_BUFFERED_EVENTS: usize = 512;
            if queue.len() == MAX_BUFFERED_EVENTS {
                queue.pop_front();
            }
            queue.push_back(event);
        }
    })
    .map_err(|error| BridgeError::new("watchInitializationFailed", error.to_string()))?;

    for path in &paths {
        watcher
            .watch(Path::new(path), RecursiveMode::NonRecursive)
            .map_err(|error| {
                BridgeError::recoverable("watchFolderFailed", error.to_string())
                    .with_details(path.clone())
            })?;
    }

    watches()
        .lock()
        .map_err(|_| BridgeError::new("watchRegistryPoisoned", "watch registry failed"))?
        .insert(
            id,
            WatchRegistration {
                _watcher: watcher,
                events,
            },
        );
    Ok(FolderWatchHandle {
        watch_id: id.to_string(),
    })
}

pub fn poll_folder_watch(watch_id: String) -> Result<Vec<FolderChangeEvent>, BridgeError> {
    let id = parse_watch_id(&watch_id)?;
    let registry = watches()
        .lock()
        .map_err(|_| BridgeError::new("watchRegistryPoisoned", "watch registry failed"))?;
    let watch = registry
        .get(&id)
        .ok_or_else(|| BridgeError::recoverable("watchNotFound", "folder watch not found"))?;
    let mut events = watch
        .events
        .lock()
        .map_err(|_| BridgeError::new("watchEventsPoisoned", "watch events failed"))?;
    Ok(events.drain(..).collect())
}

pub fn stop_folder_watch(watch_id: String) -> Result<(), BridgeError> {
    let id = parse_watch_id(&watch_id)?;
    let removed = watches()
        .lock()
        .map_err(|_| BridgeError::new("watchRegistryPoisoned", "watch registry failed"))?
        .remove(&id);
    if removed.is_none() {
        return Err(BridgeError::recoverable(
            "watchNotFound",
            "folder watch not found",
        ));
    }
    Ok(())
}

fn parse_watch_id(value: &str) -> Result<Uuid, BridgeError> {
    Uuid::parse_str(value)
        .map_err(|_| BridgeError::recoverable("invalidWatchId", "watch ID is not a valid UUID"))
}

/// Maps notify's nested, backend-specific event kinds to the small stable
/// vocabulary exposed over the Flutter bridge.
fn wire_event_kind(kind: &EventKind) -> &'static str {
    match kind {
        EventKind::Create(_) => "create",
        EventKind::Modify(_) => "modify",
        EventKind::Remove(_) => "remove",
        EventKind::Access(_) => "access",
        EventKind::Any | EventKind::Other => "other",
    }
}

fn is_supported_image(path: &Path) -> bool {
    path.extension()
        .and_then(|extension| extension.to_str())
        .is_some_and(|extension| {
            matches!(
                extension.to_ascii_lowercase().as_str(),
                "png" | "jpg" | "jpeg"
            )
        })
}

#[cfg(test)]
mod tests {
    use notify::event::{CreateKind, ModifyKind, RemoveKind};
    use tempfile::tempdir;

    use super::*;

    #[test]
    fn folder_watch_lifecycle_is_explicit() {
        let directory = tempdir().expect("temporary directory");
        let handle = start_folder_watch(vec![directory.path().to_string_lossy().into_owned()])
            .expect("watch should start");

        let initial = poll_folder_watch(handle.watch_id.clone()).expect("watch should be readable");
        stop_folder_watch(handle.watch_id).expect("watch should stop");

        assert!(initial.is_empty());
    }

    #[test]
    fn folder_watch_rejects_missing_directory() {
        let error = start_folder_watch(vec!["/definitely/missing/stitch-folder".into()])
            .expect_err("missing watch folder should fail");

        assert_eq!(error.code, "watchFolderUnavailable");
    }

    #[test]
    fn folder_watch_rejects_empty_paths_before_starting() {
        let error =
            start_folder_watch(Vec::new()).expect_err("an empty watch request should be rejected");

        assert_eq!(error.code, "watchFoldersEmpty");
    }

    #[test]
    fn folder_watch_events_use_stable_wire_kinds() {
        assert_eq!(
            wire_event_kind(&EventKind::Create(CreateKind::File)),
            "create"
        );
        assert_eq!(
            wire_event_kind(&EventKind::Modify(ModifyKind::Any)),
            "modify"
        );
        assert_eq!(
            wire_event_kind(&EventKind::Remove(RemoveKind::File)),
            "remove"
        );
        assert_eq!(wire_event_kind(&EventKind::Other), "other");
    }

    #[test]
    fn folder_watch_filters_to_compiled_image_codecs() {
        assert!(is_supported_image(Path::new("capture.png")));
        assert!(is_supported_image(Path::new("capture.JPEG")));
        assert!(!is_supported_image(Path::new("capture.webp")));
        assert!(!is_supported_image(Path::new("capture.gif")));
    }
}
