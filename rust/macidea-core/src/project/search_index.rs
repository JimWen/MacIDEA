//! Incremental workspace search indexing with exact final-content matching.

use crate::project::files::{
    read_indexed_file_content, relative_path, FileContentOutcome, VisibilityRules,
};
use crate::project::index_persistence::{self, FileStamp};
use crate::project::symbols::extract_symbols;
use crate::protocol::{CoreError, ErrorCode, SearchMatch};
use ignore::gitignore::{Gitignore, GitignoreBuilder};
use rayon::prelude::*;
use roaring::RoaringBitmap;
use rustc_hash::{FxHashMap, FxHashSet};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, HashMap};
use std::ffi::OsString;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc, Mutex, OnceLock, RwLock, Weak,
};

/// A workspace-local search index shared by file search, Search Everywhere,
/// Replace in Files, and zero-LSP lightweight symbol lookup. The postings are
/// file-level on purpose: the final matcher still reads the current file, so
/// regex, whole-word and unsaved-buffer semantics remain exact.
pub(crate) struct WorkspaceSearchIndex {
    files: Vec<Option<IndexedFile>>,
    /// Same repository, ancestor and workspace ignore stamps as the disk cache.
    gitignore_fingerprint: [u8; 32],
    live_file_ids: RoaringBitmap,
    next_file_id: u32,
    is_compacted: bool,
    policy_bytes: usize,
    path_to_id: FxHashMap<String, u32>,
    /// Number of indexed descendant files beneath each ancestor directory prefix,
    /// enabling O(1) directory descendant checks during watcher updates.
    directory_descendant_counts: FxHashMap<String, usize>,
    postings: FxHashMap<u32, RoaringBitmap>,
    /// Lowercased symbol name mapped to `(file_id, symbol_index)` entries for
    /// O(log N) exact and prefix cross-file lightweight lookup.
    symbols_by_lower_name: BTreeMap<String, Vec<(u32, u32)>>,
    /// Workspace-relative paths of unreadable or vanished entries skipped while collecting files.
    skipped_paths: Vec<String>,
}

/// Content indexing outcome distinguishing binary assets from short or unreadable files.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum ContentIndexState {
    /// Plain UTF-8 text with at least one indexed trigram.
    Indexed,
    /// Plain UTF-8 text shorter than three lowercase UTF-8 bytes; must still be inspected directly.
    ShortText,
    /// Regular file within the size budget that is non-UTF-8 or contains binary bytes.
    Binary,
    /// Unreadable, oversize, or non-regular file that scoped previews must report explicitly.
    UnreadableOrOversize,
}

/// Searchable file contents and symbols stored under a stable numeric ID.
pub(crate) struct IndexedFile {
    pub(crate) path: String,
    stamp: Option<FileStamp>,
    content_state: ContentIndexState,
    /// True only when the text contains a non-ASCII scalar that Unicode simple-case-folds
    /// to ASCII (`U+017F` long s -> `s`, `U+212A` Kelvin -> `k`).
    has_ascii_casefold_non_ascii: bool,
    pub(crate) symbols: Vec<IndexedSymbol>,
}

impl IndexedFile {
    fn as_persisted_ref(&self) -> Option<index_persistence::PersistedFileEntryRef<'_>> {
        let stamp = self.stamp?;
        Some(index_persistence::PersistedFileEntryRef::new(
            &self.path,
            stamp,
            self.content_state,
            self.has_ascii_casefold_non_ascii,
            &self.symbols,
        ))
    }
}

/// The only symbol kinds emitted by the source scanners.
#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub(crate) enum IndexedSymbolKind {
    /// Type declaration.
    Type = 0,
    /// Function, method, or value declaration.
    Symbol = 1,
}

impl IndexedSymbolKind {
    /// Preserve the search contract independently of the compact storage tag.
    pub(crate) fn as_wire_str(self) -> &'static str {
        match self {
            Self::Type => "type",
            Self::Symbol => "symbol",
        }
    }
}

#[derive(Clone)]
/// Normalized workspace symbol retained for Search Everywhere and lightweight lookup.
pub(crate) struct IndexedSymbol {
    pub(crate) name: String,
    pub(crate) kind: IndexedSymbolKind,
    pub(crate) line: usize,
    pub(crate) utf16_column: usize,
    pub(crate) signature: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
/// Result of attempting to apply watcher paths to an existing index.
pub(crate) enum UpdateOutcome {
    /// No compatible cached index existed, so there was nothing to update.
    NotIndexed,
    /// Every changed file was applied to the existing index in place.
    Updated,
    /// A directory or visibility change invalidated the index's global file set.
    RequiresRebuild,
}

#[derive(Debug, Clone, Copy)]
/// Counts surfaced after building or updating a workspace index.
pub(crate) struct SearchIndexStats {
    pub(crate) file_count: usize,
    pub(crate) symbol_count: usize,
    pub(crate) posting_count: usize,
}

#[derive(Clone, Hash, PartialEq, Eq)]
struct IndexKey {
    root: PathBuf,
    hidden_directories: Vec<String>,
    hidden_file_patterns: Vec<String>,
}

type SharedIndex = Arc<RwLock<WorkspaceSearchIndex>>;
type IndexSlot = Arc<Mutex<Option<SharedIndex>>>;

const MAX_CACHED_BYTES: usize = 256 * 1024 * 1024;

/// A request pins its slot up to the last read guard, including early returns.
pub(crate) struct IndexQuery<'a> {
    store: &'a Mutex<SearchIndexCache>,
    index: Option<SharedIndex>,
    pin: Option<IndexSlot>,
}

impl std::ops::Deref for IndexQuery<'_> {
    type Target = SharedIndex;
    fn deref(&self) -> &Self::Target {
        self.index.as_ref().unwrap()
    }
}

impl Drop for IndexQuery<'_> {
    fn drop(&mut self) {
        drop(self.index.take());
        drop(self.pin.take());
        enforce_budget(self.store);
    }
}

fn enforce_budget(store: &Mutex<SearchIndexCache>) {
    let evicted = store.lock().is_ok_and(|mut cache| cache.trim(false));
    if evicted {
        pressure_relief();
    }
}

fn pressure_relief() {
    #[cfg(target_os = "macos")]
    {
        unsafe extern "C" {
            fn malloc_zone_pressure_relief(zone: *mut std::ffi::c_void, goal: usize) -> usize;
        }
        // SAFETY: null selects all malloc zones and zero requests best-effort relief.
        unsafe {
            malloc_zone_pressure_relief(std::ptr::null_mut(), 0);
        }
    }
}

const MAX_CONCURRENT_PERSISTS: usize = 2;
const PARALLEL_EXTRACTION_THRESHOLD: usize = 16;
const EXTRACTION_BATCH_SIZE: usize = 1024;

/// Metadata needed to stream an already-built index to the disk cache off the
/// caller's critical path.
struct PendingSnapshotPersist {
    cache_dir: PathBuf,
    root: PathBuf,
    rules_fingerprint: [u8; 32],
    gitignore_fingerprint: [u8; 32],
}

static IN_FLIGHT_PERSISTS: OnceLock<Mutex<FxHashSet<PathBuf>>> = OnceLock::new();

fn in_flight_persists() -> &'static Mutex<FxHashSet<PathBuf>> {
    IN_FLIGHT_PERSISTS.get_or_init(|| Mutex::new(FxHashSet::default()))
}

fn save_index_snapshot(
    index: &WorkspaceSearchIndex,
    pending: &PendingSnapshotPersist,
    cancelled: &AtomicBool,
) {
    if !index.is_compacted || cancelled.load(Ordering::Relaxed) {
        return;
    }
    let entry_count = index
        .files
        .iter()
        .filter_map(Option::as_ref)
        .filter(|file| file.stamp.is_some())
        .count();
    if entry_count != index.files.len() {
        return;
    }
    let entries = index
        .files
        .iter()
        .filter_map(Option::as_ref)
        .filter_map(IndexedFile::as_persisted_ref);
    index_persistence::save_snapshot_streaming_in(
        &pending.cache_dir,
        &pending.root,
        pending.rules_fingerprint,
        pending.gitignore_fingerprint,
        entry_count,
        entries,
        &index.postings,
        cancelled,
    );
}

fn spawn_background_persist(
    index: Weak<RwLock<WorkspaceSearchIndex>>,
    pending: PendingSnapshotPersist,
    cancelled: Arc<AtomicBool>,
) {
    let snapshot_path = index_persistence::snapshot_path_in(
        &pending.cache_dir,
        &pending.root,
        &pending.rules_fingerprint,
    );
    {
        let Ok(mut active) = in_flight_persists().lock() else {
            return;
        };
        if active.len() >= MAX_CONCURRENT_PERSISTS || active.contains(&snapshot_path) {
            return;
        }
        active.insert(snapshot_path.clone());
    }

    struct InFlightGuard(PathBuf);
    impl Drop for InFlightGuard {
        fn drop(&mut self) {
            if let Ok(mut active) = in_flight_persists().lock() {
                active.remove(&self.0);
            }
        }
    }

    let guard = InFlightGuard(snapshot_path);
    // `spawn` moves `guard` into the worker closure and drops it on spawn
    // failure as well as on worker exit, keeping `IN_FLIGHT_PERSISTS` balanced.
    let _ = std::thread::Builder::new()
        .name("macidea-idx-save".to_string())
        .spawn(move || {
            let _guard = guard;
            if cancelled.load(Ordering::Relaxed) {
                return;
            }
            let Some(index) = index.upgrade() else {
                return;
            };
            if let Ok(read_guard) = index.read() {
                save_index_snapshot(&read_guard, &pending, &cancelled);
            };
        });
}

struct CachedIndexEntry {
    slot: IndexSlot,
    last_used_seq: u64,
    cancelled: Arc<AtomicBool>,
}

impl Drop for CachedIndexEntry {
    fn drop(&mut self) {
        self.cancelled.store(true, Ordering::Release);
    }
}

struct SearchIndexCache {
    entries: HashMap<IndexKey, CachedIndexEntry>,
    next_seq: u64,
    focused: Option<PathBuf>,
    byte_limit: usize,
    evicted: Vec<Weak<RwLock<WorkspaceSearchIndex>>>,
}

impl SearchIndexCache {
    fn new() -> Self {
        Self {
            entries: HashMap::new(),
            next_seq: 1,
            focused: None,
            byte_limit: MAX_CACHED_BYTES,
            evicted: Vec::new(),
        }
    }

    fn next_seq(&mut self) -> u64 {
        let seq = self.next_seq;
        self.next_seq = self.next_seq.wrapping_add(1);
        seq
    }

    fn get_or_insert_slot(&mut self, cache_key: &IndexKey) -> IndexSlot {
        let seq = self.next_seq();
        let slot = {
            let entry = self
                .entries
                .entry(cache_key.clone())
                .or_insert_with(|| CachedIndexEntry {
                    slot: Arc::new(Mutex::new(None)),
                    last_used_seq: seq,
                    cancelled: Arc::new(AtomicBool::new(false)),
                });
            entry.last_used_seq = seq;
            Arc::clone(&entry.slot)
        };
        slot
    }

    fn cached_bytes(&self) -> usize {
        self.entries
            .values()
            .filter_map(|entry| {
                let slot = entry.slot.try_lock().ok()?;
                let index = slot.as_ref()?.try_read().ok()?;
                Some(index.policy_bytes)
            })
            .sum()
    }

