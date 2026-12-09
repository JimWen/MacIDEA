#ifndef MACIDEA_BRIDGE_H
#define MACIDEA_BRIDGE_H

#include <stdint.h>
#include "../../../../rust/macidea-core/include/macidea_core_v2.h"

#ifdef __cplusplus
extern "C" {
#endif

const char *macidea_bridge_version(void);
int32_t macidea_bridge_git_askpass(const char *prompt);
char *macidea_bridge_execute_json(const char *request);
char *macidea_bridge_execute_json_with_events(const char *request, void (*callback)(const char *, void *), void *context);
char *macidea_bridge_lsp_provider_catalog_json(const char *workspace_root);
int32_t macidea_bridge_cancel(const char *operation_id);
void macidea_bridge_free_string(char *value);
char *macidea_bridge_vdoc_open(const char *path);
char *macidea_bridge_vdoc_read_lines(uint64_t handle, uint64_t start_line, uint64_t line_count, uint64_t max_chars_per_line);
char *macidea_bridge_vdoc_find(uint64_t handle, const char *query, int32_t case_sensitive, uint64_t max_matches, uint64_t start_offset);
char *macidea_bridge_vdoc_edit(uint64_t handle, uint64_t start_byte, uint64_t end_byte, const char *replacement);
int32_t macidea_bridge_vdoc_close(uint64_t handle);

MacIdeaV2AbiInfo macidea_bridge_v2_abi_info(void);
void macidea_bridge_v2_free_bytes(MacIdeaV2OwnedBytes buf);
void macidea_bridge_v2_free_error(MacIdeaV2Error *err);
int32_t macidea_bridge_v2_stateless_line_edit(
    MacIdeaV2ByteSlice source_utf8,
    uint32_t operation_kind,
    uint64_t selection_start_utf16,
    uint64_t selection_len_utf16,
    MacIdeaV2ByteSlice comment_token_utf8,
    MacIdeaV2LineEditResult *out_result,
    MacIdeaV2Error *out_error);
int32_t macidea_bridge_v2_stateless_diff(
    MacIdeaV2ByteSlice old_utf8,
    MacIdeaV2ByteSlice new_utf8,
    uint32_t max_hunks,
    MacIdeaV2OwnedBytes *out_packed_hunks,
    MacIdeaV2OwnedBytes *out_hunk_text_blob,
    uint32_t *out_flags,
    MacIdeaV2Error *out_error);
int32_t macidea_bridge_v2_doc_open(
    MacIdeaV2ByteSlice initial_utf8,
    MacIdeaV2ByteSlice path_utf8,
    uint64_t *out_handle,
    uint64_t *out_revision,
    MacIdeaV2Error *out_error);
int32_t macidea_bridge_v2_doc_apply_edits(
    uint64_t handle,
    uint64_t expected_revision,
    const MacIdeaV2TextEdit *edits,
    size_t edit_count,
    uint64_t *out_new_revision,
    MacIdeaV2Error *out_error);
int32_t macidea_bridge_v2_doc_close(uint64_t handle);
int32_t macidea_bridge_v2_doc_line_edit(
    uint64_t handle,
    uint64_t expected_revision,
    uint32_t operation_kind,
    uint64_t selection_start_utf16,
    uint64_t selection_len_utf16,
    MacIdeaV2ByteSlice comment_token_utf8,
    MacIdeaV2LineEditResult *out_result,
    MacIdeaV2Error *out_error);
int32_t macidea_bridge_v2_doc_fold_regions(
    uint64_t handle,
    uint64_t expected_revision,
    uint32_t max_regions,
    MacIdeaV2OwnedBytes *out_packed_regions,
    uint32_t *out_flags,
    MacIdeaV2Error *out_error);
int32_t macidea_bridge_v2_doc_diff_against_base(
    uint64_t handle,
    uint64_t base_handle,
    uint32_t max_hunks,
    MacIdeaV2OwnedBytes *out_packed_hunks,
    MacIdeaV2OwnedBytes *out_hunk_text_blob,
    uint32_t *out_flags,
    MacIdeaV2Error *out_error);

#ifdef __cplusplus
}
#endif

#endif
