//! Additive binary C ABI v2 wrappers (`macidea_core_v2_*`) for hot editor paths.
//!
//! All 12 frozen ABI v1 symbols in `runtime::ffi` remain untouched. This module
//! exposes zero-JSON stateless binary operations and stateful `Rope`-backed
//! document handles with explicit `#[repr(C)]` layouts locked by
//! `shared/fixtures/ffi/abi-v2-layout.json`.

use std::mem::ManuallyDrop;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::ptr;

use crate::editor::doc_handle::{self, status, DocHandleError, V2DiffHunk, V2FoldRegion};

/// Major version exported by `macidea_core_v2_abi_info`.
const ABI_MAJOR: u32 = 2;
/// Minor version exported by `macidea_core_v2_abi_info`.
const ABI_MINOR: u32 = 0;

/// Capability bit: stateless binary line-edit and diff entry points.
const CAP_STATELESS_BIN: u64 = 1 << 0;
/// Capability bit: stateful `Rope`-backed document handle lifecycle.
const CAP_DOC_HANDLE: u64 = 1 << 1;
/// Capability bit: incremental line diff between warm document handles.
const CAP_INCREMENTAL_DIFF: u64 = 1 << 2;

/// Result flag: operation had no special flags.
const FLAG_NONE: u32 = 0;
/// Result flag: line edit produced a mutation to apply.
const FLAG_APPLIED: u32 = 1 << 0;
/// Result flag: output was capped by `max_regions`, `max_hunks`, or diff line budget.
const FLAG_TRUNCATED: u32 = 1 << 1;

/// ABI version and capability descriptor matching `MacIdeaV2AbiInfo` in `macidea_core_v2.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MacIdeaV2AbiInfo {
    /// Major ABI version (currently `2`).
    pub abi_major: u32,
    /// Minor ABI version (currently `0`).
    pub abi_minor: u32,
    /// Bitmask of supported ABI v2 capabilities.
    pub capability_flags: u64,
    /// Hard ceiling on simultaneously open document handles.
    pub max_open_handles: u32,
    /// Reserved alignment padding (always zero).
    pub reserved: u32,
}

/// Borrowed immutable byte slice matching `MacIdeaV2ByteSlice` in `macidea_core_v2.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct MacIdeaV2ByteSlice {
    /// Pointer to borrowed bytes (may be null only when `len == 0`).
    pub ptr: *const u8,
    /// Length in bytes.
    pub len: usize,
}

/// Rust-owned byte buffer matching `MacIdeaV2OwnedBytes` in `macidea_core_v2.h`.
///
/// Always backed by a `Vec<u8>` (alignment 1) and released via [`macidea_core_v2_free_bytes`].
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct MacIdeaV2OwnedBytes {
    /// Heap pointer allocated by Rust's global allocator (`Vec<u8>`), or null when empty.
    pub ptr: *mut u8,
    /// Valid payload length in bytes.
    pub len: usize,
    /// Allocated capacity in bytes.
    pub cap: usize,
}

impl MacIdeaV2OwnedBytes {
    /// Returns an empty null buffer that is a safe no-op to free.
    pub(crate) fn empty() -> Self {
        Self {
            ptr: ptr::null_mut(),
            len: 0,
            cap: 0,
        }
    }

    /// Transfers ownership of a `Vec<u8>` into a C-compatible descriptor.
    pub(crate) fn from_vec(bytes: Vec<u8>) -> Self {
        if bytes.is_empty() {
            return Self::empty();
        }
        let mut owned = ManuallyDrop::new(bytes);
        Self {
            ptr: owned.as_mut_ptr(),
            len: owned.len(),
            cap: owned.capacity(),
        }
    }
}

/// Structured error output matching `MacIdeaV2Error` in `macidea_core_v2.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct MacIdeaV2Error {
    /// Numeric `MacIdeaV2Status` error code.
    pub status: i32,
    /// Reserved alignment padding (always zero).
    pub reserved: u32,
    /// UTF-8 error diagnostic released via [`macidea_core_v2_free_error`].
    pub message: MacIdeaV2OwnedBytes,
}

impl MacIdeaV2Error {
    /// Returns a zeroed non-error value.
    pub(crate) fn empty() -> Self {
        Self {
            status: status::OK,
            reserved: 0,
            message: MacIdeaV2OwnedBytes::empty(),
        }
    }
}

