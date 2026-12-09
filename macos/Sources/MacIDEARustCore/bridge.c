#include "include/macidea_bridge.h"
#include "../../../rust/macidea-core/include/macidea_core.h"
#include <stddef.h>

__attribute__((weak)) const char *macidea_core_version(void) {
    return "unlinked";
}

__attribute__((weak)) char *macidea_core_execute_json(const char *request) {
    (void)request;
    return NULL;
}

__attribute__((weak)) char *macidea_core_lsp_provider_catalog_json(const char *workspace_root) {
    (void)workspace_root;
    return NULL;
}

__attribute__((weak)) int32_t macidea_core_cancel(const char *operation_id) {
    (void)operation_id;
    return 0;
}

__attribute__((weak)) void macidea_core_free_string(char *value) {
    (void)value;
}

const char *macidea_bridge_version(void) {
    return macidea_core_version();
}

char *macidea_bridge_execute_json(const char *request) {
    return macidea_core_execute_json(request);
}

char *macidea_bridge_lsp_provider_catalog_json(const char *workspace_root) {
    return macidea_core_lsp_provider_catalog_json(workspace_root);
}

int32_t macidea_bridge_cancel(const char *operation_id) {
    return macidea_core_cancel(operation_id);
}

void macidea_bridge_free_string(char *value) {
    macidea_core_free_string(value);
}

__attribute__((weak)) char *macidea_core_execute_json_with_events(const char *request, void (*callback)(const char *, void *), void *context) {
    (void)callback;
    (void)context;
    return macidea_core_execute_json(request);
}

char *macidea_bridge_execute_json_with_events(const char *request, void (*callback)(const char *, void *), void *context) {
    return macidea_core_execute_json_with_events(request, callback, context);
}

__attribute__((weak)) int32_t macidea_core_git_askpass(const char *prompt) {
    (void)prompt;
    return 1;
}
int32_t macidea_bridge_git_askpass(const char *prompt) {
    return macidea_core_git_askpass(prompt);
}

__attribute__((weak)) char *macidea_vdoc_open(const char *path) {
    (void)path;
    return NULL;
}

__attribute__((weak)) char *macidea_vdoc_read_lines(uint64_t handle, uint64_t start_line, uint64_t line_count, uint64_t max_chars_per_line) {
    (void)handle; (void)start_line; (void)line_count; (void)max_chars_per_line;
    return NULL;
}

__attribute__((weak)) char *macidea_vdoc_find(uint64_t handle, const char *query, int32_t case_sensitive, uint64_t max_matches, uint64_t start_offset) {
    (void)handle; (void)query; (void)case_sensitive; (void)max_matches; (void)start_offset;
    return NULL;
}

__attribute__((weak)) char *macidea_vdoc_edit(uint64_t handle, uint64_t start_byte, uint64_t end_byte, const char *replacement) {
    (void)handle; (void)start_byte; (void)end_byte; (void)replacement;
    return NULL;
}

__attribute__((weak)) int32_t macidea_vdoc_close(uint64_t handle) {
    (void)handle;
    return 0;
}

char *macidea_bridge_vdoc_open(const char *path) {
    return macidea_vdoc_open(path);
}

char *macidea_bridge_vdoc_read_lines(uint64_t handle, uint64_t start_line, uint64_t line_count, uint64_t max_chars_per_line) {
    return macidea_vdoc_read_lines(handle, start_line, line_count, max_chars_per_line);
}

char *macidea_bridge_vdoc_find(uint64_t handle, const char *query, int32_t case_sensitive, uint64_t max_matches, uint64_t start_offset) {
    return macidea_vdoc_find(handle, query, case_sensitive, max_matches, start_offset);
}

char *macidea_bridge_vdoc_edit(uint64_t handle, uint64_t start_byte, uint64_t end_byte, const char *replacement) {
    return macidea_vdoc_edit(handle, start_byte, end_byte, replacement);
}

int32_t macidea_bridge_vdoc_close(uint64_t handle) {
    return macidea_vdoc_close(handle);
}

__attribute__((weak)) MacIdeaV2AbiInfo macidea_core_v2_abi_info(void) {
    MacIdeaV2AbiInfo info = {0, 0, 0, 0, 0};
    return info;
}

__attribute__((weak)) void macidea_core_v2_free_bytes(MacIdeaV2OwnedBytes buf) {
    (void)buf;
}

