//! Stateful `Rope`-backed editor document handles for FFI ABI v2.
//!
//! Each open editor buffer (below the 20 MiB virtual-document threshold) can be
//! mirrored into a versioned `ropey::Rope` inside Rust Core so hot editor
//! operations (`line_edit`, `fold_regions`, and `diff_against_base`) execute in
//! `O(log N + delta)` without re-copying or JSON-encoding the full buffer on
//! every keystroke.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, RwLock};

use imara_diff::{Algorithm as ImaraAlgorithm, Diff as ImaraDiff, InternedInput, TokenSource};
use ropey::{Rope, RopeSlice};

use crate::editor::fold_regions::{self, EditorFoldRegionsRequest};
use crate::editor::line_edit::{self, LineEditOperation, LineEditOutcome, LineEditRequest};

/// Hard cap on simultaneously open stateful ABI v2 document handles.
pub(crate) const MAX_OPEN_DOC_HANDLES: usize = 1024;

/// Hard ceiling on a single stateful ABI v2 document handle (strictly below the
/// 20 MiB virtual-document threshold handled by `macidea_vdoc_*`).
pub(crate) const MAX_DOC_HANDLE_BYTES: usize = 20 * 1024 * 1024;

/// Hard aggregate byte ceiling across all simultaneously open ABI v2 document handles.
pub(crate) const MAX_TOTAL_DOC_HANDLE_BYTES: usize = 256 * 1024 * 1024;

/// Maximum lines per side passed into the Histogram diff window.
const MAX_DIFF_WINDOW_LINES: usize = 200_000;

/// Compact binary fold region matching `MacIdeaV2FoldRegion` (`#[repr(C)]`, 12 bytes).
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct V2FoldRegion {
    /// Zero-based starting line index.
    pub(crate) start_line: u32,
    /// Zero-based inclusive ending line index.
    pub(crate) end_line: u32,
    /// Compact language-independent region kind tag.
    pub(crate) kind: u8,
    /// Reserved per-region bitflags.
    pub(crate) flags: u8,
    /// Explicit alignment padding (always zero).
    pub(crate) reserved: u16,
}

/// Compact binary diff hunk matching `MacIdeaV2DiffHunk` (`#[repr(C)]`, 24 bytes).
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct V2DiffHunk {
    /// One-based starting line in the base document (or insertion anchor when count is zero).
    pub(crate) old_start_line: u32,
    /// Number of removed/modified lines from the base document.
    pub(crate) old_line_count: u32,
    /// One-based starting line in the target document (or deletion anchor when count is zero).
    pub(crate) new_start_line: u32,
    /// Number of added/modified lines in the target document.
    pub(crate) new_line_count: u32,
    /// Byte offset of this hunk's UTF-8 lines inside the accompanying hunk text blob.
    pub(crate) text_byte_offset: u32,
    /// Byte length of this hunk's UTF-8 lines inside the accompanying hunk text blob.
    pub(crate) text_byte_len: u32,
}

/// Structured error produced by ABI v2 document-handle operations.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct DocHandleError {
    /// Numeric `MacIdeaV2Status` error code.
    pub(crate) status: i32,
    /// Human-readable English diagnostic message.
    pub(crate) message: String,
}

impl DocHandleError {
    pub(crate) fn new(status: i32, message: impl Into<String>) -> Self {
        Self {
            status,
            message: message.into(),
        }
    }
}

/// Status codes mirrored from `rust/macidea-core/include/macidea_core_v2.h`.
pub(crate) mod status {
    pub(crate) const OK: i32 = 0;
    pub(crate) const ERR_INVALID_ARG: i32 = 1;
    pub(crate) const ERR_INVALID_UTF8: i32 = 2;
    pub(crate) const ERR_UNKNOWN_HANDLE: i32 = 3;
    pub(crate) const ERR_STALE_REVISION: i32 = 4;
    pub(crate) const ERR_OUT_OF_RANGE: i32 = 5;
    pub(crate) const ERR_LIMIT_EXCEEDED: i32 = 7;
    pub(crate) const ERR_PANIC: i32 = 255;
}

/// Mutable state stored per open ABI v2 document handle.
struct DocHandleRecord {
    rope: Rope,
    path: String,
    revision: u64,
    cached_folds: Option<(u64, Vec<V2FoldRegion>)>,
}

/// Locked state for open ABI v2 document handles and their aggregate byte usage.
struct DocHandleRegistryState {
    handles: HashMap<u64, (Arc<RwLock<DocHandleRecord>>, usize)>,
    total_bytes: usize,
}

/// Process-global thread-safe registry of open ABI v2 document handles.
///
/// Lock ordering invariant: never acquire a per-handle `RwLock` while holding
/// `state`. `apply_edits` acquires `entry.write()` first and only locks `state`
/// briefly to validate and commit updated byte accounting, keeping the lock
/// graph strictly acyclic and deadlock-free.
pub(crate) struct DocHandleRegistry {
    next_id: AtomicU64,
    max_handles: usize,
    max_doc_bytes: usize,
    max_total_bytes: usize,
    state: Mutex<DocHandleRegistryState>,
}

impl DocHandleRegistry {
    pub(crate) fn with_limits(
        max_handles: usize,
        max_doc_bytes: usize,
        max_total_bytes: usize,
    ) -> Self {
        Self {
            next_id: AtomicU64::new(1),
            max_handles,
            max_doc_bytes,
            max_total_bytes,
            state: Mutex::new(DocHandleRegistryState {
                handles: HashMap::new(),
                total_bytes: 0,
            }),
        }
    }

    fn new() -> Self {
        Self::with_limits(
            MAX_OPEN_DOC_HANDLES,
            MAX_DOC_HANDLE_BYTES,
            MAX_TOTAL_DOC_HANDLE_BYTES,
        )
    }