/// Single UTF-16 incremental text edit matching `MacIdeaV2TextEdit` in `macidea_core_v2.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct MacIdeaV2TextEdit {
    /// Inclusive UTF-16 start offset.
    pub start_utf16: u64,
    /// Exclusive UTF-16 end offset.
    pub end_utf16: u64,
    /// Borrowed UTF-8 replacement bytes.
    pub utf8_text: MacIdeaV2ByteSlice,
}

/// Compact binary line-edit delta matching `MacIdeaV2LineEditResult` in `macidea_core_v2.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct MacIdeaV2LineEditResult {
    /// Result bitflags (`MACIDEA_V2_FLAG_APPLIED` when a replacement was produced).
    pub flags: u32,
    /// Reserved alignment padding (always zero).
    pub reserved: u32,
    /// Start offset in UTF-16 code units of the replaced span.
    pub replaced_start_utf16: u64,
    /// Length in UTF-16 code units of the replaced span.
    pub replaced_len_utf16: u64,
    /// Restored selection start in UTF-16 code units.
    pub selection_start_utf16: u64,
    /// Restored selection length in UTF-16 code units.
    pub selection_len_utf16: u64,
    /// Owned UTF-8 replacement text (empty when `FLAG_APPLIED` is unset).
    pub replacement_utf8: MacIdeaV2OwnedBytes,
}

impl MacIdeaV2LineEditResult {
    /// Returns a zeroed no-op result.
    pub(crate) fn empty() -> Self {
        Self {
            flags: FLAG_NONE,
            reserved: 0,
            replaced_start_utf16: 0,
            replaced_len_utf16: 0,
            selection_start_utf16: 0,
            selection_len_utf16: 0,
            replacement_utf8: MacIdeaV2OwnedBytes::empty(),
        }
    }
}

/// Returns static ABI v2 version and capability metadata without allocating.
#[no_mangle]
pub extern "C" fn macidea_core_v2_abi_info() -> MacIdeaV2AbiInfo {
    MacIdeaV2AbiInfo {
        abi_major: ABI_MAJOR,
        abi_minor: ABI_MINOR,
        capability_flags: CAP_STATELESS_BIN | CAP_DOC_HANDLE | CAP_INCREMENTAL_DIFF,
        max_open_handles: doc_handle::MAX_OPEN_DOC_HANDLES as u32,
        reserved: 0,
    }
}

/// Releases an owned byte buffer previously returned by an ABI v2 entry point.
///
/// Passing a null pointer or zero capacity is a safe no-op.
///
/// # Safety
///
/// `buf` must either be empty (`ptr == NULL` or `cap == 0`) or be the exact
/// `MacIdeaV2OwnedBytes` value returned by an ABI v2 function and not yet freed.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_v2_free_bytes(buf: MacIdeaV2OwnedBytes) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if !buf.ptr.is_null() && buf.cap > 0 && buf.len <= buf.cap {
            drop(Vec::from_raw_parts(buf.ptr, buf.len, buf.cap));
        }
    }));
}

/// Releases the owned error message inside `err` and resets it to empty.
///
/// # Safety
///
/// `err` must be null or point to a valid, writable `MacIdeaV2Error` initialized
/// by an ABI v2 call or zero-initialized.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_v2_free_error(err: *mut MacIdeaV2Error) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if !err.is_null() {
            let msg = (*err).message;
            (*err).message = MacIdeaV2OwnedBytes::empty();
            (*err).status = status::OK;
            (*err).reserved = 0;
            macidea_core_v2_free_bytes(msg);
        }
    }));
}

/// Applies a stateless line-level editing transform directly on borrowed UTF-8 bytes.
///
/// # Safety
///
/// `source_utf8` and `comment_token_utf8` must reference valid readable memory for
/// their declared lengths when non-empty. `out_result` must be non-null and writable;
/// `out_error` must be null or writable.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_v2_stateless_line_edit(
    source_utf8: MacIdeaV2ByteSlice,
    operation_kind: u32,
    selection_start_utf16: u64,
    selection_len_utf16: u64,
    comment_token_utf8: MacIdeaV2ByteSlice,
    out_result: *mut MacIdeaV2LineEditResult,
    out_error: *mut MacIdeaV2Error,
) -> i32 {
    run_ffi(out_error, || {
        if out_result.is_null() {
            return Err(DocHandleError::new(
                status::ERR_INVALID_ARG,
                "out_result pointer is null",
            ));
        }
        *out_result = MacIdeaV2LineEditResult::empty();
        let source = slice_as_utf8(source_utf8)?;
        let token = slice_as_utf8(comment_token_utf8)?;
        let token_opt = if token.is_empty() { None } else { Some(token) };
        let outcome = doc_handle::stateless_line_edit(
            source,
            operation_kind,
            selection_start_utf16,
            selection_len_utf16,
            token_opt,
        )?;
        *out_result = pack_line_edit_outcome(outcome);
        Ok(())
    })
}