    fn trim(&mut self, all_inactive: bool) -> bool {
        self.evicted.retain(|index| index.strong_count() != 0);
        let mut removed = false;
        while all_inactive || self.cached_bytes() > self.byte_limit {
            let Some(key) = self
                .entries
                .iter()
                .filter(|(key, entry)| {
                    self.focused.as_ref() != Some(&key.root) && Arc::strong_count(&entry.slot) == 1
                })
                .min_by_key(|(_, entry)| entry.last_used_seq)
                .map(|(key, _)| key.clone())
            else {
                break;
            };
            if let Some(entry) = self.entries.remove(&key) {
                entry.cancelled.store(true, Ordering::Release);
                if let Ok(slot) = entry.slot.try_lock() {
                    if let Some(index) = slot.as_ref() {
                        self.evicted.push(Arc::downgrade(index));
                    }
                }
                removed = true;
            }
        }
        removed
    }

    fn matching_slots_touching_lru(&mut self, root: &Path) -> Vec<IndexSlot> {
        let canonical_root = root.canonicalize().unwrap_or_else(|_| root.to_path_buf());
        let seq = self.next_seq();
        let mut matched = Vec::new();
        for (key, entry) in self.entries.iter_mut() {
            if key.root == canonical_root || key.root == root {
                entry.last_used_seq = seq;
                matched.push(Arc::clone(&entry.slot));
            }
        }
        matched
    }

    fn invalidate_root(&mut self, root: &Path) {
        let canonical =
            canonicalize_with_missing_components(root).unwrap_or_else(|| root.to_path_buf());
        self.entries
            .retain(|key, _| key.root != root && key.root != canonical);
    }

    fn matching_entries(&self, root: &Path) -> Vec<(IndexKey, IndexSlot)> {
        self.entries
            .iter()
            .filter(|(key, _)| key.root == root)
            .map(|(key, entry)| (key.clone(), Arc::clone(&entry.slot)))
            .collect()
    }

    fn slot_touching_lru(&mut self, cache_key: &IndexKey) -> Option<IndexSlot> {
        let seq = self.next_seq();
        self.entries.get_mut(cache_key).map(|entry| {
            entry.last_used_seq = seq;
            Arc::clone(&entry.slot)
        })
    }
}

/// Optional focus change and memory pressure level from the host.
#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct CachePolicyRequest {
    focused_root: Option<PathBuf>,
    #[serde(default)]
    trim: bool,
    #[serde(default)]
    critical: bool,
}

/// Policy accounting excludes temporary search results and the allocator's free lists.
#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct CachePolicyStats {
    index_cache_bytes: usize,
    evicted_strong_references: usize,
}

/// Protect the focused root and current requests while trimming inactive workspaces.
pub(crate) fn cache_policy(request: CachePolicyRequest) -> Result<CachePolicyStats, CoreError> {
    let focus = request
        .focused_root
        .map(|root| root.canonicalize().unwrap_or(root));
    let mut store = cache()
        .lock()
        .map_err(|_| CoreError::new(ErrorCode::Unknown, "Search index lock was poisoned"))?;
    if let Some(root) = focus {
        store.focused = (!root.as_os_str().is_empty()).then_some(root);
    }
    let removed = store.trim(request.trim || request.critical);
    let stats = CachePolicyStats {
        index_cache_bytes: store.cached_bytes(),
        evicted_strong_references: store.evicted.iter().map(Weak::strong_count).sum(),
    };
    drop(store);
    if request.critical {
        crate::git::trim_idle_history();
    }
    if removed || request.trim || request.critical {
        pressure_relief();
    }
    Ok(stats)
}

static INDEX_CACHE: OnceLock<Mutex<SearchIndexCache>> = OnceLock::new();

fn cache() -> &'static Mutex<SearchIndexCache> {
    INDEX_CACHE.get_or_init(|| Mutex::new(SearchIndexCache::new()))
}

fn key(root: &Path, rules: &VisibilityRules) -> IndexKey {
    IndexKey {
        root: root.to_path_buf(),
        hidden_directories: rules.hidden_directories.clone(),
        hidden_file_patterns: rules.hidden_file_patterns.clone(),
    }
}

fn get_or_build_in<'a>(
    store: &'a Mutex<SearchIndexCache>,
    root: &Path,
    rules: &VisibilityRules,
) -> Result<IndexQuery<'a>, CoreError> {
    // Deduplicate concurrent builds per workspace key without holding the global
    // cache lock across directory traversal and file reads of unrelated workspaces.
    let cache_key = key(root, rules);
    let (slot, cancelled) = {
        let mut indexes = store
            .lock()
            .map_err(|_| CoreError::new(ErrorCode::Unknown, "Search index lock was poisoned"))?;
        (
            indexes.get_or_insert_slot(&cache_key),
            indexes.entries[&cache_key].cancelled.clone(),
        )
    };
    let mut entry = slot
        .lock()
        .map_err(|_| CoreError::new(ErrorCode::Unknown, "Search index slot lock was poisoned"))?;
    if let Some(index) = entry.as_ref() {
        return Ok(IndexQuery {
            store,
            index: Some(index.clone()),
            pin: Some(slot.clone()),
        });
    }
    let (built, pending_persist) = WorkspaceSearchIndex::build_for_cache(root, rules)?;
    let index = Arc::new(RwLock::new(built));
    *entry = Some(Arc::clone(&index));
    drop(entry);
    if let Some(pending) = pending_persist {
        if let Ok(mut guard) = index.write() {
            guard.compact();
        }
        spawn_background_persist(Arc::downgrade(&index), pending, cancelled);
    }
    Ok(IndexQuery {
        store,
        index: Some(index),
        pin: Some(slot),
    })
}

fn get_cached_in<'a>(store: &'a Mutex<SearchIndexCache>, root: &Path) -> Option<IndexQuery<'a>> {
    let slots = {
        let Ok(mut indexes) = store.lock() else {
            return None;
        };
        indexes.matching_slots_touching_lru(root)
    };
    for slot in slots {
        // Never block lightweight editor interactions on an in-flight disk build.
        if let Ok(guard) = slot.try_lock() {
            if let Some(index) = guard.as_ref() {
                return Some(IndexQuery {
                    store,
                    index: Some(index.clone()),
                    pin: Some(slot.clone()),
                });
            }
        }
    }
    None
}

fn invalidate_root_in(store: &Mutex<SearchIndexCache>, root: &Path) {
    let Ok(mut indexes) = store.lock() else {
        return;
    };
    indexes.invalidate_root(root);
}

pub(crate) fn get_or_build(
    root: &Path,
    rules: &VisibilityRules,
) -> Result<IndexQuery<'static>, CoreError> {
    get_or_build_in(cache(), root, rules)
}

pub(crate) fn get_cached(root: &Path) -> Option<IndexQuery<'static>> {
    get_cached_in(cache(), root)
}

pub(crate) fn invalidate_root(root: &Path) {
    invalidate_root_in(cache(), root);
}

/// Snapshot inputs for checking a live index without a second directory walk.
#[derive(Default)]
pub(super) struct SnapshotStamps {
    /// One stamp for each visible path, in snapshot order.
    pub(super) files: Vec<FileStamp>,
    /// Ignore files encountered before applying workspace visibility rules.
    pub(super) gitignores: Vec<PathBuf>,
}

/// Keep only indexes proven current by the tree walk and Git ignore metadata.
/// Different filters, ignored paths, or an in-flight build can make the sets
/// incomparable. Conservatively evict those slots without blocking other roots.
pub(super) fn validate_snapshot(
    root: &Path,
    rules: &VisibilityRules,
    paths: &[String],
    stamps: Option<&SnapshotStamps>,
) {
    let Ok(store) = cache().lock() else { return };
    let slots = store.matching_entries(root);
    drop(store);
    if slots.is_empty() {
        return;
    }
    let mut excludes = Sha256::new();
    if init_git_repo_excludes(root, &mut Vec::new(), &mut excludes) {
        if let Some(stamps) = stamps {
            for path in &stamps.gitignores {
                if let Some(stamp) = ignore_file_stamp(path) {
                    hash_ignore_file_stamp(&mut excludes, &relative_path(path, root), stamp);
                }
            }
        }
    }
    let gitignore_fingerprint: [u8; 32] = excludes.finalize().into();
    let requested = key(root, rules);
    for (key, slot) in slots {
        let fresh = key == requested
            && stamps.is_some_and(|stamps| {
                let Ok(entry) = slot.try_lock() else {
                    return false;
                };
                let Some(shared) = entry.as_ref() else {
                    return false;
                };
                let Ok(index) = shared.try_read() else {
                    return false;
                };
                index.gitignore_fingerprint == gitignore_fingerprint
                    && index.skipped_paths.is_empty()
                    && paths.len() == index.path_to_id.len()
                    && paths.len() == stamps.files.len()
                    && paths.iter().zip(&stamps.files).all(|(path, stamp)| {
                        index
                            .id_for_path(path)
                            .and_then(|id| index.file(id))
                            .and_then(|file| file.stamp)
                            == Some(*stamp)
                    })
            });
        if !fresh {
            if let Ok(mut store) = cache().lock() {
                if store
                    .entries
                    .get(&key)
                    .is_some_and(|entry| Arc::ptr_eq(&entry.slot, &slot))
                {
                    if let Some(entry) = store.entries.remove(&key) {
                        entry.cancelled.store(true, Ordering::Release);
                    }
                }
            }
        }
    }
}

pub(crate) fn update_cached_file(root: &Path, path: &Path) {
    let slots = {
        let Ok(indexes) = cache().lock() else {
            return;
        };
        indexes.matching_entries(root)
    };
    if slots.is_empty() {
        return;
    }
    let Some(absolute) = normalized_update_path(root, &path.to_string_lossy()) else {
        return;
    };
    let relative = relative_path(&absolute, root);
    let metadata = fs::symlink_metadata(&absolute).ok();
    for (cache_key, slot) in slots {
        let Ok(mut slot_guard) = slot.lock() else {
            continue;
        };
        let Some(index) = slot_guard.clone() else {
            continue;
        };
        let rules = VisibilityRules {
            hidden_directories: cache_key.hidden_directories,
            hidden_file_patterns: cache_key.hidden_file_patterns,
        };
        let should_invalidate = if let Ok(mut guard) = index.write() {
            if is_gitignore_config_path(&relative) || guard.has_skipped_entry(&relative) {
                true
            } else {
                guard.update_file(root, &absolute, &relative, metadata.as_ref(), &rules);
                guard.compact_if_needed();
                false
            }
        } else {
            false
        };
        if should_invalidate {
            *slot_guard = None;
        }
    }
    enforce_budget(cache());
}

/// Updates existing files in-place when a watcher reports file-only changes.
/// Directory events deliberately request a full rebuild because they can add or
/// remove an arbitrary number of descendants.
pub(crate) fn update_paths(
    root: &Path,
    rules: &VisibilityRules,
    paths: &[String],
) -> UpdateOutcome {
    let cache_key = key(root, rules);
    let slot = {
        let Ok(mut indexes) = cache().lock() else {
            return UpdateOutcome::NotIndexed;
        };
        indexes.slot_touching_lru(&cache_key)
    };
    let Some(slot) = slot else {
        return UpdateOutcome::NotIndexed;
    };
    let Some(index) = slot.lock().ok().and_then(|guard| guard.clone()) else {
        return UpdateOutcome::NotIndexed;
    };
    let query = IndexQuery {
        store: cache(),
        index: Some(index),
        pin: Some(slot),
    };
    let Ok(mut index) = query.write() else {
        return UpdateOutcome::RequiresRebuild;
    };

    for value in paths {
        let Some(absolute) = normalized_update_path(root, value) else {
            continue;
        };
        let relative = relative_path(&absolute, root);
        if is_gitignore_config_path(&relative) {
            return UpdateOutcome::RequiresRebuild;
        }
        let metadata = fs::symlink_metadata(&absolute).ok();
        if index.has_skipped_entry(&relative) {
            return UpdateOutcome::RequiresRebuild;
        }
        if metadata.as_ref().is_some_and(|value| value.is_dir()) {
            return UpdateOutcome::RequiresRebuild;
        }
        if metadata.is_none() && index.has_descendant(&relative) {
            return UpdateOutcome::RequiresRebuild;
        }
        index.update_file(root, &absolute, &relative, metadata.as_ref(), rules);
    }
    index.compact_if_needed();
    UpdateOutcome::Updated
}

