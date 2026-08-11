use std::collections::{HashMap, VecDeque};
use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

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

/// Events for the same path within this window are coalesced into one entry so
/// a burst of backend events (create + metadata writes, inotify split events)
/// does not spam the polled queue.
const EVENT_DEBOUNCE: Duration = Duration::from_millis(300);

/// Push an event onto the bounded queue, coalescing burst events for the same
/// path within [`EVENT_DEBOUNCE`]: identical kinds are deduplicated and later
/// kinds replace earlier ones so the consumer sees one change per burst.
fn push_change(queue: &mut VecDeque<FolderChangeEvent>, event: FolderChangeEvent) {
    const MAX_BUFFERED_EVENTS: usize = 512;
    let mut event = event;
    event.paths = normalize_paths(&event.paths);

    if event.error.is_none() && !event.paths.is_empty() {
        let debounce = chrono::TimeDelta::from_std(EVENT_DEBOUNCE).unwrap_or_default();
        let matching_index = queue
            .iter()
            .enumerate()
            .rev()
            .find_map(|(index, previous)| {
                if previous.error.is_some()
                    || previous.paths.is_empty()
                    || !paths_intersect(&previous.paths, &event.paths)
                {
                    return None;
                }
                let elapsed = event
                    .created_at_utc
                    .signed_duration_since(previous.created_at_utc);
                (elapsed >= chrono::TimeDelta::zero() && elapsed <= debounce).then_some(index)
            });
        if let Some(index) = matching_index {
            let mut merged = queue
                .remove(index)
                .expect("the matching queue entry was found by index");
            merged.kind = event.kind;
            merged.created_at_utc = event.created_at_utc;
            merged.paths.extend(event.paths);
            merged.paths.sort();
            merged.paths.dedup();
            queue.insert(index, merged);
            return;
        }
    }
    if queue.len() >= MAX_BUFFERED_EVENTS {
        queue.pop_front();
    }
    queue.push_back(event);
}

fn paths_intersect(left: &[String], right: &[String]) -> bool {
    left.iter()
        .any(|left_path| right.iter().any(|right_path| left_path == right_path))
}

fn normalize_paths(paths: &[String]) -> Vec<String> {
    let mut normalized: Vec<String> = paths.iter().map(|path| normalize_path(path)).collect();
    normalized.sort();
    normalized.dedup();
    normalized
}

fn normalize_path(value: &str) -> String {
    let mut components = Vec::new();
    for component in Path::new(value).components() {
        match component {
            Component::CurDir => {}
            Component::ParentDir
                if components
                    .last()
                    .is_some_and(|last| matches!(last, Component::Normal(_))) =>
            {
                components.pop();
            }
            Component::ParentDir
                if components.last().is_some_and(|last| {
                    matches!(last, Component::RootDir | Component::Prefix(_))
                }) => {}
            component => components.push(component),
        }
    }

    let mut normalized = PathBuf::new();
    for component in components {
        normalized.push(component.as_os_str());
    }
    if normalized.as_os_str().is_empty() {
        ".".into()
    } else {
        normalized.to_string_lossy().into_owned()
    }
}

/// Maps a notify watch error to a stable bridge code, separating the common
/// inotify watch-limit exhaustion (ENOSPC) from generic failures so the UI can
/// explain how to raise `fs.inotify.max_user_watches`.
fn watch_error_code(error: &notify::Error) -> &'static str {
    if matches!(&error.kind, notify::ErrorKind::MaxFilesWatch) {
        "watchInotifyLimit"
    } else {
        "watchFolderFailed"
    }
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
            push_change(&mut queue, event);
        }
    })
    .map_err(|error| BridgeError::new("watchInitializationFailed", error.to_string()))?;

    for path in &paths {
        watcher
            .watch(Path::new(path), RecursiveMode::NonRecursive)
            .map_err(|error| {
                BridgeError::recoverable(watch_error_code(&error), error.to_string())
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

    fn change(paths: Vec<&str>, kind: &str, created_at_utc: DateTime<Utc>) -> FolderChangeEvent {
        FolderChangeEvent {
            paths: paths.into_iter().map(str::to_owned).collect(),
            kind: kind.into(),
            error: None,
            created_at_utc,
        }
    }

    #[test]
    fn push_change_deduplicates_identical_burst_events() {
        let mut queue = VecDeque::new();
        let base = Utc::now();
        for offset in [0, 100, 200] {
            push_change(
                &mut queue,
                change(
                    vec!["/shots/a.png"],
                    "create",
                    base + chrono::Duration::milliseconds(offset),
                ),
            );
        }

        assert_eq!(queue.len(), 1);
        assert_eq!(queue[0].paths, vec!["/shots/a.png".to_string()]);
    }

    #[test]
    fn push_change_merges_kind_changes_for_the_same_burst() {
        let mut queue = VecDeque::new();
        let base = Utc::now();
        push_change(&mut queue, change(vec!["/shots/a.png"], "create", base));
        push_change(
            &mut queue,
            change(
                vec!["/shots/a.png"],
                "modify",
                base + chrono::Duration::milliseconds(50),
            ),
        );

        assert_eq!(queue.len(), 1);
        assert_eq!(queue[0].kind, "modify");
    }

    #[test]
    fn push_change_coalesces_interleaved_normalized_paths() {
        let mut queue = VecDeque::new();
        let base = Utc::now();
        push_change(&mut queue, change(vec!["/shots/a.png"], "create", base));
        push_change(
            &mut queue,
            change(
                vec!["/shots/b.png"],
                "modify",
                base + chrono::Duration::milliseconds(100),
            ),
        );
        push_change(
            &mut queue,
            change(
                vec!["/shots/./a.png"],
                "modify",
                base + chrono::Duration::milliseconds(200),
            ),
        );

        assert_eq!(queue.len(), 2);
        assert_eq!(queue[0].paths, vec!["/shots/a.png".to_string()]);
        assert_eq!(queue[0].kind, "modify");
        assert_eq!(queue[1].paths, vec!["/shots/b.png".to_string()]);
    }

    #[test]
    fn push_change_keeps_events_outside_the_debounce_window() {
        let mut queue = VecDeque::new();
        let base = Utc::now();
        push_change(&mut queue, change(vec!["/shots/a.png"], "create", base));
        push_change(
            &mut queue,
            change(
                vec!["/shots/a.png"],
                "create",
                base + chrono::Duration::milliseconds(500),
            ),
        );
        push_change(&mut queue, change(vec!["/shots/b.png"], "create", base));

        assert_eq!(queue.len(), 3);
    }

    #[test]
    fn watch_error_code_distinguishes_inotify_limits() {
        let limit = notify::Error::new(notify::ErrorKind::MaxFilesWatch);
        let generic = notify::Error::new(notify::ErrorKind::Generic("boom".into()));
        assert_eq!(watch_error_code(&limit), "watchInotifyLimit");
        assert_eq!(watch_error_code(&generic), "watchFolderFailed");
    }
}