    fn get(&self, handle: u64) -> Result<Arc<RwLock<DocHandleRecord>>, DocHandleError> {
        let guard = self.state.lock().map_err(|_| {
            DocHandleError::new(status::ERR_PANIC, "Document handle registry lock poisoned")
        })?;
        guard
            .handles
            .get(&handle)
            .map(|(entry, _)| Arc::clone(entry))
            .ok_or_else(|| {
                DocHandleError::new(
                    status::ERR_UNKNOWN_HANDLE,
                    format!("Unknown document handle: {handle}"),
                )
            })
    }

    /// Returns the total UTF-8 bytes currently retained by open handles in this registry.
    #[cfg(test)]
    pub(crate) fn total_bytes(&self) -> usize {
        self.state.lock().map(|g| g.total_bytes).unwrap_or(0)
    }

    pub(crate) fn open_document(
        &self,
        initial_utf8: &str,
        path_utf8: &str,
    ) -> Result<(u64, u64), DocHandleError> {
        let byte_len = initial_utf8.len();
        if byte_len >= self.max_doc_bytes {
            return Err(DocHandleError::new(
                status::ERR_LIMIT_EXCEEDED,
                format!(
                    "Document byte length ({byte_len}) reaches or exceeds ABI v2 handle limit ({})",
                    self.max_doc_bytes
                ),
            ));
        }

        // Build the Rope before locking the global registry so large opens do not
        // contend with concurrent document lookups or closes.
        let rope = Rope::from_str(initial_utf8);
        let path = path_utf8.to_string();

        let mut guard = self.state.lock().map_err(|_| {
            DocHandleError::new(status::ERR_PANIC, "Document handle registry lock poisoned")
        })?;
        if guard.handles.len() >= self.max_handles {
            return Err(DocHandleError::new(
                status::ERR_LIMIT_EXCEEDED,
                format!("Open document handle limit ({}) exceeded", self.max_handles),
            ));
        }
        let next_total = guard.total_bytes.checked_add(byte_len).ok_or_else(|| {
            DocHandleError::new(
                status::ERR_LIMIT_EXCEEDED,
                "Aggregate document handle byte budget overflowed",
            )
        })?;
        if next_total > self.max_total_bytes {
            return Err(DocHandleError::new(
                status::ERR_LIMIT_EXCEEDED,
                format!(
                    "Aggregate document handle byte budget ({}) exceeded",
                    self.max_total_bytes
                ),
            ));
        }
        let handle = self.next_id.fetch_add(1, Ordering::Relaxed);
        let record = DocHandleRecord {
            rope,
            path,
            revision: 1,
            cached_folds: None,
        };
        guard
            .handles
            .insert(handle, (Arc::new(RwLock::new(record)), byte_len));
        guard.total_bytes = next_total;
        Ok((handle, 1))
    }

    pub(crate) fn close_document(&self, handle: u64) -> Result<(), DocHandleError> {
        let removed = {
            let mut guard = self.state.lock().map_err(|_| {
                DocHandleError::new(status::ERR_PANIC, "Document handle registry lock poisoned")
            })?;
            let Some((entry, tracked_bytes)) = guard.handles.remove(&handle) else {
                return Err(DocHandleError::new(
                    status::ERR_UNKNOWN_HANDLE,
                    format!("Unknown document handle: {handle}"),
                ));
            };
            guard.total_bytes = guard.total_bytes.saturating_sub(tracked_bytes);
            entry
        };
        // Drop the handle (and potentially its Rope) after releasing the registry mutex.
        drop(removed);
        Ok(())
    }

    pub(crate) fn apply_edits(
        &self,
        handle: u64,
        expected_revision: u64,
        edits: &[(u64, u64, &str)],
    ) -> Result<u64, DocHandleError> {
        let entry = self.get(handle)?;
        let mut record = entry.write().map_err(|_| {
            DocHandleError::new(status::ERR_PANIC, "Document handle write lock poisoned")
        })?;
        if record.revision != expected_revision {
            return Err(DocHandleError::new(
                status::ERR_STALE_REVISION,
                format!(
                    "Stale document revision: expected {expected_revision}, actual {}",
                    record.revision
                ),
            ));
        }
        if edits.is_empty() {
            return Ok(record.revision);
        }

        // Clone the `Rope` (O(1) structural Arc copy in ropey!) so a failing edit
        // halfway through a multi-edit batch leaves the committed handle untouched.
        let mut staged = record.rope.clone();
        for &(start_utf16, end_utf16, replacement) in edits {
            if start_utf16 > end_utf16 {
                return Err(DocHandleError::new(
                    status::ERR_OUT_OF_RANGE,
                    format!(
                        "Invalid edit range: start_utf16 ({start_utf16}) > end_utf16 ({end_utf16})"
                    ),
                ));
            }
            let start_cu = usize::try_from(start_utf16).map_err(|_| {
                DocHandleError::new(status::ERR_OUT_OF_RANGE, "start_utf16 exceeds usize")
            })?;
            let end_cu = usize::try_from(end_utf16).map_err(|_| {
                DocHandleError::new(status::ERR_OUT_OF_RANGE, "end_utf16 exceeds usize")
            })?;
            let start_char = checked_utf16_to_char(&staged, start_cu).ok_or_else(|| {
                DocHandleError::new(
                    status::ERR_OUT_OF_RANGE,
                    format!(
                        "start_utf16 ({start_utf16}) is out of range or splits a UTF-16 surrogate pair"
                    ),
                )
            })?;
            let end_char = checked_utf16_to_char(&staged, end_cu).ok_or_else(|| {
                DocHandleError::new(
                    status::ERR_OUT_OF_RANGE,
                    format!(
                        "end_utf16 ({end_utf16}) is out of range or splits a UTF-16 surrogate pair"
                    ),
                )
            })?;
            if start_char < end_char {
                staged.remove(start_char..end_char);
            }
            if !replacement.is_empty() {
                staged.insert(start_char, replacement);
            }
            if staged.len_bytes() >= self.max_doc_bytes {
                return Err(DocHandleError::new(
                    status::ERR_LIMIT_EXCEEDED,
                    format!(
                        "Edited document byte length ({}) reaches or exceeds ABI v2 handle limit ({})",
                        staged.len_bytes(),
                        self.max_doc_bytes
                    ),
                ));
            }
        }

        let new_bytes = staged.len_bytes();
        {
            let mut guard = self.state.lock().map_err(|_| {
                DocHandleError::new(status::ERR_PANIC, "Document handle registry lock poisoned")
            })?;
            let current_total = guard.total_bytes;
            let Some((_, registered_bytes)) = guard.handles.get(&handle) else {
                return Err(DocHandleError::new(
                    status::ERR_UNKNOWN_HANDLE,
                    format!("Unknown document handle: {handle}"),
                ));
            };
            let registered_bytes = *registered_bytes;
            let next_total = current_total
                .saturating_sub(registered_bytes)
                .checked_add(new_bytes)
                .ok_or_else(|| {
                    DocHandleError::new(
                        status::ERR_LIMIT_EXCEEDED,
                        "Aggregate document handle byte budget overflowed",
                    )
                })?;
            if next_total > self.max_total_bytes {
                return Err(DocHandleError::new(
                    status::ERR_LIMIT_EXCEEDED,
                    format!(
                        "Aggregate document handle byte budget ({}) exceeded",
                        self.max_total_bytes
                    ),
                ));
            }
            if let Some((_, tracked_bytes)) = guard.handles.get_mut(&handle) {
                *tracked_bytes = new_bytes;
            }
            guard.total_bytes = next_total;
        }

        record.rope = staged;
        record.revision = record.revision.wrapping_add(1);
        record.cached_folds = None;
        Ok(record.revision)
    }
}