impl WorkspaceSearchIndex {
    #[cfg(test)]
    fn build(root: &Path, rules: &VisibilityRules) -> Result<Self, CoreError> {
        let cache_dir = index_persistence::cache_directory();
        Self::build_with_cache_dir(root, rules, cache_dir.as_deref()).map(|(index, _)| index)
    }

    fn build_for_cache(
        root: &Path,
        rules: &VisibilityRules,
    ) -> Result<(Self, Option<PendingSnapshotPersist>), CoreError> {
        let cache_dir = index_persistence::cache_directory();
        Self::build_with_cache_dir_internal(
            root,
            rules,
            cache_dir.as_deref(),
            false,
            EXTRACTION_BATCH_SIZE,
        )
        .map(|(index, _, pending)| (index, pending))
    }

    #[cfg(test)]
    fn build_with_cache_dir(
        root: &Path,
        rules: &VisibilityRules,
        cache_dir: Option<&Path>,
    ) -> Result<(Self, usize), CoreError> {
        Self::build_with_cache_dir_internal(root, rules, cache_dir, true, EXTRACTION_BATCH_SIZE)
            .map(|(index, reused, _)| (index, reused))
    }

    fn build_with_cache_dir_internal(
        root: &Path,
        rules: &VisibilityRules,
        cache_dir: Option<&Path>,
        persist_sync: bool,
        batch_size: usize,
    ) -> Result<(Self, usize, Option<PendingSnapshotPersist>), CoreError> {
        // RAM snapshot validation also needs stamps when persistence is disabled.
        let need_stamps = true;
        let mut collected: Vec<(PathBuf, Option<FileStamp>)> = Vec::new();
        let mut skipped_paths = Vec::new();
        let mut gitignore_hasher = Sha256::new();
        let mut ignore_stack = Vec::new();
        let in_git_repo = init_git_repo_excludes(root, &mut ignore_stack, &mut gitignore_hasher);
        collect_files(
            root,
            root,
            rules,
            in_git_repo,
            need_stamps,
            &mut ignore_stack,
            &mut gitignore_hasher,
            &mut collected,
            &mut skipped_paths,
        )?;
        crate::protocol::cancellation::check()?;

        let rules_fingerprint = index_persistence::fingerprint_rules(rules);
        let gitignore_fingerprint: [u8; 32] = gitignore_hasher.finalize().into();
        let persisted = cache_dir.and_then(|dir| {
            let stamps: FxHashMap<_, _> = collected
                .iter()
                .filter_map(|(path, stamp)| Some((relative_path(path, root), (*stamp)?)))
                .collect();
            index_persistence::load_snapshot_in(
                dir,
                root,
                &rules_fingerprint,
                &gitignore_fingerprint,
                |path, stamp| stamps.get(path) == Some(&stamp),
            )
        });

        let postings_capacity = if collected.len() >= 128 { 16_384 } else { 0 };
        let mut index = Self {
            files: Vec::with_capacity(collected.len()),
            gitignore_fingerprint,
            live_file_ids: RoaringBitmap::new(),
            next_file_id: 0,
            is_compacted: false,
            policy_bytes: 0,
            path_to_id: FxHashMap::with_capacity_and_hasher(collected.len(), Default::default()),
            directory_descendant_counts: FxHashMap::default(),
            postings: FxHashMap::with_capacity_and_hasher(postings_capacity, Default::default()),
            symbols_by_lower_name: BTreeMap::new(),
            skipped_paths,
        };

        let persisted_entries = persisted.as_ref().map(|loaded| loaded.entry_count);
        let mut reusable_map = persisted
            .map(|loaded| {
                index.postings = loaded.postings;
                loaded.entries
            })
            .unwrap_or_default();

        let mut reused_count = 0usize;
        let persist_enabled = index.skipped_paths.is_empty() && cache_dir.is_some();
        let total_collected = collected.len();
        let batch_size = batch_size.max(1);

        let misses_count = if reusable_map.is_empty() {
            // Cold-build fast path: skip sequential relative_path allocation and
            // compute relative paths + trigrams + symbols together in parallel chunks.
            for chunk in collected.chunks(batch_size) {
                crate::protocol::cancellation::check()?;
                let extracted: Vec<(
                    String,
                    Option<FileStamp>,
                    Vec<u32>,
                    ContentIndexState,
                    Vec<IndexedSymbol>,
                    bool,
                )> = if chunk.len() >= PARALLEL_EXTRACTION_THRESHOLD {
                    chunk
                        .par_iter()
                        .map(|(path, stamp)| {
                            let relative = relative_path(path, root);
                            let (trigrams, content_state, symbols, has_ascii_casefold_non_ascii) =
                                read_search_data(path, &relative);
                            (
                                relative,
                                *stamp,
                                trigrams,
                                content_state,
                                symbols,
                                has_ascii_casefold_non_ascii,
                            )
                        })
                        .collect()
                } else {
                    let mut rows = Vec::with_capacity(chunk.len());
                    for (path, stamp) in chunk {
                        crate::protocol::cancellation::check()?;
                        let relative = relative_path(path, root);
                        let (trigrams, content_state, symbols, has_ascii_casefold_non_ascii) =
                            read_search_data(path, &relative);
                        rows.push((
                            relative,
                            *stamp,
                            trigrams,
                            content_state,
                            symbols,
                            has_ascii_casefold_non_ascii,
                        ));
                    }
                    rows
                };

                for (
                    relative,
                    stamp,
                    trigrams,
                    content_state,
                    symbols,
                    has_ascii_casefold_non_ascii,
                ) in extracted
                {
                    crate::protocol::cancellation::check()?;
                    index.insert_extracted(
                        relative,
                        stamp,
                        trigrams,
                        content_state,
                        symbols,
                        has_ascii_casefold_non_ascii,
                    );
                }
            }
            total_collected
        } else {
            let mut remap = vec![u32::MAX; persisted_entries.unwrap_or_default()];
            let mut misses: Vec<(PathBuf, String, Option<FileStamp>)> = Vec::new();
            for (path, stamp) in collected {
                crate::protocol::cancellation::check()?;
                let relative = relative_path(&path, root);
                if let Some(live_stamp) = stamp {
                    if let Some((old_id, cached)) = reusable_map.remove(&relative) {
                        if cached.stamp == live_stamp {
                            if let Some((rel, state, symbols, has_ascii_casefold_non_ascii)) =
                                cached.into_extracted()
                            {
                                remap[old_id as usize] = index.next_file_id;
                                index.insert_extracted(
                                    rel,
                                    Some(live_stamp),
                                    Vec::new(),
                                    state,
                                    symbols,
                                    has_ascii_casefold_non_ascii,
                                );
                                reused_count += 1;
                                continue;
                            }
                        }
                    }
                }
                misses.push((path, relative, stamp));
            }
            drop(reusable_map);
            if remap
                .iter()
                .enumerate()
                .any(|(old, &new)| old as u32 != new)
            {
                index.remap_postings(&remap);
            }

            let miss_count = misses.len();
            // Process only cache-miss files in bounded chunks so peak intermediate memory
            // stays flat on large repositories while keeping parallel extraction deterministic.
            for chunk in misses.chunks(batch_size) {
                crate::protocol::cancellation::check()?;
                let extracted: Vec<(
                    String,
                    Option<FileStamp>,
                    Vec<u32>,
                    ContentIndexState,
                    Vec<IndexedSymbol>,
                    bool,
                )> = if chunk.len() >= PARALLEL_EXTRACTION_THRESHOLD {
                    chunk
                        .par_iter()
                        .map(|(path, relative, stamp)| {
                            let (trigrams, content_state, symbols, has_ascii_casefold_non_ascii) =
                                read_search_data(path, relative);
                            (
                                relative.clone(),
                                *stamp,
                                trigrams,
                                content_state,
                                symbols,
                                has_ascii_casefold_non_ascii,
                            )
                        })
                        .collect()
                } else {
                    let mut rows = Vec::with_capacity(chunk.len());
                    for (path, relative, stamp) in chunk {
                        crate::protocol::cancellation::check()?;
                        let (trigrams, content_state, symbols, has_ascii_casefold_non_ascii) =
                            read_search_data(path, relative);
                        rows.push((
                            relative.clone(),
                            *stamp,
                            trigrams,
                            content_state,
                            symbols,
                            has_ascii_casefold_non_ascii,
                        ));
                    }
                    rows
                };

                for (
                    relative,
                    stamp,
                    trigrams,
                    content_state,
                    symbols,
                    has_ascii_casefold_non_ascii,
                ) in extracted
                {
                    crate::protocol::cancellation::check()?;
                    index.insert_extracted(
                        relative,
                        stamp,
                        trigrams,
                        content_state,
                        symbols,
                        has_ascii_casefold_non_ascii,
                    );
                }
            }
            miss_count
        };

        let had_mutations = misses_count > 0 || persisted_entries != Some(total_collected);

        let pending_persist = if persist_enabled && had_mutations {
            cache_dir.map(|dir| PendingSnapshotPersist {
                cache_dir: dir.to_path_buf(),
                root: root.to_path_buf(),
                rules_fingerprint,
                gitignore_fingerprint,
            })
        } else {
            None
        };

        index.recount_bytes();
        if persist_sync {
            index.compact();
            if let Some(pending) = pending_persist.as_ref() {
                save_index_snapshot(&index, pending, &AtomicBool::new(false));
            }
            return Ok((index, reused_count, None));
        }

        Ok((index, reused_count, pending_persist))
    }

    fn add_file(&mut self, path: &Path, relative: String, stamp: Option<FileStamp>) {
        let (trigrams, content_state, symbols, has_ascii_casefold_non_ascii) =
            read_search_data(path, &relative);
        self.insert_extracted(
            relative,
            stamp,
            trigrams,
            content_state,
            symbols,
            has_ascii_casefold_non_ascii,
        );
    }

    fn insert_extracted(
        &mut self,
        relative: String,
        stamp: Option<FileStamp>,
        trigrams: Vec<u32>,
        content_state: ContentIndexState,
        symbols: Vec<IndexedSymbol>,
        has_ascii_casefold_non_ascii: bool,
    ) {
        if let Some(existing) = self.path_to_id.get(&relative).copied() {
            self.remove_id(existing);
        }
        self.is_compacted = false;
        let id = self.next_file_id;
        self.next_file_id = id.checked_add(1).expect("search index exhausted file IDs");
        self.live_file_ids.insert(id);
        self.policy_bytes += relative.len() * 2
            + std::mem::size_of::<IndexedFile>()
            + trigrams.len() * 4
            + symbols.iter().map(symbol_bytes).sum::<usize>();
        for &trigram in &trigrams {
            let posting = self.postings.entry(trigram).or_default();
            if posting.try_push(id).is_err() {
                posting.insert(id);
            }
        }
        for (sym_index, symbol) in symbols.iter().enumerate() {
            if let Ok(sym_idx) = u32::try_from(sym_index) {
                self.symbols_by_lower_name
                    .entry(symbol.name.to_ascii_lowercase())
                    .or_default()
                    .push((id, sym_idx));
            }
        }
        let file = Some(IndexedFile {
            path: relative.clone(),
            stamp,
            content_state,
            has_ascii_casefold_non_ascii,
            symbols,
        });
        let id_index = id as usize;
        if id_index == self.files.len() {
            self.files.push(file);
        } else {
            self.files[id_index] = file;
        }
        self.increment_ancestor_counts(&relative);
        self.path_to_id.insert(relative, id);
    }

