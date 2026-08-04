use std::collections::{HashMap, VecDeque};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Debug, Clone, Serialize, Deserialize, thiserror::Error)]
#[error("{message}")]
#[serde(rename_all = "camelCase")]
pub struct BridgeError {
    pub code: String,
    pub message: String,
    pub details: Option<String>,
    pub recoverable: bool,
}

impl BridgeError {
    pub(crate) fn new(code: &str, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
            details: None,
            recoverable: false,
        }
    }

    pub(crate) fn recoverable(code: &str, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
            details: None,
            recoverable: true,
        }
    }

    pub(crate) fn with_details(mut self, details: impl Into<String>) -> Self {
        self.details = Some(details.into());
        self
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BridgeOperationState {
    Pending,
    InProgress,
    Completed,
    Failed,
    Cancelled,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BridgeProgressEvent {
    pub operation_id: String,
    pub state: BridgeOperationState,
    pub progress: f64,
    pub message: String,
    pub error: Option<BridgeError>,
    pub created_at_utc: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OperationHandle {
    pub operation_id: String,
}

struct OperationControl {
    cancelled: Arc<AtomicBool>,
    events: Arc<Mutex<VecDeque<BridgeProgressEvent>>>,
    result_json: Arc<Mutex<Option<String>>>,
    finished: bool,
    forget_requested: bool,
}

static OPERATIONS: OnceLock<Mutex<HashMap<Uuid, OperationControl>>> = OnceLock::new();

fn operations() -> &'static Mutex<HashMap<Uuid, OperationControl>> {
    OPERATIONS.get_or_init(|| Mutex::new(HashMap::new()))
}

#[derive(Clone)]
pub(crate) struct OperationReporter {
    id: Uuid,
    cancelled: Arc<AtomicBool>,
    events: Arc<Mutex<VecDeque<BridgeProgressEvent>>>,
    result_json: Arc<Mutex<Option<String>>>,
}

impl OperationReporter {
    pub(crate) fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::Acquire)
    }

    pub(crate) fn check_cancelled(&self) -> Result<(), BridgeError> {
        if self.is_cancelled() {
            Err(BridgeError::recoverable(
                "operationCancelled",
                "operation cancelled",
            ))
        } else {
            Ok(())
        }
    }

    pub(crate) fn emit(
        &self,
        state: BridgeOperationState,
        progress: f64,
        message: impl Into<String>,
        error: Option<BridgeError>,
    ) {
        let event = BridgeProgressEvent {
            operation_id: self.id.to_string(),
            state,
            progress: progress.clamp(0.0, 1.0),
            message: message.into(),
            error,
            created_at_utc: Utc::now(),
        };
        if let Ok(mut events) = self.events.lock() {
            const MAX_BUFFERED_EVENTS: usize = 256;
            if events.len() == MAX_BUFFERED_EVENTS {
                events.pop_front();
            }
            events.push_back(event);
        }
    }

    /// Stores the small JSON result produced by a long-running operation.
    /// Full-resolution buffers and binary payloads are deliberately excluded;
    /// callers retrieve this only after observing a completed event.
    pub(crate) fn set_result<T: Serialize>(&self, result: &T) -> Result<(), BridgeError> {
        let encoded = serde_json::to_string(result)
            .map_err(|error| BridgeError::new("operationResultEncodeFailed", error.to_string()))?;
        *self.result_json.lock().map_err(|_| {
            BridgeError::new("operationResultPoisoned", "operation result storage failed")
        })? = Some(encoded);
        Ok(())
    }
}