fn registry() -> &'static DocHandleRegistry {
    static REGISTRY: OnceLock<DocHandleRegistry> = OnceLock::new();
    REGISTRY.get_or_init(DocHandleRegistry::new)
}

/// Maps a numeric ABI v2 `operation_kind` onto `LineEditOperation`.
pub(crate) fn decode_line_edit_operation(operation_kind: u32) -> Option<LineEditOperation> {
    match operation_kind {
        0 => Some(LineEditOperation::ToggleLineComment),
        1 => Some(LineEditOperation::DuplicateLine),
        2 => Some(LineEditOperation::DeleteLine),
        3 => Some(LineEditOperation::MoveLineUp),
        4 => Some(LineEditOperation::MoveLineDown),
        5 => Some(LineEditOperation::CopyLineUp),
        6 => Some(LineEditOperation::CopyLineDown),
        _ => None,
    }
}

/// Opens a new `Rope`-backed document handle at revision `1`.
pub(crate) fn open_document(
    initial_utf8: &str,
    path_utf8: &str,
) -> Result<(u64, u64), DocHandleError> {
    registry().open_document(initial_utf8, path_utf8)
}

/// Closes and releases a previously opened document handle.
pub(crate) fn close_document(handle: u64) -> Result<(), DocHandleError> {
    registry().close_document(handle)
}

/// Applies an atomic sequential batch of UTF-16 edits to `handle` when
/// `record.revision == expected_revision`.
///
/// If any edit is out of range, splits a UTF-16 surrogate pair, or exceeds the
/// per-document or aggregate byte budget, the entire batch fails without
/// mutating the stored `Rope`, revision, or registry byte accounting.
pub(crate) fn apply_edits(
    handle: u64,
    expected_revision: u64,
    edits: &[(u64, u64, &str)],
) -> Result<u64, DocHandleError> {
    registry().apply_edits(handle, expected_revision, edits)
}

/// Computes a stateless line edit directly from a borrowed UTF-8 slice without
/// JSON encoding or cloning the full buffer.
pub(crate) fn stateless_line_edit(
    source_utf8: &str,
    operation_kind: u32,
    selection_start_utf16: u64,
    selection_len_utf16: u64,
    comment_token_utf8: Option<&str>,
) -> Result<LineEditOutcome, DocHandleError> {
    let operation = decode_line_edit_operation(operation_kind).ok_or_else(|| {
        DocHandleError::new(
            status::ERR_INVALID_ARG,
            format!("Unknown line edit operation kind: {operation_kind}"),
        )
    })?;
    let sel_start = usize::try_from(selection_start_utf16).unwrap_or(usize::MAX);
    let sel_len = usize::try_from(selection_len_utf16).unwrap_or(usize::MAX);
    let token = comment_token_utf8
        .filter(|s| !s.is_empty())
        .map(str::to_string);

    let bytes = source_utf8.as_bytes();
    let (start_byte, start_cu) = utf16_offset_to_byte(bytes, 0, 0, sel_start);
    let clamped_start = if start_byte == bytes.len() {
        start_cu
    } else {
        sel_start
    };
    let (end_byte, clamped_end) = if sel_len == 0 || start_byte == bytes.len() {
        (start_byte, clamped_start)
    } else {
        let target_end = clamped_start.saturating_add(sel_len);
        let (eb, end_cu) = utf16_offset_to_byte(bytes, start_byte, start_cu, target_end);
        let ce = if eb == bytes.len() {
            end_cu
        } else {
            target_end
        };
        (eb, ce)
    };

    // Extract only the covered lines plus one line above and one line below so
    // large files avoid whole-buffer UTF-8 cloning and UTF-16 encoding.
    let window_start_byte = find_window_start_byte(bytes, start_byte);
    let window_end_byte = find_window_end_byte(bytes, end_byte);
    let delta_cu = count_utf16_units(&bytes[window_start_byte..start_byte]);
    let window_base_utf16 = start_cu - delta_cu;
    let local_start = clamped_start - window_base_utf16;
    let local_len = clamped_end.saturating_sub(clamped_start);

    let mut outcome = line_edit::line_edit(LineEditRequest {
        operation,
        source: source_utf8[window_start_byte..window_end_byte].to_string(),
        selection_start: local_start,
        selection_length: local_len,
        comment_token: token,
    })
    .map_err(|err| DocHandleError::new(status::ERR_INVALID_ARG, err.message))?;

    if outcome.applied {
        outcome.replaced_start = outcome.replaced_start.map(|v| v + window_base_utf16);
        outcome.selection_start = outcome.selection_start.map(|v| v + window_base_utf16);
    }
    Ok(outcome)
}