    fn update_file(
        &mut self,
        root: &Path,
        absolute: &Path,
        relative: &str,
        metadata: Option<&fs::Metadata>,
        rules: &VisibilityRules,
    ) {
        self.remove_file(relative);
        if let Some(metadata) = metadata.filter(|metadata| {
            metadata.is_file()
                && !metadata.file_type().is_symlink()
                && !rules.is_hidden(relative, false)
                && !is_path_gitignored(root, absolute, false)
        }) {
            self.add_file(
                absolute,
                relative.to_string(),
                Some(FileStamp::from_metadata(metadata)),
            );
        }
    }

    fn remove_file(&mut self, relative: &str) {
        if let Some(id) = self.path_to_id.remove(relative) {
            self.remove_id(id);
        }
    }

    fn remove_id(&mut self, id: u32) {
        let Some(file) = self.files.get_mut(id as usize).and_then(Option::take) else {
            return;
        };
        self.live_file_ids.remove(id);
        self.is_compacted = false;
        self.decrement_ancestor_counts(&file.path);
    }

    fn remap_postings(&mut self, mapping: &[u32]) {
        self.postings.retain(|_, bitmap| {
            *bitmap = bitmap
                .iter()
                .map(|id| mapping[id as usize])
                .filter(|&id| id != u32::MAX)
                .collect();
            !bitmap.is_empty()
        });
    }

    // Called with exclusive ownership or the write guard, never from the persistence reader.
    fn compact(&mut self) {
        if self.live_file_ids.len() != self.next_file_id as u64 {
            let mut old_to_new = vec![u32::MAX; self.next_file_id as usize];
            for (new, old) in self.live_file_ids.iter().enumerate() {
                old_to_new[old as usize] = new as u32;
            }
            self.files.retain(Option::is_some);
            for id in self.path_to_id.values_mut() {
                *id = old_to_new[*id as usize];
            }
            self.symbols_by_lower_name.retain(|_, entries| {
                entries.retain_mut(|(id, _)| {
                    *id = old_to_new[*id as usize];
                    *id != u32::MAX
                });
                !entries.is_empty()
            });
            self.remap_postings(&old_to_new);
            self.next_file_id = self.files.len() as u32;
            self.live_file_ids = (0..self.next_file_id).collect();
            self.recount_bytes();
        }
        self.is_compacted = true;
    }

    fn compact_if_needed(&mut self) {
        let dead = self.next_file_id as u64 - self.live_file_ids.len();
        if dead >= 64 && dead * 4 >= self.next_file_id as u64
            || self.policy_bytes > MAX_CACHED_BYTES
        {
            self.compact();
        }
    }

    fn recount_bytes(&mut self) {
        self.policy_bytes = self.files.capacity() * std::mem::size_of::<Option<IndexedFile>>()
            + self
                .files
                .iter()
                .flatten()
                .map(|f| f.path.capacity() * 2 + f.symbols.iter().map(symbol_bytes).sum::<usize>())
                .sum::<usize>()
            + self.path_to_id.capacity() * 40
            + self
                .directory_descendant_counts
                .iter()
                .map(|(name, _)| name.capacity() + 40)
                .sum::<usize>()
            + self.live_file_ids.serialized_size()
            + self.postings.capacity() * 48
            + self
                .postings
                .values()
                .map(|b| b.serialized_size() + 32)
                .sum::<usize>();
    }

    fn increment_ancestor_counts(&mut self, relative: &str) {
        for (slash_index, _) in relative.match_indices('/') {
            let ancestor = &relative[..slash_index];
            if !ancestor.is_empty() {
                if let Some(count) = self.directory_descendant_counts.get_mut(ancestor) {
                    *count += 1;
                } else {
                    self.directory_descendant_counts
                        .insert(ancestor.to_string(), 1);
                }
            }
        }
    }

    fn decrement_ancestor_counts(&mut self, relative: &str) {
        for (slash_index, _) in relative.match_indices('/') {
            let ancestor = &relative[..slash_index];
            if ancestor.is_empty() {
                continue;
            }
            if let Some(count) = self.directory_descendant_counts.get_mut(ancestor) {
                if *count <= 1 {
                    self.directory_descendant_counts.remove(ancestor);
                } else {
                    *count -= 1;
                }
            }
        }
    }

    fn has_descendant(&self, relative: &str) -> bool {
        let trimmed = relative.trim_matches('/');
        if trimmed.is_empty() {
            return !self.path_to_id.is_empty();
        }
        self.directory_descendant_counts
            .get(trimmed)
            .copied()
            .unwrap_or(0)
            > 0
    }

    pub(crate) fn all_file_ids(&self) -> Vec<u32> {
        self.files
            .iter()
            .enumerate()
            .filter_map(|(id, file)| file.as_ref().map(|_| id as u32))
            .collect()
    }

    pub(crate) fn file(&self, id: u32) -> Option<&IndexedFile> {
        if !self.live_file_ids.contains(id) {
            return None;
        }
        self.files.get(id as usize).and_then(Option::as_ref)
    }

    pub(crate) fn id_for_path(&self, path: &str) -> Option<u32> {
        self.path_to_id.get(path).copied()
    }

    /// Candidate pruning cannot prove a negative for short plain-text files
    /// (`< 3` bytes) or files that could not be read during indexing. Binary
    /// files are excluded here so project/directory replacement previews are
    /// not permanently blocked by non-text assets such as images or fonts.
    pub(crate) fn unindexed_content_ids(&self) -> impl Iterator<Item = u32> + '_ {
        self.files.iter().enumerate().filter_map(|(id, file)| {
            file.as_ref()
                .filter(|file| {
                    matches!(
                        file.content_state,
                        ContentIndexState::ShortText | ContentIndexState::UnreadableOrOversize
                    )
                })
                .map(|_| id as u32)
        })
    }

    pub(crate) fn candidate_ids(
        &self,
        query: &str,
        regular_expression: bool,
        case_sensitive: bool,
    ) -> Vec<u32> {
        let Some(anchor) = search_anchor(query, regular_expression) else {
            return self.all_file_ids();
        };
        let trigrams = unique_trigrams(&anchor);
        if trigrams.is_empty() {
            return self.all_file_ids();
        }
        let mut candidates = self.posting_candidates(&trigrams);
        if !case_sensitive {
            // Only `U+017F` (`ſ` -> `s`) and `U+212A` (`K` -> `k`) simple-case-fold
            // from non-ASCII to ASCII in Unicode. Restricting the extra candidate set
            // to those files keeps trigram pruning active for all other UTF-8 sources.
            candidates.extend(self.files.iter().enumerate().filter_map(|(id, file)| {
                file.as_ref()
                    .filter(|file| file.has_ascii_casefold_non_ascii)
                    .map(|_| id as u32)
            }));
        }
        candidates.sort_unstable();
        candidates.dedup();
        candidates
    }

    fn posting_candidates(&self, trigrams: &[u32]) -> Vec<u32> {
        let mut postings = Vec::with_capacity(trigrams.len());
        for trigram in trigrams {
            let Some(posting) = self.postings.get(trigram) else {
                return Vec::new();
            };
            postings.push(posting);
        }
        postings.sort_by_key(|posting| posting.len());
        let mut intersection = postings[0].clone();
        for posting in &postings[1..] {
            intersection &= *posting;
            if intersection.is_empty() {
                return Vec::new();
            }
        }
        intersection
            .iter()
            .filter(|id| self.live_file_ids.contains(*id))
            .collect()
    }

    pub(crate) fn symbols(&self, id: u32) -> &[IndexedSymbol] {
        self.file(id)
            .map(|file| file.symbols.as_slice())
            .unwrap_or(&[])
    }

    /// Returns `(relative_path, symbol)` entries whose name matches `name` exactly.
    pub(crate) fn exact_symbols(&self, name: &str) -> Vec<(&str, &IndexedSymbol)> {
        let lower = name.to_ascii_lowercase();
        let Some(entries) = self.symbols_by_lower_name.get(&lower) else {
            return Vec::new();
        };
        entries
            .iter()
            .filter_map(|&(file_id, sym_idx)| {
                let file = self.file(file_id)?;
                let symbol = file.symbols.get(sym_idx as usize)?;
                (symbol.name == name).then_some((file.path.as_str(), symbol))
            })
            .collect()
    }

    /// Returns up to `limit` `(relative_path, symbol)` entries matching a lowercased prefix.
    pub(crate) fn prefix_symbols(
        &self,
        prefix_lower: &str,
        limit: usize,
    ) -> Vec<(&str, &IndexedSymbol)> {
        if prefix_lower.is_empty() || limit == 0 {
            return Vec::new();
        }
        let mut results = Vec::new();
        for (key, entries) in self.symbols_by_lower_name.range(prefix_lower.to_string()..) {
            if !key.starts_with(prefix_lower) {
                break;
            }
            for &(file_id, sym_idx) in entries {
                if let Some(file) = self.file(file_id) {
                    if let Some(symbol) = file.symbols.get(sym_idx as usize) {
                        results.push((file.path.as_str(), symbol));
                        if results.len() >= limit {
                            return results;
                        }
                    }
                }
            }
        }
        results
    }

    pub(crate) fn stats(&self) -> SearchIndexStats {
        SearchIndexStats {
            file_count: self.files.iter().filter(|file| file.is_some()).count(),
            symbol_count: self
                .files
                .iter()
                .filter_map(Option::as_ref)
                .map(|file| file.symbols.len())
                .sum(),
            posting_count: self
                .postings
                .values()
                .map(|bitmap| bitmap.intersection_len(&self.live_file_ids) as usize)
                .sum(),
        }
    }

    pub(crate) fn skipped_paths(&self) -> &[String] {
        &self.skipped_paths
    }

    fn has_skipped_entry(&self, relative: &str) -> bool {
        let trimmed = relative.trim_matches('/');
        self.skipped_paths.iter().any(|skipped| {
            skipped.is_empty()
                || trimmed.is_empty()
                || skipped == trimmed
                || trimmed
                    .strip_prefix(skipped.as_str())
                    .is_some_and(|tail| tail.starts_with('/'))
                || skipped
                    .strip_prefix(trimmed)
                    .is_some_and(|tail| tail.starts_with('/'))
        })
    }
}

fn normalized_update_path(root: &Path, value: &str) -> Option<PathBuf> {
    let path = PathBuf::from(value);
    let absolute = if path.is_absolute() {
        path
    } else {
        root.join(path)
    };
    let normalized = canonicalize_with_missing_components(&absolute)?;
    normalized.starts_with(root).then_some(normalized)
}

pub(crate) fn canonicalize_with_missing_components(path: &Path) -> Option<PathBuf> {
    if let Ok(canonical) = path.canonicalize() {
        return Some(canonical);
    }
    // Deleted paths cannot be canonicalized directly. Canonicalize their
    // nearest surviving ancestor, then append the missing path components.
    let mut ancestor = path;
    let mut suffix = Vec::<OsString>::new();
    while !ancestor.exists() {
        suffix.push(ancestor.file_name()?.to_os_string());
        ancestor = ancestor.parent()?;
    }
    let mut normalized = ancestor.canonicalize().ok()?;
    for component in suffix.iter().rev() {
        normalized.push(component);
    }
    Some(normalized)
}

fn is_gitignore_config_path(relative: &str) -> bool {
    relative == ".gitignore" || relative.ends_with("/.gitignore") || relative == ".git/info/exclude"
}

fn ignore_file_stamp(path: &Path) -> Option<FileStamp> {
    let meta = fs::symlink_metadata(path).ok()?;
    meta.is_file().then(|| FileStamp::from_metadata(&meta))
}

