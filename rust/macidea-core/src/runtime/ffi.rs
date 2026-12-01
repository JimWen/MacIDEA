//! Ownership-safe C ABI wrappers for the JSON command and cancellation APIs.

use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::PathBuf;

/// Returns a pointer to the static, NUL-terminated Core ABI version.
///
/// The pointer remains valid for the lifetime of the process and must not be
/// passed to [`macidea_core_free_string`].
#[no_mangle]
pub extern "C" fn macidea_core_version() -> *const c_char {
    static VERSION: &[u8] = concat!(env!("CARGO_PKG_VERSION"), "\0").as_bytes();
    VERSION.as_ptr().cast()
}

/// Executes one JSON request through the stable C ABI.
///
/// The returned string is owned by the caller and must be released exactly
/// once with [`macidea_core_free_string`].
///
/// # Safety
///
/// `request` must be null or point to a readable, NUL-terminated byte string
/// for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_execute_json(request: *const c_char) -> *mut c_char {
    if request.is_null() {
        return response_pointer(
            r#"{"id":null,"ok":false,"error":{"code":"invalid_request","message":"Request pointer is null"}}"#,
        );
    }
    let response = match catch_unwind(AssertUnwindSafe(|| {
        let request = CStr::from_ptr(request).to_string_lossy();
        crate::execute_json(&request)
    })) {
        Ok(value) => value,
        Err(_) => {
            r#"{"id":null,"ok":false,"error":{"code":"unknown","message":"Internal Rust Core panic across FFI boundary"}}"#
                .to_string()
        }
    };
    response_pointer(&response)
}

/// Loads the merged language-provider catalog for an optional workspace root.
///
/// The returned string is owned by the caller and must be released exactly
/// once with [`macidea_core_free_string`].
///
/// # Safety
///
/// `workspace_root` must be null or point to a readable, NUL-terminated byte
/// string for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_lsp_provider_catalog_json(
    workspace_root: *const c_char,
) -> *mut c_char {
    let response = match catch_unwind(AssertUnwindSafe(|| {
        let root = if workspace_root.is_null() {
            None
        } else {
            let value = CStr::from_ptr(workspace_root).to_string_lossy();
            if value.trim().is_empty() {
                None
            } else {
                Some(PathBuf::from(value.as_ref()))
            }
        };
        crate::lsp::provider_catalog_json(root.as_deref())
    })) {
        Ok(value) => value,
        Err(_) => r#"{"version":2,"origin":"builtin","providers":[],"diagnostics":[]}"#.to_string(),
    };
    response_pointer(&response)
}

/// Requests cooperative cancellation of an in-flight operation. The call is
/// thread-safe and returns 1 when an active operation was found.
///
/// # Safety
///
/// `operation_id` must be null or point to a readable, NUL-terminated byte
/// string for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_cancel(operation_id: *const c_char) -> i32 {
    if operation_id.is_null() {
        return 0;
    }
    catch_unwind(AssertUnwindSafe(|| {
        let operation_id = CStr::from_ptr(operation_id).to_string_lossy();
        crate::cancel_operation(&operation_id) as i32
    }))
    .unwrap_or(0)
}

/// Releases a string returned by a Core C ABI function.
///
/// # Safety
///
/// `value` must be null or a pointer returned by this library that has not
/// already been freed. Static pointers such as [`macidea_core_version`] are not
/// owned strings and must not be passed here.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_free_string(value: *mut c_char) {
    if !value.is_null() {
        drop(CString::from_raw(value));
    }
}

fn response_pointer(value: &str) -> *mut c_char {
    CString::new(value)
        .unwrap_or_else(|_| CString::new("{\"id\":null,\"ok\":false}").expect("fallback is valid"))
        .into_raw()
}

/// Executes JSON with request-scoped Git diagnostic callbacks. Each event string
/// is borrowed only during the callback; the response uses the normal ownership.
///
/// # Safety
///
/// `request` follows `macidea_core_execute_json`'s contract. `callback` must not
/// unwind, and `context` must remain valid until this synchronous call returns.
/// Callbacks run serially on the calling thread and must copy retained strings.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_execute_json_with_events(
    request: *const c_char,
    callback: Option<unsafe extern "C" fn(*const c_char, *mut std::ffi::c_void)>,
    context: *mut std::ffi::c_void,
) -> *mut c_char {
    let Some(callback) = callback else {
        return macidea_core_execute_json(request);
    };
    if request.is_null() {
        return macidea_core_execute_json(request);
    }
    let response = match catch_unwind(AssertUnwindSafe(|| {
        let request = CStr::from_ptr(request).to_string_lossy();
        // The callback is scoped to this synchronous call, never a worker thread.
        let context_address = context as usize;
        let sink = std::sync::Arc::new(move |event: &str| {
            if let Ok(event) = CString::new(event) {
                callback(event.as_ptr(), context_address as *mut std::ffi::c_void);
            }
        });
        crate::execute_json_with_events(&request, sink)
    })) {
        Ok(value) => value,
        Err(_) => {
            r#"{"id":null,"ok":false,"error":{"code":"unknown","message":"Internal Rust Core panic across FFI boundary"}}"#
                .to_string()
        }
    };
    response_pointer(&response)
}