/// Computes an `O(log N + local-window)` line edit on a warm document handle
/// without cloning or UTF-16-encoding the entire file.
pub(crate) fn doc_line_edit(
    handle: u64,
    expected_revision: u64,
    operation_kind: u32,
    selection_start_utf16: u64,
    selection_len_utf16: u64,
    comment_token_utf8: Option<&str>,
) -> Result<LineEditOutcome, DocHandleError> {
    let operation = decode_line_edit_operation(operation_kind).ok_or_else(|| {
        DocHandleError::new(
            status::ERR_INVALID_ARG,
            format!("Unknown line edit operation kind: {operation_kind}"),
        )
    })?;
    let entry = registry().get(handle)?;
    let record = entry.read().map_err(|_| {
        DocHandleError::new(status::ERR_PANIC, "Document handle read lock poisoned")
    })?;
    if record.revision != expected_revision {
        return Err(DocHandleError::new(
            status::ERR_STALE_REVISION,
            format!(
                "Stale document revision: expected {expected_revision}, actual {}",
                record.revision
            ),
        ));
    }

    let rope = &record.rope;
    let total_utf16 = rope.len_utf16_cu();
    let raw_start = usize::try_from(selection_start_utf16)
        .unwrap_or(total_utf16)
        .min(total_utf16);
    let raw_len = usize::try_from(selection_len_utf16).unwrap_or(total_utf16);
    let raw_end = raw_start.saturating_add(raw_len).min(total_utf16);

    let start_line = rope.char_to_line(rope.utf16_cu_to_char(raw_start));
    let end_line = rope.char_to_line(rope.utf16_cu_to_char(raw_end));

    // Include one line before and one line after the covered range so neighbor-aware
    // transforms (MoveLineUp, MoveLineDown, DeleteLine at EOF) match full-document
    // semantics identically while touching only O(selected lines) bytes.
    let window_start_line = start_line.saturating_sub(1);
    let window_end_line = (end_line + 2).min(rope.len_lines());
    let window_start_char = rope.line_to_char(window_start_line);
    let window_end_char = if window_end_line >= rope.len_lines() {
        rope.len_chars()
    } else {
        rope.line_to_char(window_end_line)
    };
    let window_base_utf16 = rope.char_to_utf16_cu(window_start_char);
    let window_text: String = rope.slice(window_start_char..window_end_char).into();

    let local_start = raw_start.saturating_sub(window_base_utf16);
    let local_len = raw_end.saturating_sub(raw_start);
    let token = comment_token_utf8
        .filter(|s| !s.is_empty())
        .map(str::to_string);

    let mut outcome = line_edit::line_edit(LineEditRequest {
        operation,
        source: window_text,
        selection_start: local_start,
        selection_length: local_len,
        comment_token: token,
    })
    .map_err(|err| DocHandleError::new(status::ERR_INVALID_ARG, err.message))?;

    if outcome.applied {
        outcome.replaced_start = outcome.replaced_start.map(|v| v + window_base_utf16);
        outcome.selection_start = outcome.selection_start.map(|v| v + window_base_utf16);
    }
    Ok(outcome)
}

/// Computes or returns cached compact fold regions for a warm document handle.
pub(crate) fn doc_fold_regions(
    handle: u64,
    expected_revision: u64,
    max_regions: u32,
) -> Result<(Vec<V2FoldRegion>, bool), DocHandleError> {
    let entry = registry().get(handle)?;
    {
        let record = entry.read().map_err(|_| {
            DocHandleError::new(status::ERR_PANIC, "Document handle read lock poisoned")
        })?;
        if record.revision != expected_revision {
            return Err(DocHandleError::new(
                status::ERR_STALE_REVISION,
                format!(
                    "Stale document revision: expected {expected_revision}, actual {}",
                    record.revision
                ),
            ));
        }
        if let Some((cached_rev, ref regions)) = record.cached_folds {
            if cached_rev == expected_revision {
                return Ok(cap_fold_regions(regions, max_regions));
            }
        }
    }

    // Compute fold regions outside the write lock, then populate cache if revision still matches.
    let (path, source) = {
        let record = entry.read().map_err(|_| {
            DocHandleError::new(status::ERR_PANIC, "Document handle read lock poisoned")
        })?;
        if record.revision != expected_revision {
            return Err(DocHandleError::new(
                status::ERR_STALE_REVISION,
                format!(
                    "Stale document revision: expected {expected_revision}, actual {}",
                    record.revision
                ),
            ));
        }
        (record.path.clone(), record.rope.to_string())
    };

    let response = fold_regions::fold_regions(EditorFoldRegionsRequest { path, source });
    let packed: Vec<V2FoldRegion> = response
        .fold_regions
        .into_iter()
        .filter_map(|r| {
            let start_line = u32::try_from(r.start_line).ok()?;
            let end_line = u32::try_from(r.end_line).ok()?;
            Some(V2FoldRegion {
                start_line,
                end_line,
                kind: encode_fold_kind(&r.kind),
                flags: 0,
                reserved: 0,
            })
        })
        .collect();

    {
        let mut record = entry.write().map_err(|_| {
            DocHandleError::new(status::ERR_PANIC, "Document handle write lock poisoned")
        })?;
        if record.revision != expected_revision {
            return Err(DocHandleError::new(
                status::ERR_STALE_REVISION,
                format!(
                    "Stale document revision: expected {expected_revision}, actual {}",
                    record.revision
                ),
            ));
        }
        record.cached_folds = Some((expected_revision, packed.clone()));
    }

    Ok(cap_fold_regions(&packed, max_regions))
}