__attribute__((weak)) void macidea_core_v2_free_error(MacIdeaV2Error *err) {
    (void)err;
}

__attribute__((weak)) int32_t macidea_core_v2_stateless_line_edit(
    MacIdeaV2ByteSlice source_utf8,
    uint32_t operation_kind,
    uint64_t selection_start_utf16,
    uint64_t selection_len_utf16,
    MacIdeaV2ByteSlice comment_token_utf8,
    MacIdeaV2LineEditResult *out_result,
    MacIdeaV2Error *out_error
) {
    (void)source_utf8; (void)operation_kind; (void)selection_start_utf16;
    (void)selection_len_utf16; (void)comment_token_utf8; (void)out_result; (void)out_error;
    return MACIDEA_V2_ERR_INVALID_ARG;
}

__attribute__((weak)) int32_t macidea_core_v2_stateless_diff(
    MacIdeaV2ByteSlice old_utf8,
    MacIdeaV2ByteSlice new_utf8,
    uint32_t max_hunks,
    MacIdeaV2OwnedBytes *out_packed_hunks,
    MacIdeaV2OwnedBytes *out_hunk_text_blob,
    uint32_t *out_flags,
    MacIdeaV2Error *out_error
) {
    (void)old_utf8; (void)new_utf8; (void)max_hunks;
    (void)out_packed_hunks; (void)out_hunk_text_blob; (void)out_flags; (void)out_error;
    return MACIDEA_V2_ERR_INVALID_ARG;
}

__attribute__((weak)) int32_t macidea_core_v2_doc_open(
    MacIdeaV2ByteSlice initial_utf8,
    MacIdeaV2ByteSlice path_utf8,
    uint64_t *out_handle,
    uint64_t *out_revision,
    MacIdeaV2Error *out_error
) {
    (void)initial_utf8; (void)path_utf8; (void)out_handle; (void)out_revision; (void)out_error;
    return MACIDEA_V2_ERR_INVALID_ARG;
}

__attribute__((weak)) int32_t macidea_core_v2_doc_apply_edits(
    uint64_t handle,
    uint64_t expected_revision,
    const MacIdeaV2TextEdit *edits,
    size_t edit_count,
    uint64_t *out_new_revision,
    MacIdeaV2Error *out_error
) {
    (void)handle; (void)expected_revision; (void)edits;
    (void)edit_count; (void)out_new_revision; (void)out_error;
    return MACIDEA_V2_ERR_INVALID_ARG;
}

__attribute__((weak)) int32_t macidea_core_v2_doc_close(uint64_t handle) {
    (void)handle;
    return MACIDEA_V2_ERR_UNKNOWN_HANDLE;
}

__attribute__((weak)) int32_t macidea_core_v2_doc_line_edit(
    uint64_t handle,
    uint64_t expected_revision,
    uint32_t operation_kind,
    uint64_t selection_start_utf16,
    uint64_t selection_len_utf16,
    MacIdeaV2ByteSlice comment_token_utf8,
    MacIdeaV2LineEditResult *out_result,
    MacIdeaV2Error *out_error
) {
    (void)handle; (void)expected_revision; (void)operation_kind; (void)selection_start_utf16;
    (void)selection_len_utf16; (void)comment_token_utf8; (void)out_result; (void)out_error;
    return MACIDEA_V2_ERR_INVALID_ARG;
}

__attribute__((weak)) int32_t macidea_core_v2_doc_fold_regions(
    uint64_t handle,
    uint64_t expected_revision,
    uint32_t max_regions,
    MacIdeaV2OwnedBytes *out_packed_regions,
    uint32_t *out_flags,
    MacIdeaV2Error *out_error
) {
    (void)handle; (void)expected_revision; (void)max_regions;
    (void)out_packed_regions; (void)out_flags; (void)out_error;
    return MACIDEA_V2_ERR_INVALID_ARG;
}

__attribute__((weak)) int32_t macidea_core_v2_doc_diff_against_base(
    uint64_t handle,
    uint64_t base_handle,
    uint32_t max_hunks,
    MacIdeaV2OwnedBytes *out_packed_hunks,
    MacIdeaV2OwnedBytes *out_hunk_text_blob,
    uint32_t *out_flags,
    MacIdeaV2Error *out_error
) {
    (void)handle; (void)base_handle; (void)max_hunks;
    (void)out_packed_hunks; (void)out_hunk_text_blob; (void)out_flags; (void)out_error;
    return MACIDEA_V2_ERR_INVALID_ARG;
}