pub(crate) fn spawn_operation(
    name: &str,
    work: impl FnOnce(OperationReporter) -> Result<(), BridgeError> + Send + 'static,
) -> Result<OperationHandle, BridgeError> {
    let operation_name = name.to_owned();
    let id = Uuid::new_v4();
    let cancelled = Arc::new(AtomicBool::new(false));
    let events = Arc::new(Mutex::new(VecDeque::new()));
    let result_json = Arc::new(Mutex::new(None));
    let reporter = OperationReporter {
        id,
        cancelled: Arc::clone(&cancelled),
        events: Arc::clone(&events),
        result_json: Arc::clone(&result_json),
    };
    reporter.emit(
        BridgeOperationState::Pending,
        0.0,
        format!("{name} queued"),
        None,
    );

    operations()
        .lock()
        .map_err(|_| BridgeError::new("operationRegistryPoisoned", "operation registry failed"))?
        .insert(
            id,
            OperationControl {
                cancelled,
                events,
                result_json,
                finished: false,
                forget_requested: false,
            },
        );

    let thread_reporter = reporter.clone();
    std::thread::Builder::new()
        .name(format!("stitch-{operation_name}-{id}"))
        .spawn(move || {
            thread_reporter.emit(
                BridgeOperationState::InProgress,
                0.0,
                format!("{operation_name} started"),
                None,
            );
            let outcome = catch_unwind(AssertUnwindSafe(|| work(thread_reporter.clone())));
            match outcome {
                Ok(Ok(())) => thread_reporter.emit(
                    BridgeOperationState::Completed,
                    1.0,
                    format!("{operation_name} completed"),
                    None,
                ),
                Ok(Err(error)) if error.code == "operationCancelled" => thread_reporter.emit(
                    BridgeOperationState::Cancelled,
                    1.0,
                    error.message.clone(),
                    Some(error),
                ),
                Ok(Err(error)) => thread_reporter.emit(
                    BridgeOperationState::Failed,
                    1.0,
                    format!("{operation_name} failed"),
                    Some(error),
                ),
                Err(_) => thread_reporter.emit(
                    BridgeOperationState::Failed,
                    1.0,
                    format!("{operation_name} failed"),
                    Some(BridgeError::new(
                        "enginePanic",
                        "the image engine stopped unexpectedly",
                    )),
                ),
            }
            finish_operation(id);
        })
        .map_err(|error| {
            if let Ok(mut registry) = operations().lock() {
                registry.remove(&id);
            }
            BridgeError::new("operationSpawnFailed", error.to_string())
        })?;

    Ok(OperationHandle {
        operation_id: id.to_string(),
    })
}

pub fn poll_operation(operation_id: String) -> Result<Vec<BridgeProgressEvent>, BridgeError> {
    let id = parse_operation_id(&operation_id)?;
    let registry = operations()
        .lock()
        .map_err(|_| BridgeError::new("operationRegistryPoisoned", "operation registry failed"))?;
    let control = registry
        .get(&id)
        .ok_or_else(|| BridgeError::recoverable("operationNotFound", "operation not found"))?;
    let mut events = control
        .events
        .lock()
        .map_err(|_| BridgeError::new("operationEventsPoisoned", "operation events failed"))?;
    Ok(events.drain(..).collect())
}

pub fn cancel_operation(operation_id: String) -> Result<(), BridgeError> {
    let id = parse_operation_id(&operation_id)?;
    let registry = operations()
        .lock()
        .map_err(|_| BridgeError::new("operationRegistryPoisoned", "operation registry failed"))?;
    let control = registry
        .get(&id)
        .ok_or_else(|| BridgeError::recoverable("operationNotFound", "operation not found"))?;
    control.cancelled.store(true, Ordering::Release);
    Ok(())
}

/// Takes the JSON result of a completed operation. Results are one-shot and
/// remain attached to the operation until consumed or `forget_operation` is
/// called.
pub fn take_operation_result(operation_id: String) -> Result<Option<String>, BridgeError> {
    let id = parse_operation_id(&operation_id)?;
    let registry = operations()
        .lock()
        .map_err(|_| BridgeError::new("operationRegistryPoisoned", "operation registry failed"))?;
    let control = registry
        .get(&id)
        .ok_or_else(|| BridgeError::recoverable("operationNotFound", "operation not found"))?;
    let mut result = control.result_json.lock().map_err(|_| {
        BridgeError::new("operationResultPoisoned", "operation result storage failed")
    })?;
    Ok(result.take())
}

/// Requests registry cleanup. A running worker remains addressable until it
/// emits its terminal event, then removes its own entry.
pub fn forget_operation(operation_id: String) -> Result<(), BridgeError> {
    let id = parse_operation_id(&operation_id)?;
    let mut registry = operations()
        .lock()
        .map_err(|_| BridgeError::new("operationRegistryPoisoned", "operation registry failed"))?;
    let control = registry
        .get_mut(&id)
        .ok_or_else(|| BridgeError::recoverable("operationNotFound", "operation not found"))?;
    if control.finished {
        registry.remove(&id);
    } else {
        control.forget_requested = true;
    }
    Ok(())
}

fn finish_operation(id: Uuid) {
    let Ok(mut registry) = operations().lock() else {
        return;
    };
    let should_remove = registry.get_mut(&id).is_some_and(|control| {
        control.finished = true;
        control.forget_requested
    });
    if should_remove {
        registry.remove(&id);
    }
}

