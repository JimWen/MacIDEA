//! Cooperative operation cancellation and per-thread deadline tracking.

use crate::protocol::{CoreError, ErrorCode};
use sha2::{Digest, Sha256};
use std::cell::RefCell;
use std::collections::{BTreeSet, HashMap};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

#[derive(Clone)]
/// Cancellation flag and absolute deadline installed for the current command.
struct State {
    cancelled: Arc<AtomicBool>,
    deadline: Option<Instant>,
}

// Each live scope owns a token. A nested request with the same ID temporarily
// becomes the cancellation target without unregistering its still-live caller.
type Registrations = HashMap<String, Vec<Arc<AtomicBool>>>;
const RECENT_TTL: Duration = Duration::from_secs(30);
const RECENT_LIMIT: usize = 4096;

// Fixed-size digests bound retained memory even for legacy callers supplying long IDs.
type RecentID = [u8; 32];

#[derive(Default)]
struct RecentOperations {
    timestamps: HashMap<RecentID, Instant>,
    by_age: BTreeSet<(Instant, RecentID)>,
}

impl RecentOperations {
    fn prune(&mut self, now: Instant) {
        while let Some(&(inserted, id)) = self.by_age.first() {
            if now.duration_since(inserted) < RECENT_TTL {
                break;
            }
            self.remove(&id);
        }
    }

    fn remove(&mut self, id: &RecentID) -> bool {
        if let Some(time) = self.timestamps.remove(id) {
            self.by_age.remove(&(time, *id));
            true
        } else {
            false
        }
    }

    fn insert(&mut self, id: RecentID, now: Instant) {
        self.remove(&id);
        if self.by_age.len() == RECENT_LIMIT {
            let (_, oldest) = self
                .by_age
                .pop_first()
                .expect("full cache contains an entry");
            self.timestamps.remove(&oldest);
        }
        self.timestamps.insert(id, now);
        self.by_age.insert((now, id));
    }
}

#[derive(Default)]
struct Registry {
    active: Registrations,
    pre_cancelled: RecentOperations,
    completed: RecentOperations,
}

static OPERATIONS: OnceLock<Mutex<Registry>> = OnceLock::new();

thread_local! {
    static CURRENT: RefCell<Option<State>> = const { RefCell::new(None) };
}

/// Guard that installs cancellation and timeout state for the current thread.
///
/// Dropping the scope unregisters the operation and restores the previous
/// thread-local state, including when a command exits through an error path.
pub struct Scope {
    operation_id: Option<String>,
    /// A synchronous callback may execute another Core request on this thread.
    previous_state: Option<State>,
    /// Remove only this registration, including when same-ID requests overlap.
    cancelled: Arc<AtomicBool>,
}

impl Scope {
    /// Begins a cancellable operation with an optional relative timeout.
    pub fn begin(operation_id: Option<String>, timeout_milliseconds: Option<u64>) -> Self {
        let cancelled = Arc::new(AtomicBool::new(false));
        if let Some(operation_id) = operation_id.as_deref() {
            let mut registry = registry()
                .lock()
                .expect("operation registry should not be poisoned");
            registry.pre_cancelled.prune(Instant::now());
            if registry
                .pre_cancelled
                .remove(&Sha256::digest(operation_id).into())
            {
                cancelled.store(true, Ordering::Release);
            }
            registry
                .active
                .entry(operation_id.to_string())
                .or_default()
                .push(Arc::clone(&cancelled));
        }
        let previous_state = CURRENT.with(|current| {
            current.replace(Some(State {
                cancelled: Arc::clone(&cancelled),
                deadline: timeout_milliseconds
                    .filter(|milliseconds| *milliseconds > 0)
                    .map(|milliseconds| Instant::now() + Duration::from_millis(milliseconds)),
            }))
        });
        Self {
            operation_id,
            previous_state,
            cancelled,
        }
    }
}

impl Drop for Scope {
    fn drop(&mut self) {
        CURRENT.with(|current| current.replace(self.previous_state.take()));
        if let Some(operation_id) = self.operation_id.take() {
            let mut registry = registry()
                .lock()
                .expect("operation registry should not be poisoned");
            if let Some(tokens) = registry.active.get_mut(&operation_id) {
                tokens.retain(|token| !Arc::ptr_eq(token, &self.cancelled));
                if tokens.is_empty() {
                    registry.active.remove(&operation_id);
                    let now = Instant::now();
                    registry.completed.prune(now);
                    registry
                        .completed
                        .insert(Sha256::digest(&operation_id).into(), now);
                }
            }
        }
    }
}

pub fn cancel(operation_id: &str) -> bool {
    let mut registry = registry()
        .lock()
        .expect("operation registry should not be poisoned");
    if let Some(token) = registry
        .active
        .get(operation_id)
        .and_then(|tokens| tokens.last())
    {
        token.store(true, Ordering::Release);
        return true;
    }
    let now = Instant::now();
    let id = Sha256::digest(operation_id).into();
    registry.completed.prune(now);
    if !registry.completed.timestamps.contains_key(&id) {
        registry.pre_cancelled.prune(now);
        registry.pre_cancelled.insert(id, now);
    }
    // The public cancellation ABI reports whether a live scope was signalled.
    false
}