/// Computes compact Histogram diff hunks directly from two borrowed UTF-8 buffers.
///
/// # Safety
///
/// `old_utf8` and `new_utf8` must reference readable memory for their lengths when
/// non-empty. `out_packed_hunks`, `out_hunk_text_blob`, and `out_flags` must be
/// non-null and writable; `out_error` must be null or writable.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_v2_stateless_diff(
    old_utf8: MacIdeaV2ByteSlice,
    new_utf8: MacIdeaV2ByteSlice,
    max_hunks: u32,
    out_packed_hunks: *mut MacIdeaV2OwnedBytes,
    out_hunk_text_blob: *mut MacIdeaV2OwnedBytes,
    out_flags: *mut u32,
    out_error: *mut MacIdeaV2Error,
) -> i32 {
    run_ffi(out_error, || {
        if out_packed_hunks.is_null() || out_hunk_text_blob.is_null() || out_flags.is_null() {
            return Err(DocHandleError::new(
                status::ERR_INVALID_ARG,
                "stateless_diff output pointer is null",
            ));
        }
        *out_packed_hunks = MacIdeaV2OwnedBytes::empty();
        *out_hunk_text_blob = MacIdeaV2OwnedBytes::empty();
        *out_flags = FLAG_NONE;

        let old_str = slice_as_utf8(old_utf8)?;
        let new_str = slice_as_utf8(new_utf8)?;
        let (hunks, blob, truncated) = doc_handle::stateless_diff(old_str, new_str, max_hunks);
        *out_packed_hunks = MacIdeaV2OwnedBytes::from_vec(pack_diff_hunks_bytes(&hunks));
        *out_hunk_text_blob = MacIdeaV2OwnedBytes::from_vec(blob);
        *out_flags = if truncated { FLAG_TRUNCATED } else { FLAG_NONE };
        Ok(())
    })
}

/// Opens a stateful `Rope`-backed document handle at revision `1`.
///
/// # Safety
///
/// `initial_utf8` and `path_utf8` must reference readable memory for their lengths
/// when non-empty. `out_handle` and `out_revision` must be non-null and writable;
/// `out_error` must be null or writable.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_v2_doc_open(
    initial_utf8: MacIdeaV2ByteSlice,
    path_utf8: MacIdeaV2ByteSlice,
    out_handle: *mut u64,
    out_revision: *mut u64,
    out_error: *mut MacIdeaV2Error,
) -> i32 {
    run_ffi(out_error, || {
        if out_handle.is_null() || out_revision.is_null() {
            return Err(DocHandleError::new(
                status::ERR_INVALID_ARG,
                "doc_open output pointer is null",
            ));
        }
        *out_handle = 0;
        *out_revision = 0;
        let initial = slice_as_utf8(initial_utf8)?;
        let path = slice_as_utf8(path_utf8)?;
        let (handle, revision) = doc_handle::open_document(initial, path)?;
        *out_handle = handle;
        *out_revision = revision;
        Ok(())
    })
}

/// Applies an atomic batch of UTF-16 incremental edits to an open document handle.
///
/// # Safety
///
/// When `edit_count > 0`, `edits` must point to `edit_count` readable
/// `MacIdeaV2TextEdit` elements whose `utf8_text` slices are readable.
/// `out_new_revision` must be non-null and writable; `out_error` must be null or writable.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_v2_doc_apply_edits(
    handle: u64,
    expected_revision: u64,
    edits: *const MacIdeaV2TextEdit,
    edit_count: usize,
    out_new_revision: *mut u64,
    out_error: *mut MacIdeaV2Error,
) -> i32 {
    run_ffi(out_error, || {
        if out_new_revision.is_null() {
            return Err(DocHandleError::new(
                status::ERR_INVALID_ARG,
                "out_new_revision pointer is null",
            ));
        }
        if edit_count > 0 && edits.is_null() {
            return Err(DocHandleError::new(
                status::ERR_INVALID_ARG,
                "edits pointer is null with non-zero edit_count",
            ));
        }
        let raw_edits = if edit_count == 0 {
            &[]
        } else {
            std::slice::from_raw_parts(edits, edit_count)
        };
        let mut parsed = Vec::with_capacity(raw_edits.len());
        for edit in raw_edits {
            let text = slice_as_utf8(edit.utf8_text)?;
            parsed.push((edit.start_utf16, edit.end_utf16, text));
        }
        let new_rev = doc_handle::apply_edits(handle, expected_revision, &parsed)?;
        *out_new_revision = new_rev;
        Ok(())
    })
}