/// Computes compact Histogram diff hunks between two borrowed UTF-8 buffers without JSON encoding.
pub(crate) fn stateless_diff(
    old_utf8: &str,
    new_utf8: &str,
    max_hunks: u32,
) -> (Vec<V2DiffHunk>, Vec<u8>, bool) {
    let old_lines: Vec<&str> = split_logical_lines_str(old_utf8);
    let new_lines: Vec<&str> = split_logical_lines_str(new_utf8);
    compute_packed_hunks_from_slices(&old_lines, &new_lines, max_hunks)
}

/// Computes compact Histogram diff hunks directly between two warm `Rope` handles,
/// trimming identical prefix and suffix lines in-place before invoking `imara-diff`.
pub(crate) fn doc_diff_against_base(
    handle: u64,
    base_handle: u64,
    max_hunks: u32,
) -> Result<(Vec<V2DiffHunk>, Vec<u8>, bool), DocHandleError> {
    if handle == base_handle {
        // Validate handle existence even for self-diff.
        let _ = registry().get(handle)?;
        return Ok((Vec::new(), Vec::new(), false));
    }

    let target_entry = registry().get(handle)?;
    let base_entry = registry().get(base_handle)?;

    // Acquire read locks in deterministic ascending handle-ID order to prevent deadlock.
    let (target_guard, base_guard) = if handle < base_handle {
        let g1 = target_entry.read().map_err(|_| {
            DocHandleError::new(status::ERR_PANIC, "Document handle read lock poisoned")
        })?;
        let g2 = base_entry.read().map_err(|_| {
            DocHandleError::new(status::ERR_PANIC, "Document handle read lock poisoned")
        })?;
        (g1, g2)
    } else {
        let g2 = base_entry.read().map_err(|_| {
            DocHandleError::new(status::ERR_PANIC, "Document handle read lock poisoned")
        })?;
        let g1 = target_entry.read().map_err(|_| {
            DocHandleError::new(status::ERR_PANIC, "Document handle read lock poisoned")
        })?;
        (g1, g2)
    };

    Ok(compute_packed_hunks_from_ropes(
        &base_guard.rope,
        &target_guard.rope,
        max_hunks,
    ))
}

fn checked_utf16_to_char(rope: &Rope, utf16_idx: usize) -> Option<usize> {
    if utf16_idx > rope.len_utf16_cu() {
        return None;
    }
    let char_idx = rope.utf16_cu_to_char(utf16_idx);
    // Reject offsets landing on the trailing half of a surrogate pair.
    if rope.char_to_utf16_cu(char_idx) != utf16_idx {
        return None;
    }
    Some(char_idx)
}

/// Scans valid UTF-8 `bytes` from `(start_byte, start_utf16)` until reaching `target_utf16`
/// or EOF. Uses an 8-byte ASCII word fast path so large ASCII files skip at ~10 GB/s.
/// Always returns a valid UTF-8 char boundary `byte_pos` and its exact UTF-16 offset `cu`
/// (`cu <= target_utf16`; `cu == target_utf16 - 1` only when `target_utf16` splits a 4-byte char).
fn utf16_offset_to_byte(
    bytes: &[u8],
    start_byte: usize,
    start_utf16: usize,
    target_utf16: usize,
) -> (usize, usize) {
    let mut pos = start_byte.min(bytes.len());
    let mut cu = start_utf16;
    while cu < target_utf16 && pos < bytes.len() {
        let remaining_cu = target_utf16 - cu;
        if remaining_cu >= 8 && pos + 8 <= bytes.len() {
            let word = u64::from_ne_bytes(bytes[pos..pos + 8].try_into().unwrap());
            if (word & 0x8080_8080_8080_8080) == 0 {
                pos += 8;
                cu += 8;
                continue;
            }
        }
        let b = bytes[pos];
        if b < 0x80 {
            pos += 1;
            cu += 1;
        } else if b < 0xE0 {
            pos = (pos + 2).min(bytes.len());
            cu += 1;
        } else if b < 0xF0 {
            pos = (pos + 3).min(bytes.len());
            cu += 1;
        } else {
            if cu + 2 > target_utf16 {
                break;
            }
            pos = (pos + 4).min(bytes.len());
            cu += 2;
        }
    }
    (pos, cu)
}

/// Counts UTF-16 code units in a valid UTF-8 byte slice using an 8-byte ASCII fast path.
fn count_utf16_units(bytes: &[u8]) -> usize {
    let mut pos = 0usize;
    let mut cu = 0usize;
    while pos + 8 <= bytes.len() {
        let word = u64::from_ne_bytes(bytes[pos..pos + 8].try_into().unwrap());
        if (word & 0x8080_8080_8080_8080) == 0 {
            pos += 8;
            cu += 8;
        } else {
            break;
        }
    }
    while pos < bytes.len() {
        let b = bytes[pos];
        if b < 0x80 {
            pos += 1;
            cu += 1;
        } else if b < 0xE0 {
            pos = (pos + 2).min(bytes.len());
            cu += 1;
        } else if b < 0xF0 {
            pos = (pos + 3).min(bytes.len());
            cu += 1;
        } else {
            pos = (pos + 4).min(bytes.len());
            cu += 2;
        }
    }
    cu
}