fn parse_operation_id(value: &str) -> Result<Uuid, BridgeError> {
    Uuid::parse_str(value).map_err(|_| {
        BridgeError::recoverable("invalidOperationId", "operation ID is not a valid UUID")
    })
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::mpsc;
    use std::sync::Arc;
    use std::time::{Duration, Instant};

    use super::*;

    #[test]
    fn operation_reports_completion() {
        let handle = spawn_operation("test", |reporter| {
            reporter.emit(BridgeOperationState::InProgress, 0.5, "half", None);
            Ok(())
        })
        .expect("operation should start");

        std::thread::sleep(Duration::from_millis(20));
        let events = poll_operation(handle.operation_id.clone()).expect("operation events");
        forget_operation(handle.operation_id).expect("operation cleanup");

        assert!(events
            .iter()
            .any(|event| event.state == BridgeOperationState::Completed));
    }

    #[test]
    fn operation_result_is_one_shot_and_removed_with_operation() {
        let handle = spawn_operation("result", |reporter| {
            reporter.set_result(&serde_json::json!({"groups": 2}))
        })
        .expect("operation should start");

        std::thread::sleep(Duration::from_millis(20));
        let result = take_operation_result(handle.operation_id.clone())
            .expect("result read")
            .expect("stored result");
        assert_eq!(result, r#"{"groups":2}"#);
        assert!(take_operation_result(handle.operation_id.clone())
            .expect("second result read")
            .is_none());
        forget_operation(handle.operation_id.clone()).expect("operation cleanup");
        assert!(take_operation_result(handle.operation_id).is_err());
    }

    #[test]
    fn cancellation_flag_reaches_worker() {
        let handle = spawn_operation("cancel", |reporter| {
            while !reporter.is_cancelled() {
                std::thread::yield_now();
            }
            reporter.check_cancelled()
        })
        .expect("operation should start");

        cancel_operation(handle.operation_id.clone()).expect("cancellation should succeed");
        std::thread::sleep(Duration::from_millis(20));
        let events = poll_operation(handle.operation_id.clone()).expect("operation events");
        forget_operation(handle.operation_id).expect("operation cleanup");

        assert!(events
            .iter()
            .any(|event| event.state == BridgeOperationState::Cancelled));
    }

    #[test]
    fn cancellation_after_worker_commit_keeps_success_terminal() {
        let worker_ready = Arc::new(AtomicBool::new(false));
        let release_worker = Arc::new(AtomicBool::new(false));
        let ready_for_worker = Arc::clone(&worker_ready);
        let release_for_worker = Arc::clone(&release_worker);
        let handle = spawn_operation("commit-race", move |_reporter| {
            // Model work that has atomically committed its destination and is
            // only returning after the caller races to cancel the operation.
            ready_for_worker.store(true, Ordering::Release);
            while !release_for_worker.load(Ordering::Acquire) {
                std::thread::yield_now();
            }
            Ok(())
        })
        .expect("operation should start");

        while !worker_ready.load(Ordering::Acquire) {
            std::thread::yield_now();
        }
        cancel_operation(handle.operation_id.clone()).expect("cancellation should succeed");
        release_worker.store(true, Ordering::Release);
        std::thread::sleep(Duration::from_millis(20));
        let events = poll_operation(handle.operation_id.clone()).expect("operation events");
        forget_operation(handle.operation_id).expect("operation cleanup");

        assert!(events
            .iter()
            .any(|event| event.state == BridgeOperationState::Completed));
        assert!(!events
            .iter()
            .any(|event| event.state == BridgeOperationState::Cancelled));
    }

    #[test]
    fn forgetting_running_operation_defers_removal_until_worker_finishes() {
        let (started_sender, started_receiver) = mpsc::channel();
        let (release_sender, release_receiver) = mpsc::channel();
        let handle = spawn_operation("deferred-forget", move |reporter| {
            started_sender.send(()).expect("signal worker start");
            release_receiver.recv().expect("release worker");
            reporter.check_cancelled()
        })
        .expect("operation should start");
        started_receiver
            .recv_timeout(Duration::from_secs(5))
            .expect("worker should start");

        cancel_operation(handle.operation_id.clone()).expect("cancel operation");
        forget_operation(handle.operation_id.clone()).expect("request operation cleanup");
        assert!(poll_operation(handle.operation_id.clone()).is_ok());

        release_sender.send(()).expect("release worker");
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            match poll_operation(handle.operation_id.clone()) {
                Err(error) if error.code == "operationNotFound" => break,
                Ok(_) if Instant::now() < deadline => std::thread::yield_now(),
                Ok(_) => panic!("finished operation was not removed"),
                Err(error) => panic!("unexpected poll error: {error}"),
            }
        }
    }
}