fn hash_ignore_file_stamp(hasher: &mut Sha256, label: &str, stamp: FileStamp) {
    hasher.update((label.len() as u64).to_le_bytes());
    hasher.update(label.as_bytes());
    hasher.update(stamp.size.to_le_bytes());
    hasher.update(stamp.mtime_secs.to_le_bytes());
    hasher.update(stamp.mtime_nanos.to_le_bytes());
    hasher.update(stamp.inode.to_le_bytes());
    hasher.update(stamp.mode.to_le_bytes());
    hasher.update(stamp.ctime_secs.to_le_bytes());
    hasher.update(stamp.ctime_nanos.to_le_bytes());
}

fn resolve_git_common_dir_at(dir: &Path) -> Option<PathBuf> {
    let dot_git = dir.join(".git");
    let meta = fs::symlink_metadata(&dot_git).ok()?;
    let git_dir = if meta.is_dir() {
        dot_git
    } else if meta.file_type().is_file() {
        let content = fs::read_to_string(&dot_git).ok()?;
        let line = content.lines().next()?.trim();
        let raw = line.strip_prefix("gitdir:")?.trim();
        let candidate = PathBuf::from(raw);
        if candidate.is_absolute() {
            candidate
        } else {
            dir.join(candidate)
        }
    } else {
        return None;
    };

    let commondir_file = git_dir.join("commondir");
    if let Ok(common_rel) = fs::read_to_string(&commondir_file) {
        let trimmed = common_rel.trim();
        if !trimmed.is_empty() {
            let candidate = PathBuf::from(trimmed);
            return Some(if candidate.is_absolute() {
                candidate
            } else {
                git_dir.join(candidate)
            });
        }
    }
    Some(git_dir)
}

/// Walks upward from `root` to find the nearest enclosing Git checkout root
/// and its common `.git` directory so nested workspace roots inherit parent
/// `.gitignore` and `.git/info/exclude` rules.
fn resolve_enclosing_git_repo(root: &Path) -> Option<(PathBuf, PathBuf)> {
    for ancestor in root.ancestors() {
        if let Some(common_dir) = resolve_git_common_dir_at(ancestor) {
            return Some((ancestor.to_path_buf(), common_dir));
        }
    }
    None
}

fn build_nonempty_gitignore(base_dir: &Path, ignore_file: &Path) -> Option<Gitignore> {
    let mut builder = GitignoreBuilder::new(base_dir);
    let _ = builder.add(ignore_file);
    let matcher = builder.build().ok()?;
    (!matcher.is_empty()).then_some(matcher)
}

fn init_git_repo_excludes(
    root: &Path,
    ignore_stack: &mut Vec<Gitignore>,
    gitignore_hasher: &mut Sha256,
) -> bool {
    let Some((repo_root, common_dir)) = resolve_enclosing_git_repo(root) else {
        gitignore_hasher.update([0u8]);
        return false;
    };
    gitignore_hasher.update([1u8]);
    let exclude_path = common_dir.join("info").join("exclude");
    if let Ok(meta) = fs::symlink_metadata(&exclude_path) {
        if meta.file_type().is_file() {
            hash_ignore_file_stamp(
                gitignore_hasher,
                ".git/info/exclude",
                FileStamp::from_metadata(&meta),
            );
            if let Some(matcher) = build_nonempty_gitignore(&repo_root, &exclude_path) {
                ignore_stack.push(matcher);
            }
        }
    }

    // Load ancestor `.gitignore` files from `repo_root` down to `root.parent()`
    // (exclusive of `root`, which `collect_files` and `is_path_gitignored` load).
    if repo_root != root {
        if let Ok(rel_to_repo) = root.strip_prefix(&repo_root) {
            let mut ancestor_dir = repo_root.clone();
            let parts: Vec<OsString> = rel_to_repo
                .components()
                .filter_map(|component| match component {
                    std::path::Component::Normal(part) => Some(part.to_os_string()),
                    _ => None,
                })
                .collect();
            for part in parts {
                let gitignore_path = ancestor_dir.join(".gitignore");
                if let Ok(meta) = fs::symlink_metadata(&gitignore_path) {
                    if meta.file_type().is_file() {
                        let label =
                            format!("ancestor:{}", relative_path(&gitignore_path, &repo_root));
                        hash_ignore_file_stamp(
                            gitignore_hasher,
                            &label,
                            FileStamp::from_metadata(&meta),
                        );
                        if let Some(matcher) =
                            build_nonempty_gitignore(&ancestor_dir, &gitignore_path)
                        {
                            ignore_stack.push(matcher);
                        }
                    }
                }
                ancestor_dir.push(part);
            }
        }
    }
    true
}

fn is_gitignored(ignore_stack: &[Gitignore], path: &Path, is_dir: bool) -> bool {
    for matcher in ignore_stack.iter().rev() {
        match matcher.matched(path, is_dir) {
            ignore::Match::Ignore(_) => return true,
            ignore::Match::Whitelist(_) => return false,
            ignore::Match::None => continue,
        }
    }
    false
}

/// Evaluates `.git/info/exclude` and ancestor `.gitignore` rules along the path
/// from `root` to `absolute`, mirroring `collect_files` top-down pruning.
fn is_path_gitignored(root: &Path, absolute: &Path, is_dir: bool) -> bool {
    let Ok(relative) = absolute.strip_prefix(root) else {
        return false;
    };
    let mut ignore_stack = Vec::new();
    let mut dummy_hasher = Sha256::new();
    if !init_git_repo_excludes(root, &mut ignore_stack, &mut dummy_hasher) {
        return false;
    }
    let components: Vec<OsString> = relative
        .components()
        .filter_map(|component| match component {
            std::path::Component::Normal(part) => Some(part.to_os_string()),
            _ => None,
        })
        .collect();
    if components.is_empty() {
        return false;
    }
    let mut current_dir = root.to_path_buf();
    for (idx, component) in components.iter().enumerate() {
        let gitignore_path = current_dir.join(".gitignore");
        if let Ok(meta) = fs::symlink_metadata(&gitignore_path) {
            if meta.file_type().is_file() {
                if let Some(matcher) = build_nonempty_gitignore(&current_dir, &gitignore_path) {
                    ignore_stack.push(matcher);
                }
            }
        }
        let candidate = current_dir.join(component);
        let candidate_is_dir = idx + 1 < components.len() || is_dir;
        if is_gitignored(&ignore_stack, &candidate, candidate_is_dir) {
            return true;
        }
        current_dir = candidate;
    }
    false
}

#[allow(clippy::too_many_arguments)]
fn collect_files(
    root: &Path,
    path: &Path,
    rules: &VisibilityRules,
    in_git_repo: bool,
    need_stamps: bool,
    ignore_stack: &mut Vec<Gitignore>,
    gitignore_hasher: &mut Sha256,
    files: &mut Vec<(PathBuf, Option<FileStamp>)>,
    skipped_paths: &mut Vec<String>,
) -> Result<(), CoreError> {
    crate::protocol::cancellation::check()?;
    let read_dir = match fs::read_dir(path) {
        Ok(entries) => entries,
        Err(error) if path == root => return Err(CoreError::from(error)),
        Err(_) => {
            // Skip unreadable or vanished subdirectories so workspace indexing
            // succeeds, while recording the skipped path so scoped replacement
            // previews mark the scope incomplete instead of silently applying.
            skipped_paths.push(relative_path(path, root));
            return Ok(());
        }
    };

    // Inspect directory entries via `entry.file_type()` first so APFS/POSIX
    // `d_type` avoids per-entry `lstat` syscalls on directories, symlinks,
    // hidden paths, and ignored subtrees. Only stat `.gitignore` when the
    // directory actually contains one.
    let mut gitignore_entry_path: Option<PathBuf> = None;
    let mut raw_children: Vec<(PathBuf, bool, String)> = Vec::new();
    for entry_result in read_dir {
        crate::protocol::cancellation::check()?;
        let Ok(entry) = entry_result else {
            skipped_paths.push(relative_path(path, root));
            continue;
        };
        let child_path = entry.path();
        let Ok(file_type) = entry.file_type() else {
            skipped_paths.push(relative_path(&child_path, root));
            continue;
        };
        if in_git_repo && file_type.is_file() && entry.file_name() == ".gitignore" {
            gitignore_entry_path = Some(child_path.clone());
        }
        if file_type.is_symlink() {
            continue;
        }
        let is_dir = file_type.is_dir();
        let relative = relative_path(&child_path, root);
        if rules.is_hidden(&relative, is_dir) {
            continue;
        }
        let lower_name = child_path
            .file_name()
            .and_then(|value| value.to_str())
            .unwrap_or_default()
            .to_lowercase();
        raw_children.push((child_path, is_dir, lower_name));
    }

    let mut pushed_gitignore = false;
    if let Some(gitignore_path) = gitignore_entry_path {
        if let Some(stamp) = ignore_file_stamp(&gitignore_path) {
            let rel = relative_path(&gitignore_path, root);
            hash_ignore_file_stamp(gitignore_hasher, &rel, stamp);
            if let Some(matcher) = build_nonempty_gitignore(path, &gitignore_path) {
                ignore_stack.push(matcher);
                pushed_gitignore = true;
            }
        }
    }

    if in_git_repo && !ignore_stack.is_empty() {
        raw_children
            .retain(|(child_path, is_dir, _)| !is_gitignored(ignore_stack, child_path, *is_dir));
    }

    raw_children.sort_by(|left, right| right.1.cmp(&left.1).then_with(|| left.2.cmp(&right.2)));

    for (child, is_directory, _) in raw_children {
        if is_directory {
            let result = collect_files(
                root,
                &child,
                rules,
                in_git_repo,
                need_stamps,
                ignore_stack,
                gitignore_hasher,
                files,
                skipped_paths,
            );
            if let Err(err) = result {
                if pushed_gitignore {
                    ignore_stack.pop();
                }
                return Err(err);
            }
        } else if need_stamps {
            let Ok(metadata) = fs::symlink_metadata(&child) else {
                skipped_paths.push(relative_path(&child, root));
                continue;
            };
            if metadata.file_type().is_symlink() || metadata.is_dir() {
                continue;
            }
            files.push((child, Some(FileStamp::from_metadata(&metadata))));
        } else {
            files.push((child, None));
        }
    }
    if pushed_gitignore {
        ignore_stack.pop();
    }
    Ok(())
}

fn symbol_bytes(symbol: &IndexedSymbol) -> usize {
    std::mem::size_of::<IndexedSymbol>()
        + symbol.name.capacity() * 2
        + symbol.signature.capacity()
        + 80
}

fn read_search_data(
    path: &Path,
    relative: &str,
) -> (Vec<u32>, ContentIndexState, Vec<IndexedSymbol>, bool) {
    let text = match read_indexed_file_content(path) {
        FileContentOutcome::Text(text) => text,
        FileContentOutcome::Binary => {
            return (Vec::new(), ContentIndexState::Binary, Vec::new(), false);
        }
        FileContentOutcome::UnreadableOrOversize => {
            return (
                Vec::new(),
                ContentIndexState::UnreadableOrOversize,
                Vec::new(),
                false,
            );
        }
    };
    let trigrams = unique_trigrams(&text);
    let content_state = if trigrams.is_empty() {
        ContentIndexState::ShortText
    } else {
        ContentIndexState::Indexed
    };
    let symbols = extract_symbols(relative, &text)
        .into_iter()
        .map(|symbol| IndexedSymbol {
            name: symbol.name,
            kind: if symbol.kind == "type" {
                IndexedSymbolKind::Type
            } else {
                IndexedSymbolKind::Symbol
            },
            line: symbol.line,
            utf16_column: symbol.utf16_column,
            signature: symbol.signature,
        })
        .collect();
    let has_ascii_casefold_non_ascii = text
        .chars()
        .any(|character| matches!(character, '\u{017F}' | '\u{212A}'));
    (
        trigrams,
        content_state,
        symbols,
        has_ascii_casefold_non_ascii,
    )
}

