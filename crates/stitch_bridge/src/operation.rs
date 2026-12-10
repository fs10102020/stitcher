use std::collections::{HashMap, VecDeque};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{sync_channel, Receiver, SyncSender, TrySendError};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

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
    finished_at: Option<Instant>,
}

static OPERATIONS: OnceLock<Mutex<HashMap<Uuid, OperationControl>>> = OnceLock::new();

type WorkerJob = Box<dyn FnOnce() + Send + 'static>;

const WORKER_COUNT: usize = 2;
const WORKER_QUEUE_CAPACITY: usize = 8;
#[cfg(test)]
const MAX_ACTIVE_OPERATIONS: usize = WORKER_COUNT + WORKER_QUEUE_CAPACITY;
const FINISHED_OPERATION_TTL: Duration = Duration::from_secs(5 * 60);
const MAX_FINISHED_OPERATIONS: usize = 128;

static WORKERS: OnceLock<Result<SyncSender<WorkerJob>, String>> = OnceLock::new();

fn operations() -> &'static Mutex<HashMap<Uuid, OperationControl>> {
    OPERATIONS.get_or_init(|| Mutex::new(HashMap::new()))
}

fn worker_sender() -> Result<&'static SyncSender<WorkerJob>, BridgeError> {
    let result = WORKERS.get_or_init(|| {
        let (sender, receiver) = sync_channel::<WorkerJob>(WORKER_QUEUE_CAPACITY);
        let receiver = Arc::new(Mutex::new(receiver));
        for index in 0..WORKER_COUNT {
            let receiver = Arc::clone(&receiver);
            std::thread::Builder::new()
                .name(format!("stitch-worker-{index}"))
                .spawn(move || worker_loop(receiver))
                .map_err(|error| error.to_string())?;
        }
        Ok(sender)
    });
    result
        .as_ref()
        .map_err(|error| BridgeError::new("operationWorkerStartFailed", error.clone()))
}

fn worker_loop(receiver: Arc<Mutex<Receiver<WorkerJob>>>) {
    loop {
        let job = match receiver.lock() {
            Ok(receiver) => receiver.recv(),
            Err(_) => return,
        };
        match job {
            Ok(job) => job(),
            Err(_) => return,
        }
    }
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
    let sender = worker_sender()?;
    spawn_operation_with_sender(sender, name, work)
}

fn spawn_operation_with_sender(
    sender: &SyncSender<WorkerJob>,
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

    let mut registry = operations()
        .lock()
        .map_err(|_| BridgeError::new("operationRegistryPoisoned", "operation registry failed"))?;
    prune_finished_operations(&mut registry);
    registry.insert(
        id,
        OperationControl {
            cancelled,
            events,
            result_json,
            finished: false,
            forget_requested: false,
            finished_at: None,
        },
    );

    let thread_reporter = reporter.clone();
    let job: WorkerJob = Box::new(move || {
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
    });
    if let Err(error) = sender.try_send(job) {
        // Remove via the already-held guard; re-locking `operations()` here
        // would self-deadlock on the non-reentrant mutex.
        registry.remove(&id);
        return Err(match error {
            TrySendError::Full(_) => BridgeError::recoverable(
                "operationQueueFull",
                "the image engine is busy; try again shortly",
            ),
            TrySendError::Disconnected(_) => {
                BridgeError::new("operationWorkerUnavailable", "operation workers stopped")
            }
        });
    }
    drop(registry);

    Ok(OperationHandle {
        operation_id: id.to_string(),
    })
}