/// Runs the native authentication helper without initializing the application.
///
/// # Safety
/// `prompt` must be a readable NUL-terminated string for this synchronous call.
#[no_mangle]
pub unsafe extern "C" fn macidea_core_git_askpass(prompt: *const c_char) -> i32 {
    if prompt.is_null() {
        return 1;
    }
    catch_unwind(AssertUnwindSafe(|| {
        crate::git_askpass_main(&CStr::from_ptr(prompt).to_string_lossy())
    }))
    .unwrap_or(1)
}

/// Opens a regular file in the virtualized large-file engine and returns a JSON
/// payload with `{ok, data | error}`.
///
/// The returned string must be released once with [`macidea_core_free_string`].
///
/// # Safety
/// `path` must be null or a readable NUL-terminated UTF-8 path string.
#[no_mangle]
pub unsafe extern "C" fn macidea_vdoc_open(path: *const c_char) -> *mut c_char {
    if path.is_null() {
        return response_pointer(r#"{"ok":false,"error":"Path pointer is null"}"#);
    }
    let response = match catch_unwind(AssertUnwindSafe(|| {
        let raw = CStr::from_ptr(path).to_string_lossy();
        match crate::editor::virtual_document::open_document(std::path::Path::new(raw.as_ref())) {
            Ok(info) => serde_json::json!({ "ok": true, "data": info }).to_string(),
            Err(message) => serde_json::json!({ "ok": false, "error": message }).to_string(),
        }
    })) {
        Ok(value) => value,
        Err(_) => r#"{"ok":false,"error":"Internal panic in macidea_vdoc_open"}"#.to_string(),
    };
    response_pointer(&response)
}

/// Reads a bounded range of lines from an open virtualized document handle.
///
/// The returned string must be released once with [`macidea_core_free_string`].
///
/// # Safety
/// Safe to invoke with any `u64` handle; unknown handles return an error JSON.
#[no_mangle]
pub extern "C" fn macidea_vdoc_read_lines(
    handle: u64,
    start_line: u64,
    line_count: u64,
    max_chars_per_line: u64,
) -> *mut c_char {
    let response =
        match catch_unwind(AssertUnwindSafe(
            || match crate::editor::virtual_document::read_lines(
                handle,
                start_line,
                line_count,
                max_chars_per_line,
            ) {
                Ok(page) => serde_json::json!({ "ok": true, "data": page }).to_string(),
                Err(message) => serde_json::json!({ "ok": false, "error": message }).to_string(),
            },
        )) {
            Ok(value) => value,
            Err(_) => {
                r#"{"ok":false,"error":"Internal panic in macidea_vdoc_read_lines"}"#.to_string()
            }
        };
    response_pointer(&response)
}

/// Runs a streaming `memchr` search over an open virtualized document handle.
///
/// The returned string must be released once with [`macidea_core_free_string`].
///
/// # Safety
/// `query` must be null or a readable NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn macidea_vdoc_find(
    handle: u64,
    query: *const c_char,
    case_sensitive: i32,
    max_matches: u64,
    start_offset: u64,
) -> *mut c_char {
    if query.is_null() {
        return response_pointer(r#"{"ok":false,"error":"Query pointer is null"}"#);
    }
    let response = match catch_unwind(AssertUnwindSafe(|| {
        let query_str = CStr::from_ptr(query).to_string_lossy();
        match crate::editor::virtual_document::find_in_document(
            handle,
            &query_str,
            case_sensitive != 0,
            max_matches,
            start_offset,
        ) {
            Ok(result) => serde_json::json!({ "ok": true, "data": result }).to_string(),
            Err(message) => serde_json::json!({ "ok": false, "error": message }).to_string(),
        }
    })) {
        Ok(value) => value,
        Err(_) => r#"{"ok":false,"error":"Internal panic in macidea_vdoc_find"}"#.to_string(),
    };
    response_pointer(&response)
}

/// Applies a byte-range edit on an open virtualized document handle, upgrading
/// the mapping lazily into a `ropey::Rope`.
///
/// The returned string must be released once with [`macidea_core_free_string`].
///
/// # Safety
/// `replacement` must be null or a readable NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn macidea_vdoc_edit(
    handle: u64,
    start_byte: u64,
    end_byte: u64,
    replacement: *const c_char,
) -> *mut c_char {
    if replacement.is_null() {
        return response_pointer(r#"{"ok":false,"error":"Replacement pointer is null"}"#);
    }
    let response = match catch_unwind(AssertUnwindSafe(|| {
        let text = CStr::from_ptr(replacement).to_string_lossy();
        match crate::editor::virtual_document::edit_byte_range(handle, start_byte, end_byte, &text)
        {
            Ok(line_count) => {
                serde_json::json!({ "ok": true, "data": { "lineCount": line_count } }).to_string()
            }
            Err(message) => serde_json::json!({ "ok": false, "error": message }).to_string(),
        }
    })) {
        Ok(value) => value,
        Err(_) => r#"{"ok":false,"error":"Internal panic in macidea_vdoc_edit"}"#.to_string(),
    };
    response_pointer(&response)
}

/// Closes an open virtualized document handle, releasing its memory map.
///
/// # Safety
/// Safe to invoke with any `u64` handle; returns 1 if removed, 0 otherwise.
#[no_mangle]
pub extern "C" fn macidea_vdoc_close(handle: u64) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        crate::editor::virtual_document::close_document(handle) as i32
    }))
    .unwrap_or(0)
}