/// Scans backward from `anchor_byte` across at most two line separators (`\r\n`, `\n`, or `\r`)
/// to locate the byte offset of the line immediately preceding the anchor's line.
fn find_window_start_byte(bytes: &[u8], anchor_byte: usize) -> usize {
    let mut i = anchor_byte.min(bytes.len());
    if i > 0 && i < bytes.len() && bytes[i - 1] == b'\r' && bytes[i] == b'\n' {
        i -= 1;
    }
    let mut remaining_separators = 2usize;
    while i > 0 {
        let prev = bytes[i - 1];
        if prev == b'\n' || prev == b'\r' {
            remaining_separators -= 1;
            if remaining_separators == 0 {
                return i;
            }
            if prev == b'\n' && i >= 2 && bytes[i - 2] == b'\r' {
                i -= 2;
            } else {
                i -= 1;
            }
        } else {
            match memchr::memrchr2(b'\n', b'\r', &bytes[..i]) {
                Some(sep_idx) => i = sep_idx + 1,
                None => return 0,
            }
        }
    }
    0
}

/// Scans forward from `anchor_byte` across at most two line separators (`\r\n`, `\n`, or `\r`)
/// so the returned byte offset includes the anchor's line and one following neighbor line.
fn find_window_end_byte(bytes: &[u8], anchor_byte: usize) -> usize {
    let mut i = anchor_byte.min(bytes.len());
    if i > 0 && i < bytes.len() && bytes[i - 1] == b'\r' && bytes[i] == b'\n' {
        i -= 1;
    }
    let mut remaining_separators = 2usize;
    while i < bytes.len() {
        match memchr::memchr2(b'\n', b'\r', &bytes[i..]) {
            Some(rel) => {
                i += rel;
                if bytes[i] == b'\r' && i + 1 < bytes.len() && bytes[i + 1] == b'\n' {
                    i += 2;
                } else {
                    i += 1;
                }
                remaining_separators -= 1;
                if remaining_separators == 0 {
                    return i;
                }
            }
            None => return bytes.len(),
        }
    }
    bytes.len()
}

fn encode_fold_kind(kind: &str) -> u8 {
    match kind {
        "imports" | "import" => 1,
        "comment" | "comments" => 2,
        "type" | "class" | "struct" | "interface" | "enum" | "impl" => 3,
        "function" | "method" => 4,
        "region" | "section" => 5,
        "object" | "array" | "json" | "yaml" | "toml" | "xml" => 6,
        _ => 0,
    }
}

fn cap_fold_regions(regions: &[V2FoldRegion], max_regions: u32) -> (Vec<V2FoldRegion>, bool) {
    if max_regions == 0 || regions.len() <= max_regions as usize {
        (regions.to_vec(), false)
    } else {
        (regions[..max_regions as usize].to_vec(), true)
    }
}

fn split_logical_lines_str(text: &str) -> Vec<&str> {
    if text.is_empty() {
        return Vec::new();
    }
    text.split('\n')
        .map(|line| line.strip_suffix('\r').unwrap_or(line))
        .collect::<Vec<_>>()
        .into_iter()
        .enumerate()
        .take(if text.ends_with('\n') {
            text.as_bytes().iter().filter(|&&b| b == b'\n').count()
        } else {
            text.as_bytes().iter().filter(|&&b| b == b'\n').count() + 1
        })
        .map(|(_, line)| line)
        .collect()
}

fn logical_line_count_rope(rope: &Rope) -> usize {
    if rope.len_bytes() == 0 {
        return 0;
    }
    let raw = rope.len_lines();
    if raw > 0 && rope.line(raw - 1).len_bytes() == 0 {
        raw - 1
    } else {
        raw
    }
}

fn trim_rope_line_ending(slice: RopeSlice<'_>) -> RopeSlice<'_> {
    let mut end = slice.len_chars();
    if end > 0 && slice.char(end - 1) == '\n' {
        end -= 1;
    }
    if end > 0 && slice.char(end - 1) == '\r' {
        end -= 1;
    }
    slice.slice(..end)
}

fn rope_lines_equal(a: RopeSlice<'_>, b: RopeSlice<'_>) -> bool {
    let ta = trim_rope_line_ending(a);
    let tb = trim_rope_line_ending(b);
    ta.len_bytes() == tb.len_bytes() && ta == tb
}

struct StrSliceSource<'a>(&'a [&'a str]);

impl<'a> TokenSource for StrSliceSource<'a> {
    type Token = &'a str;
    type Tokenizer = std::iter::Copied<std::slice::Iter<'a, &'a str>>;

    fn tokenize(&self) -> Self::Tokenizer {
        self.0.iter().copied()
    }

    fn estimate_tokens(&self) -> u32 {
        u32::try_from(self.0.len()).unwrap_or(u32::MAX)
    }
}

struct OwnedStringSliceSource<'a>(&'a [String]);

impl<'a> TokenSource for OwnedStringSliceSource<'a> {
    type Token = &'a str;
    type Tokenizer = std::iter::Map<std::slice::Iter<'a, String>, fn(&'a String) -> &'a str>;

    fn tokenize(&self) -> Self::Tokenizer {
        self.0.iter().map(String::as_str)
    }

    fn estimate_tokens(&self) -> u32 {
        u32::try_from(self.0.len()).unwrap_or(u32::MAX)
    }
}