pub fn poll_operation(operation_id: String) -> Result<Vec<BridgeProgressEvent>, BridgeError> {
    let id = parse_operation_id(&operation_id)?;
    let mut registry = operations()
        .lock()
        .map_err(|_| BridgeError::new("operationRegistryPoisoned", "operation registry failed"))?;
    prune_finished_operations(&mut registry);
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
    let mut registry = operations()
        .lock()
        .map_err(|_| BridgeError::new("operationRegistryPoisoned", "operation registry failed"))?;
    prune_finished_operations(&mut registry);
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
    let mut registry = operations()
        .lock()
        .map_err(|_| BridgeError::new("operationRegistryPoisoned", "operation registry failed"))?;
    prune_finished_operations(&mut registry);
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
    prune_finished_operations(&mut registry);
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
        control.finished_at = Some(Instant::now());
        control.forget_requested
    });
    if should_remove {
        registry.remove(&id);
    }
}

fn prune_finished_operations(registry: &mut HashMap<Uuid, OperationControl>) {
    prune_finished_operations_at(registry, Instant::now());
}

fn prune_finished_operations_at(registry: &mut HashMap<Uuid, OperationControl>, now: Instant) {
    registry.retain(|_, control| {
        !control.finished
            || control.finished_at.is_none_or(|finished_at| {
                now.saturating_duration_since(finished_at) < FINISHED_OPERATION_TTL
            })
    });

    let mut finished: Vec<(Uuid, Instant)> = registry
        .iter()
        .filter_map(|(id, control)| control.finished_at.map(|at| (*id, at)))
        .collect();
    if finished.len() <= MAX_FINISHED_OPERATIONS {
        return;
    }
    finished.sort_by_key(|(_, finished_at)| *finished_at);
    let remove_count = finished.len() - MAX_FINISHED_OPERATIONS;
    for (id, _) in finished.into_iter().take(remove_count) {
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
    use std::sync::{Arc, Barrier};
    use std::time::{Duration, Instant};

    use super::*;

    fn drain_until_terminal(operation_id: &str) -> Vec<BridgeProgressEvent> {
        let deadline = Instant::now() + Duration::from_secs(30);
        let mut collected = Vec::new();
        loop {
            let batch = poll_operation(operation_id.to_owned()).expect("operation events");
            let saw_terminal = batch.iter().any(|event| {
                matches!(
                    event.state,
                    BridgeOperationState::Completed
                        | BridgeOperationState::Failed
                        | BridgeOperationState::Cancelled
                )
            });
            collected.extend(batch);
            if saw_terminal {
                return collected;
            }
            assert!(
                Instant::now() < deadline,
                "operation {operation_id} did not reach a terminal state"
            );
            std::thread::yield_now();
        }
    }

    #[test]
    fn operation_reports_completion() {
        let (done_tx, done_rx) = mpsc::channel();
        let handle = spawn_operation("test", move |reporter| {
            reporter.emit(BridgeOperationState::InProgress, 0.5, "half", None);
            let _ = done_tx.send(());
            Ok(())
        })
        .expect("operation should start");

        done_rx
            .recv_timeout(Duration::from_secs(30))
            .expect("worker should execute");
        let events = drain_until_terminal(&handle.operation_id);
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

        let events = drain_until_terminal(&handle.operation_id);
        assert!(events
            .iter()
            .any(|event| event.state == BridgeOperationState::Completed));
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
        let (started_tx, started_rx) = mpsc::channel();
        let handle = spawn_operation("cancel", move |reporter| {
            let _ = started_tx.send(());
            while !reporter.is_cancelled() {
                std::thread::yield_now();
            }
            reporter.check_cancelled()
        })
        .expect("operation should start");

        started_rx
            .recv_timeout(Duration::from_secs(30))
            .expect("worker should start");
        cancel_operation(handle.operation_id.clone()).expect("cancellation should succeed");
        let events = drain_until_terminal(&handle.operation_id);
        forget_operation(handle.operation_id).expect("operation cleanup");

        assert!(events
            .iter()
            .any(|event| event.state == BridgeOperationState::Cancelled));
    }

    #[test]
    fn cancellation_after_worker_commit_keeps_success_terminal() {
        let (ready_tx, ready_rx) = mpsc::channel();
        let (release_tx, release_rx) = mpsc::channel();
        let handle = spawn_operation("commit-race", move |_reporter| {
            // Model work that has atomically committed its destination and is
            // only returning after the caller races to cancel the operation.
            let _ = ready_tx.send(());
            release_rx
                .recv_timeout(Duration::from_secs(30))
                .expect("release worker");
            Ok(())
        })
        .expect("operation should start");

        ready_rx
            .recv_timeout(Duration::from_secs(30))
            .expect("worker should reach commit point");
        cancel_operation(handle.operation_id.clone()).expect("cancellation should succeed");
        release_tx.send(()).expect("release worker");
        let events = drain_until_terminal(&handle.operation_id);
        forget_operation(handle.operation_id).expect("operation cleanup");

        assert!(events
            .iter()
            .any(|event| event.state == BridgeOperationState::Completed));
        assert!(!events
            .iter()
            .any(|event| event.state == BridgeOperationState::Cancelled));
    }

    #[test]
    fn queue_saturation_and_disconnect_clean_up_without_deadlock() {
        let (sender, receiver) = sync_channel::<WorkerJob>(MAX_ACTIVE_OPERATIONS);
        let mut queued_handles = Vec::with_capacity(MAX_ACTIVE_OPERATIONS);
        for index in 0..MAX_ACTIVE_OPERATIONS {
            let handle =
                spawn_operation_with_sender(&sender, &format!("queued-{index}"), |_| Ok(()))
                    .expect("slot within capacity should enqueue");
            queued_handles.push(handle);
        }

        let saturated = spawn_operation_with_sender(&sender, "overflow", |_| Ok(()))
            .expect_err("queue past MAX_ACTIVE_OPERATIONS must return operationQueueFull");
        assert_eq!(saturated.code, "operationQueueFull");
        assert!(saturated.recoverable);

        // Registry mutex must remain unlocked and responsive after rollback.
        for handle in &queued_handles {
            let events = poll_operation(handle.operation_id.clone())
                .expect("existing queued entries remain pollable");
            assert!(events
                .iter()
                .any(|event| event.state == BridgeOperationState::Pending));
        }

        // Drain and execute the queued jobs, then verify disconnect rollback too.
        for _ in 0..MAX_ACTIVE_OPERATIONS {
            let job = receiver.recv().expect("queued job");
            job();
        }
        for handle in queued_handles {
            let events = drain_until_terminal(&handle.operation_id);
            assert!(events
                .iter()
                .any(|event| event.state == BridgeOperationState::Completed));
            forget_operation(handle.operation_id).expect("cleanup queued handle");
        }

        drop(receiver);
        let disconnected = spawn_operation_with_sender(&sender, "disconnected", |_| Ok(()))
            .expect_err("disconnected worker channel must return operationWorkerUnavailable");
        assert_eq!(disconnected.code, "operationWorkerUnavailable");
        assert!(!disconnected.recoverable);
    }

    #[test]
    fn concurrent_poll_cancel_and_forget_stress_remains_consistent() {
        let mut handles = Vec::new();
        let release = Arc::new(AtomicBool::new(false));
        for index in 0..6 {
            let release_flag = Arc::clone(&release);
            let cancel_sensitive = index % 2 == 0;
            let handle = spawn_operation(&format!("stress-{index}"), move |reporter| {
                reporter.emit(BridgeOperationState::InProgress, 0.25, "running", None);
                while !release_flag.load(Ordering::Acquire) {
                    if cancel_sensitive && reporter.is_cancelled() {
                        return reporter.check_cancelled();
                    }
                    std::thread::yield_now();
                }
                if cancel_sensitive {
                    reporter.check_cancelled()?;
                }
                reporter.set_result(&serde_json::json!({"index": index}))?;
                Ok(())
            })
            .expect("stress operation should start");
            handles.push((handle.operation_id, cancel_sensitive));
        }

        let start_barrier = Arc::new(Barrier::new(4));
        let ids_for_poll: Vec<String> = handles.iter().map(|(id, _)| id.clone()).collect();
        let ids_for_cancel: Vec<String> = handles
            .iter()
            .filter(|(_, cancel_sensitive)| *cancel_sensitive)
            .map(|(id, _)| id.clone())
            .collect();
        let ids_for_forget: Vec<String> = handles.iter().map(|(id, _)| id.clone()).collect();

        let b1 = Arc::clone(&start_barrier);
        let poller = std::thread::spawn(move || {
            b1.wait();
            for _ in 0..8 {
                for id in &ids_for_poll {
                    let _ = poll_operation(id.clone());
                }
                std::thread::yield_now();
            }
        });

        let b2 = Arc::clone(&start_barrier);
        let canceller = std::thread::spawn(move || {
            b2.wait();
            for id in &ids_for_cancel {
                let _ = cancel_operation(id.clone());
            }
        });

        let b3 = Arc::clone(&start_barrier);
        let forgetter = std::thread::spawn(move || {
            b3.wait();
            for id in &ids_for_forget {
                let _ = forget_operation(id.clone());
            }
        });

        start_barrier.wait();
        release.store(true, Ordering::Release);
        poller.join().expect("poller thread");
        canceller.join().expect("canceller thread");
        forgetter.join().expect("forgetter thread");

        // All forgotten operations must eventually be removed once workers finish.
        let deadline = Instant::now() + Duration::from_secs(30);
        for (id, _) in handles {
            loop {
                match poll_operation(id.clone()) {
                    Err(error) if error.code == "operationNotFound" => break,
                    Ok(_) if Instant::now() < deadline => std::thread::yield_now(),
                    Ok(_) => panic!("forgotten operation {id} leaked in registry"),
                    Err(error) => panic!("unexpected poll error for {id}: {error}"),
                }
            }
        }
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
            .recv_timeout(Duration::from_secs(30))
            .expect("worker should start");

        cancel_operation(handle.operation_id.clone()).expect("cancel operation");
        forget_operation(handle.operation_id.clone()).expect("request operation cleanup");
        assert!(poll_operation(handle.operation_id.clone()).is_ok());

        release_sender.send(()).expect("release worker");
        let deadline = Instant::now() + Duration::from_secs(30);
        loop {
            match poll_operation(handle.operation_id.clone()) {
                Err(error) if error.code == "operationNotFound" => break,
                Ok(_) if Instant::now() < deadline => std::thread::yield_now(),
                Ok(_) => panic!("finished operation was not removed"),
                Err(error) => panic!("unexpected poll error: {error}"),
            }
        }
    }

    #[test]
    fn terminal_operation_reaper_expires_and_bounds_retention() {
        let now = Instant::now();
        let expired_id = Uuid::new_v4();
        let active_id = Uuid::new_v4();
        let control = |finished: bool, finished_at: Option<Instant>| OperationControl {
            cancelled: Arc::new(AtomicBool::new(false)),
            events: Arc::new(Mutex::new(VecDeque::new())),
            result_json: Arc::new(Mutex::new(None)),
            finished,
            forget_requested: false,
            finished_at,
        };
        let mut registry = HashMap::new();
        registry.insert(
            expired_id,
            control(
                true,
                Some(now - FINISHED_OPERATION_TTL - Duration::from_secs(1)),
            ),
        );
        registry.insert(active_id, control(false, None));
        for _ in 0..=MAX_FINISHED_OPERATIONS {
            registry.insert(Uuid::new_v4(), control(true, Some(now)));
        }

        prune_finished_operations_at(&mut registry, now);

        assert!(!registry.contains_key(&expired_id));
        assert!(registry.contains_key(&active_id));
        assert!(
            registry.values().filter(|control| control.finished).count() <= MAX_FINISHED_OPERATIONS
        );
    }
}