MacIdeaV2AbiInfo macidea_bridge_v2_abi_info(void) {
    return macidea_core_v2_abi_info();
}

void macidea_bridge_v2_free_bytes(MacIdeaV2OwnedBytes buf) {
    macidea_core_v2_free_bytes(buf);
}

void macidea_bridge_v2_free_error(MacIdeaV2Error *err) {
    macidea_core_v2_free_error(err);
}

int32_t macidea_bridge_v2_stateless_line_edit(
    MacIdeaV2ByteSlice source_utf8,
    uint32_t operation_kind,
    uint64_t selection_start_utf16,
    uint64_t selection_len_utf16,
    MacIdeaV2ByteSlice comment_token_utf8,
    MacIdeaV2LineEditResult *out_result,
    MacIdeaV2Error *out_error
) {
    return macidea_core_v2_stateless_line_edit(
        source_utf8, operation_kind, selection_start_utf16,
        selection_len_utf16, comment_token_utf8, out_result, out_error
    );
}

int32_t macidea_bridge_v2_stateless_diff(
    MacIdeaV2ByteSlice old_utf8,
    MacIdeaV2ByteSlice new_utf8,
    uint32_t max_hunks,
    MacIdeaV2OwnedBytes *out_packed_hunks,
    MacIdeaV2OwnedBytes *out_hunk_text_blob,
    uint32_t *out_flags,
    MacIdeaV2Error *out_error
) {
    return macidea_core_v2_stateless_diff(
        old_utf8, new_utf8, max_hunks,
        out_packed_hunks, out_hunk_text_blob, out_flags, out_error
    );
}

int32_t macidea_bridge_v2_doc_open(
    MacIdeaV2ByteSlice initial_utf8,
    MacIdeaV2ByteSlice path_utf8,
    uint64_t *out_handle,
    uint64_t *out_revision,
    MacIdeaV2Error *out_error
) {
    return macidea_core_v2_doc_open(initial_utf8, path_utf8, out_handle, out_revision, out_error);
}

int32_t macidea_bridge_v2_doc_apply_edits(
    uint64_t handle,
    uint64_t expected_revision,
    const MacIdeaV2TextEdit *edits,
    size_t edit_count,
    uint64_t *out_new_revision,
    MacIdeaV2Error *out_error
) {
    return macidea_core_v2_doc_apply_edits(
        handle, expected_revision, edits, edit_count, out_new_revision, out_error
    );
}

int32_t macidea_bridge_v2_doc_close(uint64_t handle) {
    return macidea_core_v2_doc_close(handle);
}

int32_t macidea_bridge_v2_doc_line_edit(
    uint64_t handle,
    uint64_t expected_revision,
    uint32_t operation_kind,
    uint64_t selection_start_utf16,
    uint64_t selection_len_utf16,
    MacIdeaV2ByteSlice comment_token_utf8,
    MacIdeaV2LineEditResult *out_result,
    MacIdeaV2Error *out_error
) {
    return macidea_core_v2_doc_line_edit(
        handle, expected_revision, operation_kind, selection_start_utf16,
        selection_len_utf16, comment_token_utf8, out_result, out_error
    );
}

int32_t macidea_bridge_v2_doc_fold_regions(
    uint64_t handle,
    uint64_t expected_revision,
    uint32_t max_regions,
    MacIdeaV2OwnedBytes *out_packed_regions,
    uint32_t *out_flags,
    MacIdeaV2Error *out_error
) {
    return macidea_core_v2_doc_fold_regions(
        handle, expected_revision, max_regions, out_packed_regions, out_flags, out_error
    );
}

int32_t macidea_bridge_v2_doc_diff_against_base(
    uint64_t handle,
    uint64_t base_handle,
    uint32_t max_hunks,
    MacIdeaV2OwnedBytes *out_packed_hunks,
    MacIdeaV2OwnedBytes *out_hunk_text_blob,
    uint32_t *out_flags,
    MacIdeaV2Error *out_error
) {
    return macidea_core_v2_doc_diff_against_base(
        handle, base_handle, max_hunks, out_packed_hunks, out_hunk_text_blob, out_flags, out_error
    );
}