/// Closes an open document handle and frees its underlying `Rope` and caches.
///
/// # Safety
///
/// Safe to call with any handle integer; unknown handles return
/// `MACIDEA_V2_ERR_UNKNOWN_HANDLE`.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_v2_doc_close(handle: u64) -> i32 {
    run_ffi(ptr::null_mut(), || doc_handle::close_document(handle))
}

/// Computes an `O(log N + local-window)` line edit on a warm document handle.
///
/// # Safety
///
/// `comment_token_utf8` must reference readable memory when non-empty. `out_result`
/// must be non-null and writable; `out_error` must be null or writable.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_v2_doc_line_edit(
    handle: u64,
    expected_revision: u64,
    operation_kind: u32,
    selection_start_utf16: u64,
    selection_len_utf16: u64,
    comment_token_utf8: MacIdeaV2ByteSlice,
    out_result: *mut MacIdeaV2LineEditResult,
    out_error: *mut MacIdeaV2Error,
) -> i32 {
    run_ffi(out_error, || {
        if out_result.is_null() {
            return Err(DocHandleError::new(
                status::ERR_INVALID_ARG,
                "out_result pointer is null",
            ));
        }
        *out_result = MacIdeaV2LineEditResult::empty();
        let token = slice_as_utf8(comment_token_utf8)?;
        let token_opt = if token.is_empty() { None } else { Some(token) };
        let outcome = doc_handle::doc_line_edit(
            handle,
            expected_revision,
            operation_kind,
            selection_start_utf16,
            selection_len_utf16,
            token_opt,
        )?;
        *out_result = pack_line_edit_outcome(outcome);
        Ok(())
    })
}

/// Returns revision-cached packed fold regions for a warm document handle.
///
/// # Safety
///
/// `out_packed_regions` and `out_flags` must be non-null and writable; `out_error`
/// must be null or writable.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_v2_doc_fold_regions(
    handle: u64,
    expected_revision: u64,
    max_regions: u32,
    out_packed_regions: *mut MacIdeaV2OwnedBytes,
    out_flags: *mut u32,
    out_error: *mut MacIdeaV2Error,
) -> i32 {
    run_ffi(out_error, || {
        if out_packed_regions.is_null() || out_flags.is_null() {
            return Err(DocHandleError::new(
                status::ERR_INVALID_ARG,
                "doc_fold_regions output pointer is null",
            ));
        }
        *out_packed_regions = MacIdeaV2OwnedBytes::empty();
        *out_flags = FLAG_NONE;
        let (regions, truncated) =
            doc_handle::doc_fold_regions(handle, expected_revision, max_regions)?;
        *out_packed_regions = MacIdeaV2OwnedBytes::from_vec(pack_fold_regions_bytes(&regions));
        *out_flags = if truncated { FLAG_TRUNCATED } else { FLAG_NONE };
        Ok(())
    })
}

/// Computes compact Histogram diff hunks between two warm document handles.
///
/// # Safety
///
/// `out_packed_hunks`, `out_hunk_text_blob`, and `out_flags` must be non-null and
/// writable; `out_error` must be null or writable.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_v2_doc_diff_against_base(
    handle: u64,
    base_handle: u64,
    max_hunks: u32,
    out_packed_hunks: *mut MacIdeaV2OwnedBytes,
    out_hunk_text_blob: *mut MacIdeaV2OwnedBytes,
    out_flags: *mut u32,
    out_error: *mut MacIdeaV2Error,
) -> i32 {
    run_ffi(out_error, || {
        if out_packed_hunks.is_null() || out_hunk_text_blob.is_null() || out_flags.is_null() {
            return Err(DocHandleError::new(
                status::ERR_INVALID_ARG,
                "doc_diff_against_base output pointer is null",
            ));
        }
        *out_packed_hunks = MacIdeaV2OwnedBytes::empty();
        *out_hunk_text_blob = MacIdeaV2OwnedBytes::empty();
        *out_flags = FLAG_NONE;
        let (hunks, blob, truncated) =
            doc_handle::doc_diff_against_base(handle, base_handle, max_hunks)?;
        *out_packed_hunks = MacIdeaV2OwnedBytes::from_vec(pack_diff_hunks_bytes(&hunks));
        *out_hunk_text_blob = MacIdeaV2OwnedBytes::from_vec(blob);
        *out_flags = if truncated { FLAG_TRUNCATED } else { FLAG_NONE };
        Ok(())
    })
}