fn compute_packed_hunks_from_slices(
    old_lines: &[&str],
    new_lines: &[&str],
    max_hunks: u32,
) -> (Vec<V2DiffHunk>, Vec<u8>, bool) {
    let mut prefix = 0usize;
    let common_min = old_lines.len().min(new_lines.len());
    while prefix < common_min && old_lines[prefix] == new_lines[prefix] {
        prefix += 1;
    }
    let mut suffix = 0usize;
    let max_suffix = common_min - prefix;
    while suffix < max_suffix
        && old_lines[old_lines.len() - 1 - suffix] == new_lines[new_lines.len() - 1 - suffix]
    {
        suffix += 1;
    }

    let old_mid_full = &old_lines[prefix..old_lines.len() - suffix];
    let new_mid_full = &new_lines[prefix..new_lines.len() - suffix];
    if old_mid_full.is_empty() && new_mid_full.is_empty() {
        return (Vec::new(), Vec::new(), false);
    }

    let mut truncated =
        old_mid_full.len() > MAX_DIFF_WINDOW_LINES || new_mid_full.len() > MAX_DIFF_WINDOW_LINES;
    let old_mid = &old_mid_full[..old_mid_full.len().min(MAX_DIFF_WINDOW_LINES)];
    let new_mid = &new_mid_full[..new_mid_full.len().min(MAX_DIFF_WINDOW_LINES)];

    let input = InternedInput::new(StrSliceSource(old_mid), StrSliceSource(new_mid));
    let mut diff = ImaraDiff::compute(ImaraAlgorithm::Histogram, &input);
    diff.postprocess_lines(&input);

    let (hunks, blob, hunk_truncated) = pack_diff_hunks(
        &diff,
        prefix,
        max_hunks,
        |idx| old_mid[idx],
        |idx| new_mid[idx],
    );
    truncated |= hunk_truncated;
    (hunks, blob, truncated)
}

fn common_prefix_bytes_slice(a: &[u8], b: &[u8]) -> usize {
    let n = a.len().min(b.len());
    let mut i = 0usize;
    while i + 8 <= n && a[i..i + 8] == b[i..i + 8] {
        i += 8;
    }
    while i < n && a[i] == b[i] {
        i += 1;
    }
    i
}

fn common_suffix_bytes_slice(a: &[u8], b: &[u8]) -> usize {
    let n = a.len().min(b.len());
    let mut matched = 0usize;
    while matched + 8 <= n
        && a[a.len() - matched - 8..a.len() - matched]
            == b[b.len() - matched - 8..b.len() - matched]
    {
        matched += 8;
    }
    while matched < n && a[a.len() - 1 - matched] == b[b.len() - 1 - matched] {
        matched += 1;
    }
    matched
}

/// Scans matching leading bytes directly over `Rope` leaf chunks using pointer
/// identity short-circuits for shared `Arc` chunks and slice `memcmp` otherwise.
fn rope_common_prefix_bytes(old_rope: &Rope, new_rope: &Rope) -> usize {
    let mut old_chunks = old_rope.chunks();
    let mut new_chunks = new_rope.chunks();
    let mut a: &[u8] = &[];
    let mut b: &[u8] = &[];
    let mut matched = 0usize;

    loop {
        if a.is_empty() {
            match old_chunks.next() {
                Some(chunk) => a = chunk.as_bytes(),
                None => break,
            }
        }
        if b.is_empty() {
            match new_chunks.next() {
                Some(chunk) => b = chunk.as_bytes(),
                None => break,
            }
        }
        if a.len() == b.len() && std::ptr::eq(a.as_ptr(), b.as_ptr()) {
            matched += a.len();
            a = &[];
            b = &[];
            continue;
        }
        let n = a.len().min(b.len());
        if a[..n] == b[..n] {
            matched += n;
            a = &a[n..];
            b = &b[n..];
        } else {
            matched += common_prefix_bytes_slice(&a[..n], &b[..n]);
            break;
        }
    }
    matched
}

/// Scans matching trailing bytes backward over `Rope` leaf chunks bounded by
/// `max_bytes` so prefix and suffix ranges never overlap.
fn rope_common_suffix_bytes(old_rope: &Rope, new_rope: &Rope, max_bytes: usize) -> usize {
    if max_bytes == 0 {
        return 0;
    }
    let (mut old_chunks, _, _, _) = old_rope.chunks_at_byte(old_rope.len_bytes());
    let (mut new_chunks, _, _, _) = new_rope.chunks_at_byte(new_rope.len_bytes());
    let mut a: &[u8] = &[];
    let mut b: &[u8] = &[];
    let mut matched = 0usize;
    let mut budget = max_bytes;

    while budget > 0 {
        if a.is_empty() {
            match old_chunks.prev() {
                Some(chunk) => a = chunk.as_bytes(),
                None => break,
            }
        }
        if b.is_empty() {
            match new_chunks.prev() {
                Some(chunk) => b = chunk.as_bytes(),
                None => break,
            }
        }
        if a.len() > budget {
            a = &a[a.len() - budget..];
        }
        if b.len() > budget {
            b = &b[b.len() - budget..];
        }
        if a.len() == b.len() && std::ptr::eq(a.as_ptr(), b.as_ptr()) {
            matched += a.len();
            budget -= a.len();
            a = &[];
            b = &[];
            continue;
        }
        let n = a.len().min(b.len());
        let a_tail = &a[a.len() - n..];
        let b_tail = &b[b.len() - n..];
        if a_tail == b_tail {
            matched += n;
            budget -= n;
            a = &a[..a.len() - n];
            b = &b[..b.len() - n];
        } else {
            matched += common_suffix_bytes_slice(a_tail, b_tail);
            break;
        }
    }
    matched
}

fn suffix_start_line_for_byte(rope: &Rope, logical_lines: usize, div_byte: usize) -> usize {
    if div_byte >= rope.len_bytes() {
        return logical_lines;
    }
    let line = rope.byte_to_line(div_byte);
    if rope.line_to_byte(line) == div_byte {
        line.min(logical_lines)
    } else {
        (line + 1).min(logical_lines)
    }
}