fn unique_trigrams(value: &str) -> Vec<u32> {
    let normalized = value.to_lowercase();
    let bytes = normalized.as_bytes();
    let mut unique = FxHashSet::default();
    unique.reserve(bytes.len().min(4096));
    for window in bytes.windows(3) {
        unique.insert(encode_trigram(window));
    }
    let mut result = unique.into_iter().collect::<Vec<_>>();
    result.sort_unstable();
    result
}

fn encode_trigram(window: &[u8]) -> u32 {
    (u32::from(window[0]) << 16) | (u32::from(window[1]) << 8) | u32::from(window[2])
}

fn search_anchor(query: &str, regular_expression: bool) -> Option<String> {
    if regular_expression {
        return None;
    }
    let anchor = query.to_string();
    if anchor.is_ascii() && anchor.len() >= 3 {
        Some(anchor)
    } else {
        None
    }
}

pub(crate) fn make_symbol_match(indexed: &IndexedSymbol, path: String) -> SearchMatch {
    SearchMatch {
        kind: indexed.kind.as_wire_str().to_owned(),
        path,
        line: Some(indexed.line),
        preview: indexed.signature.clone(),
        symbol_name: Some(indexed.name.clone()),
    }
}

#[cfg(test)]
mod cache_eviction_tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    static NEXT_TEST_WORKSPACE_ID: AtomicU64 = AtomicU64::new(1);

    struct TempWorkspaceGuard {
        entries: Vec<(PathBuf, PathBuf)>,
    }

    impl TempWorkspaceGuard {
        fn new() -> Self {
            Self {
                entries: Vec::new(),
            }
        }

        fn create_workspace(&mut self, label: &str) -> (PathBuf, PathBuf) {
            let seq = NEXT_TEST_WORKSPACE_ID.fetch_add(1, Ordering::Relaxed);
            let dir = std::env::temp_dir().join(format!(
                "macidea-search-index-{}-{}-{}",
                label,
                std::process::id(),
                seq
            ));
            let _ = fs::remove_dir_all(&dir);
            fs::create_dir_all(&dir).expect("create temp workspace");
            fs::write(dir.join("main.go"), "package main\nfunc hello() {}\n")
                .expect("write sample source");
            let canonical = dir.canonicalize().unwrap_or_else(|_| dir.clone());
            self.entries.push((dir.clone(), canonical.clone()));
            (dir, canonical)
        }
    }

    impl Drop for TempWorkspaceGuard {
        fn drop(&mut self) {
            for (dir, _) in &self.entries {
                let _ = fs::remove_dir_all(dir);
            }
        }
    }

    #[test]
    fn index_cache_evicts_lru_entries_beyond_capacity_and_invalidates_root() {
        let rules = VisibilityRules {
            hidden_directories: Vec::new(),
            hidden_file_patterns: Vec::new(),
        };
        // Use an isolated cache instance so parallel Rust tests touching INDEX_CACHE
        // cannot evict or observe entries from this test.
        let store = Mutex::new(SearchIndexCache::new());
        let mut guard = TempWorkspaceGuard::new();
        assert_eq!(store.lock().unwrap().byte_limit, 256 * 1024 * 1024);
        let mut oldest = Weak::new();
        for idx in 0..6 {
            let (_, canonical) = guard.create_workspace(&format!("lru-{}", idx));
            let query = get_or_build_in(&store, &canonical, &rules).expect("build search index");
            if idx == 0 {
                oldest = Arc::downgrade(&query);
                store.lock().unwrap().byte_limit = query.read().unwrap().policy_bytes * 2;
            }
        }

        assert_eq!(oldest.strong_count(), 0);
        let cache = store.lock().unwrap();
        assert!(cache.cached_bytes() <= cache.byte_limit);
        drop(cache);
        assert!(
            get_cached_in(&store, &guard.entries[0].1).is_none(),
            "oldest workspace index should be evicted by LRU cap"
        );
        // The most recent workspace must remain cached until invalidated.
        let latest = guard.entries.last().expect("at least one temp workspace");
        assert!(get_cached_in(&store, &latest.1).is_some());

        // Invalidate using the uncanonicalized path too; symlink normalization must still match.
        invalidate_root_in(&store, &latest.0);
        assert!(
            get_cached_in(&store, &latest.1).is_none(),
            "invalidate_root must evict the workspace even when given a non-canonical path"
        );
    }

    #[test]
    fn c_family_index_preserves_declarations_and_full_signatures_across_reload() {
        use IndexedSymbolKind::{Symbol, Type};

        let mut temp = TempWorkspaceGuard::new();
        let (_, root) = temp.create_workspace("c-family");
        let (_, cache_dir) = temp.create_workspace("c-family-cache");
        let long = format!(
            "static const char *lookup(const char *{}) {{",
            "key".repeat(200)
        );
        let declarations = [
            ("source.c", long.as_str(), "lookup", Symbol),
            (
                "header.h",
                "typedef unsigned long Counter;",
                "Counter",
                Type,
            ),
            ("worker.cc", "void Worker::run() const {}", "run", Symbol),
            (
                "engine.cpp",
                "class Engine final : public Base {",
                "Engine",
                Type,
            ),
            ("value.cxx", "struct Value { int n; };", "Value", Type),
            ("mode.hpp", "enum class Mode { Ready };", "Mode", Type),
            (
                "api.hh",
                "int read_value(const Value &v);",
                "read_value",
                Symbol,
            ),
            ("view.m", "@interface View : NSObject", "View", Type),
            ("view.mm", "- (void)display:(int)size {", "display", Symbol),
        ];
        for (file, line, _, _) in declarations {
            assert_eq!(
                crate::project::language_group_for_path(file),
                Some("c_family")
            );
            fs::write(root.join(file), format!("// documentation\n    {line}\n")).unwrap();
        }
        let rules = VisibilityRules {
            hidden_directories: vec![],
            hidden_file_patterns: vec![],
        };
        for warm in [false, true] {
            let (index, reused) =
                WorkspaceSearchIndex::build_with_cache_dir(&root, &rules, Some(&cache_dir))
                    .unwrap();
            assert_eq!(reused, if warm { index.stats().file_count } else { 0 });
            for (file, line, name, kind) in declarations {
                let matches = index.exact_symbols(name);
                assert_eq!(matches.len(), 1, "{file}: {name}");
                let (path, symbol) = matches[0];
                assert_eq!(path, file);
                assert_eq!(symbol.kind, kind);
                assert_eq!(symbol.line, 2);
                assert_eq!(symbol.utf16_column, 4 + line.find(name).unwrap());
                assert_eq!(symbol.signature, line);
            }
        }
    }

    #[test]
    fn c_family_ignores_comments_calls_and_control_flow() {
        let source = r#"/* class Disabled {
int commented();
}; */
// struct Hidden {};
using namespace std;
/* 📦 */ struct Record;
using Handle = Record *;
typedef struct { int id; } Item;
typedef struct {
    double x;
} Point;
struct Record *create(void) {
    if (available()) {
        return allocate();
    }
    const char *label = "void fake()";
    log_error();
    return nullptr;
}"#;
        let symbols = extract_symbols("records.CPP", source);
        let names: Vec<_> = symbols
            .iter()
            .map(|symbol| (symbol.name.as_str(), symbol.kind.as_str()))
            .collect();
        assert_eq!(
            names,
            [
                ("Record", "type"),
                ("Handle", "type"),
                ("Item", "type"),
                ("Point", "type"),
                ("create", "symbol")
            ]
        );
        assert_eq!(
            symbols[0].utf16_column,
            "/* 📦 */ struct ".encode_utf16().count()
        );
    }

    #[test]
    fn c_family_indexes_tagged_aliases_and_cpp_special_members_without_calls() {
        let source = r#"typedef struct Tag {
    int value;
} PublicName;
typedef struct Compact { int n; } CompactAlias;
struct Other { int n; } instance;
class Worker {
public:
    Worker();
    ~Worker();
};
Worker::Worker() {}
Worker::~Worker() {}
void use() {
    Worker::start();
    Worker();
    if constexpr (ready) {}
}"#;
        let symbols = extract_symbols("worker.cpp", source);
        let entries: Vec<_> = symbols
            .iter()
            .map(|s| (s.name.as_str(), s.kind.as_str(), s.line))
            .collect();
        assert_eq!(
            entries,
            [
                ("Tag", "type", 1),
                ("PublicName", "type", 3),
                ("Compact", "type", 4),
                ("CompactAlias", "type", 4),
                ("Other", "type", 5),
                ("Worker", "type", 6),
                ("Worker", "symbol", 8),
                ("~Worker", "symbol", 9),
                ("Worker", "symbol", 11),
                ("~Worker", "symbol", 12),
                ("use", "symbol", 13),
            ]
        );
        let lines: Vec<_> = source.lines().collect();
        for symbol in symbols {
            let line = lines[symbol.line - 1];
            assert_eq!(symbol.signature, line.trim());
            let start = line.find("::").map_or(0, |pos| pos + 2);
            assert_eq!(
                symbol.utf16_column,
                start + line[start..].find(&symbol.name).unwrap()
            );
        }
    }

    #[test]
    fn tombstones_filter_both_tables_and_compaction_preserves_signatures() {
        let mut temp = TempWorkspaceGuard::new();
        let (_, root) = temp.create_workspace("dense");
        let rules = VisibilityRules {
            hidden_directories: vec![],
            hidden_file_patterns: vec![],
        };
        let mut index = WorkspaceSearchIndex::build(&root, &rules).unwrap();
        let old = index.id_for_path("main.go").unwrap();
        let path = root.join("main.go");
        let signature = format!("func longSignature({} int) {{}}", "argument".repeat(100));
        fs::write(
            &path,
            format!("package main\ntype Value struct {{}}\n{signature}"),
        )
        .unwrap();
        index.add_file(&path, "main.go".into(), None);
        assert!(!index.live_file_ids.contains(old));
        assert!(index.exact_symbols("hello").is_empty());
        assert!(index.prefix_symbols("hel", 2).is_empty());
        assert!(index.candidate_ids("hello", false, true).is_empty());
        index.compact();
        assert_eq!(index.id_for_path("main.go"), Some(0));
        assert_eq!(index.candidate_ids("longSignature", false, true), vec![0]);
        assert_eq!(
            index.exact_symbols("longSignature")[0].1.signature,
            signature
        );
        for (name, kind) in [("Value", "type"), ("longSignature", "symbol")] {
            assert_eq!(
                make_symbol_match(index.exact_symbols(name)[0].1, "main.go".into()).kind,
                kind
            );
        }
        fs::write(&path, "// first\nfunc sample() {}").unwrap();
        assert_eq!(
            crate::project::disk_documentation(&path, 2).as_deref(),
            Some("first")
        );
        fs::write(&path, "// changed on disk\nfunc sample() {}").unwrap();
        assert_eq!(
            crate::project::disk_documentation(&path, 2).as_deref(),
            Some("changed on disk")
        );
        let overlay = extract_symbols("main.go", "// buffer\nfunc sample() {}");
        assert_eq!(overlay[0].doc_comment.as_deref(), Some("buffer"));
    }

    #[test]
    fn pinned_and_focused_slots_survive_pressure_until_release() {
        let store = Mutex::new(SearchIndexCache::new());
        let mut temp = TempWorkspaceGuard::new();
        let (_, root) = temp.create_workspace("pin");
        let rules = VisibilityRules {
            hidden_directories: vec![],
            hidden_file_patterns: vec![],
        };
        let query = get_or_build_in(&store, &root, &rules).unwrap();
        let weak = Arc::downgrade(&query);
        let mut cache = store.lock().unwrap();
        cache.byte_limit = 1;
        assert!(!cache.trim(true));
        cache.focused = Some(root);
        drop(cache);
        drop(query);
        let mut cache = store.lock().unwrap();
        assert!(!cache.trim(true));
        cache.focused = None;
        assert!(cache.trim(false));
        assert_eq!(weak.strong_count(), 0);
        assert_eq!(cache.cached_bytes(), 0);
    }

    #[test]
    fn has_descendant_tracks_directory_counts_across_insert_overwrite_and_remove() {
        let mut index = WorkspaceSearchIndex {
            gitignore_fingerprint: [0; 32],
            files: Vec::new(),
            live_file_ids: RoaringBitmap::new(),
            next_file_id: 0,
            is_compacted: false,
            policy_bytes: 0,
            path_to_id: FxHashMap::default(),
            directory_descendant_counts: FxHashMap::default(),
            postings: FxHashMap::default(),
            symbols_by_lower_name: BTreeMap::new(),
            skipped_paths: Vec::new(),
        };
        assert!(!index.has_descendant(""));
        assert!(!index.has_descendant("src"));

        index.insert_extracted(
            "src/app/main.rs".into(),
            None,
            Vec::new(),
            ContentIndexState::ShortText,
            Vec::new(),
            false,
        );
        index.insert_extracted(
            "src/app/lib.rs".into(),
            None,
            Vec::new(),
            ContentIndexState::ShortText,
            Vec::new(),
            false,
        );
        index.insert_extracted(
            "src/app.rs".into(),
            None,
            Vec::new(),
            ContentIndexState::ShortText,
            Vec::new(),
            false,
        );
        // Overwriting an existing path must keep ancestor descendant counts balanced.
        index.insert_extracted(
            "src/app/main.rs".into(),
            None,
            Vec::new(),
            ContentIndexState::ShortText,
            Vec::new(),
            false,
        );

        assert!(index.has_descendant(""));
        assert!(index.has_descendant("src"));
        assert!(index.has_descendant("src/app"));
        assert!(!index.has_descendant("src/app.rs"));
        assert!(!index.has_descendant("src/other"));

        index.remove_file("src/app/main.rs");
        assert!(index.has_descendant("src/app"));
        assert!(index.has_descendant("src"));

        index.remove_file("src/app/lib.rs");
        assert!(!index.has_descendant("src/app"));
        assert!(index.has_descendant("src"));

        index.remove_file("src/app.rs");
        assert!(!index.has_descendant("src"));
        assert!(!index.has_descendant(""));
        assert!(index.directory_descendant_counts.is_empty());
    }

    #[cfg(unix)]
    #[test]
    fn collect_files_skips_unreadable_subdirectory_and_indexes_siblings() {
        use std::os::unix::fs::PermissionsExt;

        // Running as root ignores 0o000 permissions on Unix; skip the chmod probe cleanly.
        if unsafe { libc::geteuid() } == 0 {
            return;
        }

        struct RestoreModeGuard(PathBuf);
        impl Drop for RestoreModeGuard {
            fn drop(&mut self) {
                let _ = fs::set_permissions(&self.0, fs::Permissions::from_mode(0o700));
            }
        }

        let mut guard = TempWorkspaceGuard::new();
        let (_, canonical) = guard.create_workspace("unreadable-subdir");
        let readable_dir = canonical.join("readable");
        let locked_dir = canonical.join("locked");
        fs::create_dir_all(&readable_dir).expect("create readable dir");
        fs::create_dir_all(&locked_dir).expect("create locked dir");
        fs::write(readable_dir.join("ok.rs"), "pub fn reachable_symbol() {}\n")
            .expect("write readable source");
        fs::write(locked_dir.join("hidden.rs"), "pub fn secret_symbol() {}\n")
            .expect("write locked source");

        fs::set_permissions(&locked_dir, fs::Permissions::from_mode(0o000))
            .expect("lock subdirectory");
        let _restore = RestoreModeGuard(locked_dir);

        let rules = VisibilityRules {
            hidden_directories: Vec::new(),
            hidden_file_patterns: Vec::new(),
        };
        let index = WorkspaceSearchIndex::build(&canonical, &rules)
            .expect("unreadable subdirectory should be skipped instead of aborting build");

        assert_eq!(index.skipped_paths(), &["locked".to_string()]);
        assert!(index.has_skipped_entry("locked"));
        assert!(index.has_skipped_entry("locked/hidden.rs"));
        assert!(!index.has_skipped_entry("readable/ok.rs"));
        assert!(index.id_for_path("main.go").is_some());
        assert!(index.id_for_path("readable/ok.rs").is_some());
        assert!(index.id_for_path("locked/hidden.rs").is_none());
    }

    #[test]
    fn batched_parallel_extraction_preserves_deterministic_order_across_chunks() {
        let mut guard = TempWorkspaceGuard::new();
        let (_, canonical) = guard.create_workspace("batched-parallel");
        let test_batch_size = 256usize;
        let extra_files = test_batch_size + 25;
        for idx in 0..extra_files {
            let path = canonical.join(format!("pkg/file_{idx:04}.rs"));
            fs::create_dir_all(path.parent().expect("pkg dir")).expect("create pkg dir");
            fs::write(path, format!("pub fn fn_{idx:04}() {{}}\n")).expect("write batch file");
        }

        let rules = VisibilityRules {
            hidden_directories: Vec::new(),
            hidden_file_patterns: Vec::new(),
        };
        let (index, _, _) = WorkspaceSearchIndex::build_with_cache_dir_internal(
            &canonical,
            &rules,
            None,
            true,
            test_batch_size,
        )
        .expect("build batched index");

        assert_eq!(index.stats().file_count, extra_files + 1);
        assert!(index.has_descendant("pkg"));
        assert_eq!(
            index.directory_descendant_counts.get("pkg").copied(),
            Some(extra_files)
        );
        // Verify deterministic ordering: directory children (`pkg/*`) precede root files (`main.go`),
        // and files within `pkg/` are assigned consecutive IDs in sorted order.
        let first_id = index.id_for_path("pkg/file_0000.rs").expect("first file");
        let last_id = index
            .id_for_path(&format!("pkg/file_{:04}.rs", extra_files - 1))
            .expect("last file");
        assert_eq!(first_id, 0);
        assert_eq!(last_id as usize, extra_files - 1);
        assert_eq!(index.exact_symbols("fn_0260").len(), 1);
    }

    #[test]
    fn gitignore_and_git_exclude_filter_indexed_files_with_whitelist_override() {
        let mut guard = TempWorkspaceGuard::new();
        let (_, canonical) = guard.create_workspace("gitignore");
        // Mark as git repo with `.git/info/exclude` + root `.gitignore` + nested `.gitignore`.
        fs::create_dir_all(canonical.join(".git/info")).expect("create .git/info");
        fs::write(canonical.join(".git/info/exclude"), "excluded.tmp\n").expect("write exclude");
        fs::write(
            canonical.join(".gitignore"),
            "*.log\n!keep.log\ngenerated/\n",
        )
        .expect("write root gitignore");
        fs::create_dir_all(canonical.join("generated")).expect("create generated dir");
        fs::write(canonical.join("generated/big.go"), "package gen\n").expect("write generated");
        fs::write(canonical.join("debug.log"), "ignored log\n").expect("write ignored log");
        fs::write(canonical.join("keep.log"), "whitelisted log\n").expect("write keep log");
        fs::write(canonical.join("excluded.tmp"), "local exclude\n").expect("write exclude file");

        fs::create_dir_all(canonical.join("sub")).expect("create sub dir");
        fs::write(canonical.join("sub/.gitignore"), "secret.txt\n")
            .expect("write nested gitignore");
        fs::write(canonical.join("sub/secret.txt"), "hidden secret\n").expect("write secret");
        fs::write(
            canonical.join("sub/visible.go"),
            "package sub\nfunc Visible() {}\n",
        )
        .expect("write visible");

        let rules = VisibilityRules {
            hidden_directories: vec![".git".to_string()],
            hidden_file_patterns: Vec::new(),
        };
        let (index, _) =
            WorkspaceSearchIndex::build_with_cache_dir(&canonical, &rules, None).expect("build");

        assert!(index.id_for_path("main.go").is_some());
        assert!(index.id_for_path("keep.log").is_some());
        assert!(index.id_for_path("sub/visible.go").is_some());
        assert!(index.id_for_path("debug.log").is_none());
        assert!(index.id_for_path("generated/big.go").is_none());
        assert!(index.id_for_path("excluded.tmp").is_none());
        assert!(index.id_for_path("sub/secret.txt").is_none());
    }

    #[test]
    fn persistent_disk_cache_reuses_unchanged_files_and_invalidates_on_mutations_or_corruption() {
        let mut guard = TempWorkspaceGuard::new();
        let (_, canonical) = guard.create_workspace("persist-ws");
        let (_, cache_dir) = guard.create_workspace("persist-cache");
        fs::write(
            canonical.join("lib.rs"),
            "pub fn alpha_symbol() -> usize { 1 }\n",
        )
        .expect("write lib.rs");

        let rules = VisibilityRules {
            hidden_directories: Vec::new(),
            hidden_file_patterns: Vec::new(),
        };

        // 1. Cold build populates cache with 0 reused entries.
        let (cold, cold_reused) =
            WorkspaceSearchIndex::build_with_cache_dir(&canonical, &rules, Some(&cache_dir))
                .expect("cold build");
        assert_eq!(cold_reused, 0);
        assert_eq!(cold.exact_symbols("alpha_symbol").len(), 1);

        // 2. Warm rebuild reuses ALL files directly from disk snapshot without re-extracting.
        let (warm, warm_reused) =
            WorkspaceSearchIndex::build_with_cache_dir(&canonical, &rules, Some(&cache_dir))
                .expect("warm build");
        assert_eq!(warm_reused, warm.stats().file_count);
        assert_eq!(cold.postings, warm.postings);
        assert!(!warm.candidate_ids("alpha_symbol", false, true).is_empty());
        assert_eq!(warm.exact_symbols("alpha_symbol").len(), 1);

        // 3. Modifying one file invalidates only that file while still reusing untouched files.
        fs::write(
            canonical.join("lib.rs"),
            "pub fn beta_symbol_renamed() -> usize { 42 }\n",
        )
        .expect("modify lib.rs");
        let (updated, updated_reused) =
            WorkspaceSearchIndex::build_with_cache_dir(&canonical, &rules, Some(&cache_dir))
                .expect("updated build");
        assert_eq!(updated_reused, updated.stats().file_count - 1);
        assert_eq!(updated.exact_symbols("alpha_symbol").len(), 0);
        assert_eq!(updated.exact_symbols("beta_symbol_renamed").len(), 1);

        // 4. Corrupting the cache file falls back cleanly to live extraction.
        let rules_fp = index_persistence::fingerprint_rules(&rules);
        let cache_file = index_persistence::snapshot_path_in(&cache_dir, &canonical, &rules_fp);
        use std::io::{Read, Write};
        let mut legacy = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
        legacy.write_all(b"MACIDX02").unwrap();
        fs::write(&cache_file, legacy.finish().unwrap()).unwrap();
        let (_, legacy_reused) =
            WorkspaceSearchIndex::build_with_cache_dir(&canonical, &rules, Some(&cache_dir))
                .unwrap();
        assert_eq!(legacy_reused, 0);
        let mut magic = [0; 8];
        flate2::read::GzDecoder::new(fs::File::open(&cache_file).unwrap())
            .read_exact(&mut magic)
            .unwrap();
        assert_eq!(&magic, b"MACIDX03");
        fs::write(&cache_file, b"corrupted garbage bytes").expect("corrupt cache");
        let (recovered, recovered_reused) =
            WorkspaceSearchIndex::build_with_cache_dir(&canonical, &rules, Some(&cache_dir))
                .expect("recovered build");
        assert_eq!(recovered_reused, 0);
        assert_eq!(recovered.exact_symbols("beta_symbol_renamed").len(), 1);
    }

    #[test]
    fn unchanged_snapshot_keeps_live_index_but_external_rewrite_invalidates_it() {
        let mut guard = TempWorkspaceGuard::new();
        let (_, root) = guard.create_workspace("snapshot-reuse");
        let rules = VisibilityRules::new(vec![], vec![]);
        let initial = get_or_build(&root, &rules).unwrap();
        let refresh = || {
            crate::project::files::snapshot(crate::project::WorkspaceSnapshotRequest {
                root: root.to_string_lossy().into_owned(),
                hidden_directory_names: vec![],
                hidden_file_patterns: vec![],
            })
            .unwrap()
        };
        refresh();
        assert!(Arc::ptr_eq(
            &initial,
            &get_cached(&root).expect("unchanged index")
        ));
        fs::write(
            root.join("main.go"),
            "package main\nfunc ChangedByExternalEditor() {}\n",
        )
        .unwrap();
        refresh();
        assert!(get_cached(&root).is_none());
        let updated = get_or_build(&root, &rules).unwrap();
        assert_eq!(
            updated
                .read()
                .unwrap()
                .exact_symbols("ChangedByExternalEditor")
                .len(),
            1
        );
        invalidate_root(&root);
    }

    #[test]
    fn snapshot_invalidates_cached_index_after_hidden_gitignore_edit() {
        let mut guard = TempWorkspaceGuard::new();
        let (_, root) = guard.create_workspace("hidden-gitignore");
        fs::create_dir(root.join(".git")).unwrap();
        let ignore = root.join(".gitignore");
        fs::write(&ignore, "*.log\n").unwrap();
        let patterns = vec![".*".to_string()];
        let rules = VisibilityRules::new(vec![], patterns.clone());
        let refresh = || {
            crate::project::files::snapshot(crate::project::WorkspaceSnapshotRequest {
                root: root.to_string_lossy().into_owned(),
                hidden_directory_names: vec![],
                hidden_file_patterns: patterns.clone(),
            })
            .unwrap()
        };
        let initial = get_or_build(&root, &rules).unwrap();
        assert!(initial.read().unwrap().id_for_path("main.go").is_some());
        assert_eq!(refresh().files, ["main.go"]);
        assert!(Arc::ptr_eq(&initial, &get_cached(&root).unwrap()));

        // Change the stamp by size, independent of filesystem timestamp resolution.
        fs::write(&ignore, "*.log\nmain.go\n").unwrap();
        assert_eq!(refresh().files, ["main.go"]);
        assert!(get_cached(&root).is_none());
        let rebuilt = get_or_build(&root, &rules).unwrap();
        assert!(rebuilt.read().unwrap().id_for_path("main.go").is_none());
        invalidate_root(&root);
    }

    #[test]
    fn workspace_snapshot_invalidates_stale_ram_index_and_reflects_external_changes() {
        let mut guard = TempWorkspaceGuard::new();
        let (_, canonical) = guard.create_workspace("snapshot-invalidate");
        let rules = VisibilityRules {
            hidden_directories: Vec::new(),
            hidden_file_patterns: Vec::new(),
        };
        let initial = get_or_build(&canonical, &rules).expect("warm index");
        assert!(initial.read().unwrap().id_for_path("main.go").is_some());
        assert!(get_cached(&canonical).is_some());

        // Simulate external filesystem add + delete without watcher updates.
        fs::remove_file(canonical.join("main.go")).expect("remove main.go");
        fs::write(
            canonical.join("added.go"),
            "package main\nfunc externallyAdded() {}\n",
        )
        .expect("write added.go");

        let _ = crate::project::files::snapshot(crate::project::WorkspaceSnapshotRequest {
            root: canonical.to_string_lossy().to_string(),
            hidden_directory_names: Vec::new(),
            hidden_file_patterns: Vec::new(),
        })
        .expect("workspace snapshot");
        assert!(
            get_cached(&canonical).is_none(),
            "workspace.snapshot must invalidate stale RAM search index"
        );

        let rebuilt = get_or_build(&canonical, &rules).expect("rebuilt index");
        let guard_index = rebuilt.read().unwrap();
        assert!(guard_index.id_for_path("main.go").is_none());
        assert!(guard_index.id_for_path("added.go").is_some());
        assert_eq!(guard_index.exact_symbols("externallyAdded").len(), 1);
        drop(guard_index);
        invalidate_root(&canonical);
    }

    #[test]
    fn incremental_updates_respect_gitignore_and_exclude_rules() {
        let mut guard = TempWorkspaceGuard::new();
        let (_, canonical) = guard.create_workspace("incremental-gitignore");
        fs::create_dir_all(canonical.join(".git/info")).expect("create .git/info");
        fs::write(canonical.join(".git/info/exclude"), "excluded.tmp\n").expect("write exclude");
        fs::write(
            canonical.join(".gitignore"),
            "*.log\n!keep.log\ngenerated/\n",
        )
        .expect("write root gitignore");
        fs::create_dir_all(canonical.join("generated")).expect("create generated dir");
        fs::create_dir_all(canonical.join("sub")).expect("create sub dir");
        fs::write(canonical.join("sub/.gitignore"), "secret.txt\n")
            .expect("write nested gitignore");

        let rules = VisibilityRules {
            hidden_directories: vec![".git".to_string()],
            hidden_file_patterns: Vec::new(),
        };
        let index = get_or_build(&canonical, &rules).expect("initial build");

        // Write ignored and whitelisted files after the index is already warm.
        let ignored_log = canonical.join("debug.log");
        let ignored_nested = canonical.join("sub/secret.txt");
        let ignored_dir_file = canonical.join("generated/out.go");
        let ignored_exclude = canonical.join("excluded.tmp");
        let whitelisted_log = canonical.join("keep.log");
        fs::write(&ignored_log, "debug log line\n").expect("write debug.log");
        fs::write(&ignored_nested, "secret text\n").expect("write secret.txt");
        fs::write(&ignored_dir_file, "package gen\nfunc Generated() {}\n")
            .expect("write generated/out.go");
        fs::write(&ignored_exclude, "excluded content\n").expect("write excluded.tmp");
        fs::write(&whitelisted_log, "keep log content\n").expect("write keep.log");

        // Watcher incremental update must skip all ignored files and index whitelisted files.
        let outcome = update_paths(
            &canonical,
            &rules,
            &[
                "debug.log".to_string(),
                "sub/secret.txt".to_string(),
                "generated/out.go".to_string(),
                "excluded.tmp".to_string(),
                "keep.log".to_string(),
            ],
        );
        assert_eq!(outcome, UpdateOutcome::Updated);

        {
            let guard_index = index.read().unwrap();
            assert!(guard_index.id_for_path("debug.log").is_none());
            assert!(guard_index.id_for_path("sub/secret.txt").is_none());
            assert!(guard_index.id_for_path("generated/out.go").is_none());
            assert!(guard_index.id_for_path("excluded.tmp").is_none());
            assert!(guard_index.id_for_path("keep.log").is_some());
        }

        // Direct file-write update_cached_file must also refuse to add ignored files.
        update_cached_file(&canonical, &ignored_log);
        update_cached_file(&canonical, &ignored_dir_file);
        update_cached_file(&canonical, &ignored_nested);
        update_cached_file(&canonical, &ignored_exclude);

        {
            let guard_index = index.read().unwrap();
            assert!(guard_index.id_for_path("debug.log").is_none());
            assert!(guard_index.id_for_path("sub/secret.txt").is_none());
            assert!(guard_index.id_for_path("generated/out.go").is_none());
            assert!(guard_index.id_for_path("excluded.tmp").is_none());
        }

        invalidate_root(&canonical);
    }

    #[test]
    fn nested_workspace_inherits_ancestor_gitignore_and_exclude_rules() {
        let mut guard = TempWorkspaceGuard::new();
        let (_, repo_root) = guard.create_workspace("nested-repo");
        fs::create_dir_all(repo_root.join(".git/info")).expect("create .git/info");
        fs::write(repo_root.join(".git/info/exclude"), "local.tmp\n").expect("write exclude");
        fs::write(
            repo_root.join(".gitignore"),
            "*.log\n/packages/app/anchored.txt\n",
        )
        .expect("write root gitignore");

        let app_root = repo_root.join("packages/app");
        fs::create_dir_all(&app_root).expect("create nested app workspace");
        fs::write(
            app_root.join("index.ts"),
            "export function nestedVisible() {}\n",
        )
        .expect("write index.ts");
        fs::write(app_root.join("trace.log"), "ignored by parent gitignore\n")
            .expect("write trace.log");
        fs::write(app_root.join("anchored.txt"), "anchored ignore\n").expect("write anchored.txt");
        fs::write(app_root.join("local.tmp"), "excluded by info/exclude\n")
            .expect("write local.tmp");

        let rules = VisibilityRules {
            hidden_directories: vec![".git".to_string()],
            hidden_file_patterns: Vec::new(),
        };
        let (index, _) =
            WorkspaceSearchIndex::build_with_cache_dir(&app_root, &rules, None).expect("build");
        assert!(index.id_for_path("index.ts").is_some());
        assert!(index.id_for_path("trace.log").is_none());
        assert!(index.id_for_path("anchored.txt").is_none());
        assert!(index.id_for_path("local.tmp").is_none());

        // Incremental updates inside the nested workspace must also honor ancestor ignores.
        let cached = get_or_build(&app_root, &rules).expect("warm nested index");
        fs::write(app_root.join("late.log"), "late ignored log\n").expect("write late.log");
        let outcome = update_paths(&app_root, &rules, &["late.log".to_string()]);
        assert_eq!(outcome, UpdateOutcome::Updated);
        assert!(cached.read().unwrap().id_for_path("late.log").is_none());
        invalidate_root(&app_root);
    }

    #[cfg(unix)]
    #[test]
    fn persistent_disk_cache_invalidates_entry_when_file_permissions_change() {
        use std::os::unix::fs::PermissionsExt;

        if unsafe { libc::geteuid() } == 0 {
            return;
        }

        struct RestoreFileMode(PathBuf);
        impl Drop for RestoreFileMode {
            fn drop(&mut self) {
                let _ = fs::set_permissions(&self.0, fs::Permissions::from_mode(0o644));
            }
        }

        let mut guard = TempWorkspaceGuard::new();
        let (_, canonical) = guard.create_workspace("persist-chmod-ws");
        let (_, cache_dir) = guard.create_workspace("persist-chmod-cache");
        let locked_file = canonical.join("secret.rs");
        fs::write(&locked_file, "pub fn unlocked_symbol() {}\n").expect("write secret.rs");
        fs::set_permissions(&locked_file, fs::Permissions::from_mode(0o000))
            .expect("lock secret.rs");
        let _restore = RestoreFileMode(locked_file.clone());

        let rules = VisibilityRules {
            hidden_directories: Vec::new(),
            hidden_file_patterns: Vec::new(),
        };

        let (initial, _) =
            WorkspaceSearchIndex::build_with_cache_dir(&canonical, &rules, Some(&cache_dir))
                .expect("initial build with unreadable file");
        assert_eq!(initial.exact_symbols("unlocked_symbol").len(), 0);

        // Restore read permissions without altering content, size, mtime, or inode.
        fs::set_permissions(&locked_file, fs::Permissions::from_mode(0o644))
            .expect("unlock secret.rs");

        let (after_chmod, reused) =
            WorkspaceSearchIndex::build_with_cache_dir(&canonical, &rules, Some(&cache_dir))
                .expect("rebuild after chmod");
        assert_eq!(reused, after_chmod.stats().file_count - 1);
        assert_eq!(after_chmod.exact_symbols("unlocked_symbol").len(), 1);
    }
}