pub fn check() -> Result<(), CoreError> {
    CURRENT.with(|current| {
        let Some(state) = current.borrow().as_ref().cloned() else {
            return Ok(());
        };
        if state.cancelled.load(Ordering::Acquire) {
            return Err(CoreError::new(
                ErrorCode::Cancelled,
                "Operation was cancelled",
            ));
        }
        if state
            .deadline
            .is_some_and(|deadline| Instant::now() >= deadline)
        {
            state.cancelled.store(true, Ordering::Release);
            return Err(CoreError::new(ErrorCode::TimedOut, "Operation timed out"));
        }
        Ok(())
    })
}

/// Runs bounded outcome inspection after a mutation's cancellation or deadline.
///
/// Cleanup must determine whether a ref already moved without inheriting the
/// cancelled request token. The original thread state is restored on every exit.
pub(crate) fn with_cleanup_deadline<T>(timeout: Duration, operation: impl FnOnce() -> T) -> T {
    struct RestoreState(Option<State>);
    impl Drop for RestoreState {
        fn drop(&mut self) {
            CURRENT.with(|current| *current.borrow_mut() = self.0.take());
        }
    }
    let previous = CURRENT.with(|current| {
        current.replace(Some(State {
            cancelled: Arc::new(AtomicBool::new(false)),
            deadline: Some(Instant::now() + timeout),
        }))
    });
    let _restore = RestoreState(previous);
    operation()
}

fn registry() -> &'static Mutex<Registry> {
    OPERATIONS.get_or_init(|| Mutex::new(Registry::default()))
}

#[cfg(test)]
mod tests {
    use super::{cancel, check, Scope};
    use crate::protocol::ErrorCode;
    use std::thread;
    use std::time::Duration;

    #[test]
    fn nested_scopes_restore_the_outer_cancellation_registration() {
        let outer = Scope::begin(Some("nested-cancellation".into()), None);
        {
            let _inner = Scope::begin(Some("nested-cancellation".into()), None);
            assert!(cancel("nested-cancellation"));
            assert!(matches!(check().unwrap_err().code, ErrorCode::Cancelled));
        }
        assert!(
            check().is_ok(),
            "The inner cancellation must not replace the outer token"
        );
        assert!(cancel("nested-cancellation"));
        assert!(matches!(check().unwrap_err().code, ErrorCode::Cancelled));
        drop(outer);
        assert!(!cancel("nested-cancellation"));
    }

    #[test]
    fn nested_scopes_restore_the_outer_deadline() {
        let _outer = Scope::begin(None, None);
        // Install an already reached monotonic deadline, avoiding sleeps or a
        // machine-speed dependency while testing restoration across a callback.
        super::CURRENT.with(|state| {
            state.borrow_mut().as_mut().unwrap().deadline = Some(std::time::Instant::now())
        });
        {
            let _inner = Scope::begin(None, None);
            assert!(check().is_ok());
        }
        assert!(matches!(check().unwrap_err().code, ErrorCode::TimedOut));
    }

    #[test]
    fn cancellation_is_visible_to_the_active_scope() {
        let _scope = Scope::begin(Some("cancellation-test".to_string()), None);
        assert!(cancel("cancellation-test"));
        assert!(matches!(check().unwrap_err().code, ErrorCode::Cancelled));
    }

    #[test]
    fn deadline_returns_a_stable_timeout_error() {
        let _scope = Scope::begin(Some("timeout-test".to_string()), Some(1));
        thread::sleep(Duration::from_millis(3));
        assert!(matches!(check().unwrap_err().code, ErrorCode::TimedOut));
    }
    #[test]
    fn pre_cancel_is_consumed_and_late_cancel_does_not_poison_reuse() {
        let id = "markdown-pre-cancel";
        assert!(!cancel(id));
        {
            let _first = Scope::begin(Some(id.into()), None);
            assert!(matches!(check().unwrap_err().code, ErrorCode::Cancelled));
        }
        assert!(!cancel(id));
        let _next = Scope::begin(Some(id.into()), None);
        assert!(check().is_ok());
    }

    #[test]
    fn recent_ids_expire_and_evict_at_the_count_boundary() {
        use super::{RecentOperations, RECENT_LIMIT, RECENT_TTL};
        use std::time::Instant;
        let now = Instant::now();
        let mut recent = RecentOperations::default();
        for index in 0..=RECENT_LIMIT {
            let mut id = [0; 32];
            id[..8].copy_from_slice(&(index as u64).to_be_bytes());
            recent.insert(id, now + Duration::from_micros(index as u64));
        }
        assert_eq!(recent.timestamps.len(), RECENT_LIMIT);
        assert!(!recent.remove(&[0; 32]));
        recent.prune(now + RECENT_TTL + Duration::from_secs(1));
        assert!(recent.timestamps.is_empty() && recent.by_age.is_empty());
    }
}