fn compute_packed_hunks_from_ropes(
    old_rope: &Rope,
    new_rope: &Rope,
    max_hunks: u32,
) -> (Vec<V2DiffHunk>, Vec<u8>, bool) {
    let old_len = logical_line_count_rope(old_rope);
    let new_len = logical_line_count_rope(new_rope);
    let common_min = old_len.min(new_len);

    // Chunk-level common prefix scan skips matching bytes at memcmp/pointer-eq speed,
    // followed by a tiny line-level refinement loop to handle CRLF-vs-LF equality identically.
    let prefix_bytes = rope_common_prefix_bytes(old_rope, new_rope);
    if prefix_bytes == old_rope.len_bytes() && prefix_bytes == new_rope.len_bytes() {
        return (Vec::new(), Vec::new(), false);
    }
    let mut prefix = old_rope
        .byte_to_line(prefix_bytes)
        .min(new_rope.byte_to_line(prefix_bytes))
        .min(common_min);
    while prefix < common_min && rope_lines_equal(old_rope.line(prefix), new_rope.line(prefix)) {
        prefix += 1;
    }

    let max_suffix = common_min - prefix;
    let old_prefix_byte = if prefix < old_rope.len_lines() {
        old_rope.line_to_byte(prefix)
    } else {
        old_rope.len_bytes()
    };
    let new_prefix_byte = if prefix < new_rope.len_lines() {
        new_rope.line_to_byte(prefix)
    } else {
        new_rope.len_bytes()
    };
    let max_suffix_bytes = old_rope
        .len_bytes()
        .saturating_sub(old_prefix_byte)
        .min(new_rope.len_bytes().saturating_sub(new_prefix_byte));
    let suffix_bytes = rope_common_suffix_bytes(old_rope, new_rope, max_suffix_bytes);
    let old_suffix_start = suffix_start_line_for_byte(
        old_rope,
        old_len,
        old_rope.len_bytes().saturating_sub(suffix_bytes),
    );
    let new_suffix_start = suffix_start_line_for_byte(
        new_rope,
        new_len,
        new_rope.len_bytes().saturating_sub(suffix_bytes),
    );
    let mut suffix = old_len
        .saturating_sub(old_suffix_start)
        .min(new_len.saturating_sub(new_suffix_start))
        .min(max_suffix);
    while suffix < max_suffix
        && rope_lines_equal(
            old_rope.line(old_len - 1 - suffix),
            new_rope.line(new_len - 1 - suffix),
        )
    {
        suffix += 1;
    }

    let old_mid_len = old_len - prefix - suffix;
    let new_mid_len = new_len - prefix - suffix;
    if old_mid_len == 0 && new_mid_len == 0 {
        return (Vec::new(), Vec::new(), false);
    }

    let mut truncated = old_mid_len > MAX_DIFF_WINDOW_LINES || new_mid_len > MAX_DIFF_WINDOW_LINES;
    let capped_old = old_mid_len.min(MAX_DIFF_WINDOW_LINES);
    let capped_new = new_mid_len.min(MAX_DIFF_WINDOW_LINES);

    let mut old_mid = Vec::with_capacity(capped_old);
    for idx in prefix..prefix + capped_old {
        old_mid.push(trim_rope_line_ending(old_rope.line(idx)).to_string());
    }
    let mut new_mid = Vec::with_capacity(capped_new);
    for idx in prefix..prefix + capped_new {
        new_mid.push(trim_rope_line_ending(new_rope.line(idx)).to_string());
    }

    let input = InternedInput::new(
        OwnedStringSliceSource(&old_mid),
        OwnedStringSliceSource(&new_mid),
    );
    let mut diff = ImaraDiff::compute(ImaraAlgorithm::Histogram, &input);
    diff.postprocess_lines(&input);

    let (hunks, blob, hunk_truncated) = pack_diff_hunks(
        &diff,
        prefix,
        max_hunks,
        |idx| old_mid[idx].as_str(),
        |idx| new_mid[idx].as_str(),
    );
    truncated |= hunk_truncated;
    (hunks, blob, truncated)
}

fn pack_diff_hunks<'a, FOld, FNew>(
    diff: &ImaraDiff,
    line_offset: usize,
    max_hunks: u32,
    get_old: FOld,
    get_new: FNew,
) -> (Vec<V2DiffHunk>, Vec<u8>, bool)
where
    FOld: Fn(usize) -> &'a str,
    FNew: Fn(usize) -> &'a str,
{
    let mut hunks = Vec::new();
    let mut blob = Vec::new();
    let mut truncated = false;

    for hunk in diff.hunks() {
        if max_hunks > 0 && hunks.len() >= max_hunks as usize {
            truncated = true;
            break;
        }
        let b_start = hunk.before.start as usize;
        let b_end = hunk.before.end as usize;
        let a_start = hunk.after.start as usize;
        let a_end = hunk.after.end as usize;

        let text_start = blob.len();
        for idx in b_start..b_end {
            blob.push(b'-');
            blob.extend_from_slice(get_old(idx).as_bytes());
            blob.push(b'\n');
        }
        for idx in a_start..a_end {
            blob.push(b'+');
            blob.extend_from_slice(get_new(idx).as_bytes());
            blob.push(b'\n');
        }
        let text_len = blob.len() - text_start;

        let (
            Ok(old_start_line),
            Ok(old_line_count),
            Ok(new_start_line),
            Ok(new_line_count),
            Ok(text_byte_offset),
            Ok(text_byte_len),
        ) = (
            u32::try_from(line_offset + b_start + 1),
            u32::try_from(b_end - b_start),
            u32::try_from(line_offset + a_start + 1),
            u32::try_from(a_end - a_start),
            u32::try_from(text_start),
            u32::try_from(text_len),
        )
        else {
            truncated = true;
            break;
        };

        hunks.push(V2DiffHunk {
            old_start_line,
            old_line_count,
            new_start_line,
            new_line_count,
            text_byte_offset,
            text_byte_len,
        });
    }

    (hunks, blob, truncated)
}