unsafe fn run_ffi<F>(out_error: *mut MacIdeaV2Error, body: F) -> i32
where
    F: FnOnce() -> Result<(), DocHandleError>,
{
    if !out_error.is_null() {
        *out_error = MacIdeaV2Error::empty();
    }
    match catch_unwind(AssertUnwindSafe(body)) {
        Ok(Ok(())) => status::OK,
        Ok(Err(err)) => {
            if !out_error.is_null() {
                *out_error = MacIdeaV2Error {
                    status: err.status,
                    reserved: 0,
                    message: MacIdeaV2OwnedBytes::from_vec(err.message.into_bytes()),
                };
            }
            err.status
        }
        Err(_) => {
            if !out_error.is_null() {
                *out_error = MacIdeaV2Error {
                    status: status::ERR_PANIC,
                    reserved: 0,
                    message: MacIdeaV2OwnedBytes::from_vec(
                        b"Internal Rust Core panic across ABI v2 FFI boundary".to_vec(),
                    ),
                };
            }
            status::ERR_PANIC
        }
    }
}

unsafe fn slice_as_utf8<'a>(slice: MacIdeaV2ByteSlice) -> Result<&'a str, DocHandleError> {
    if slice.len == 0 {
        return Ok("");
    }
    if slice.ptr.is_null() {
        return Err(DocHandleError::new(
            status::ERR_INVALID_ARG,
            "Null byte slice pointer with non-zero length",
        ));
    }
    let bytes = std::slice::from_raw_parts(slice.ptr, slice.len);
    std::str::from_utf8(bytes).map_err(|_| {
        DocHandleError::new(status::ERR_INVALID_UTF8, "Input bytes are not valid UTF-8")
    })
}

fn pack_line_edit_outcome(
    outcome: crate::editor::line_edit::LineEditOutcome,
) -> MacIdeaV2LineEditResult {
    if !outcome.applied {
        return MacIdeaV2LineEditResult::empty();
    }
    MacIdeaV2LineEditResult {
        flags: FLAG_APPLIED,
        reserved: 0,
        replaced_start_utf16: outcome.replaced_start.unwrap_or(0) as u64,
        replaced_len_utf16: outcome.replaced_length.unwrap_or(0) as u64,
        selection_start_utf16: outcome.selection_start.unwrap_or(0) as u64,
        selection_len_utf16: outcome.selection_length.unwrap_or(0) as u64,
        replacement_utf8: MacIdeaV2OwnedBytes::from_vec(
            outcome.text.unwrap_or_default().into_bytes(),
        ),
    }
}

/// Serializes `V2FoldRegion` items into a genuine `Vec<u8>` (alignment 1) matching the
/// exact native-endian C struct layout so `macidea_core_v2_free_bytes` frees cleanly.
fn pack_fold_regions_bytes(regions: &[V2FoldRegion]) -> Vec<u8> {
    let mut bytes = Vec::with_capacity(regions.len() * std::mem::size_of::<V2FoldRegion>());
    for region in regions {
        bytes.extend_from_slice(&region.start_line.to_ne_bytes());
        bytes.extend_from_slice(&region.end_line.to_ne_bytes());
        bytes.push(region.kind);
        bytes.push(region.flags);
        bytes.extend_from_slice(&region.reserved.to_ne_bytes());
    }
    bytes
}

/// Serializes `V2DiffHunk` items into a genuine `Vec<u8>` (alignment 1) matching the
/// exact native-endian C struct layout so `macidea_core_v2_free_bytes` frees cleanly.
fn pack_diff_hunks_bytes(hunks: &[V2DiffHunk]) -> Vec<u8> {
    let mut bytes = Vec::with_capacity(hunks.len() * std::mem::size_of::<V2DiffHunk>());
    for hunk in hunks {
        bytes.extend_from_slice(&hunk.old_start_line.to_ne_bytes());
        bytes.extend_from_slice(&hunk.old_line_count.to_ne_bytes());
        bytes.extend_from_slice(&hunk.new_start_line.to_ne_bytes());
        bytes.extend_from_slice(&hunk.new_line_count.to_ne_bytes());
        bytes.extend_from_slice(&hunk.text_byte_offset.to_ne_bytes());
        bytes.extend_from_slice(&hunk.text_byte_len.to_ne_bytes());
    }
    bytes
}
