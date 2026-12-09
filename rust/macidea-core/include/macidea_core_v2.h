#ifndef MACIDEA_CORE_V2_H
#define MACIDEA_CORE_V2_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define MACIDEA_CORE_V2_ABI_MAJOR 2u
#define MACIDEA_CORE_V2_ABI_MINOR 0u

/* Capability bitmask returned by macidea_core_v2_abi_info */
#define MACIDEA_V2_CAP_STATELESS_BIN    (1ULL << 0)
#define MACIDEA_V2_CAP_DOC_HANDLE       (1ULL << 1)
#define MACIDEA_V2_CAP_INCREMENTAL_DIFF (1ULL << 2)

/* Result flags (bitmask) */
#define MACIDEA_V2_FLAG_NONE       0u
#define MACIDEA_V2_FLAG_APPLIED    (1u << 0)
#define MACIDEA_V2_FLAG_TRUNCATED  (1u << 1)

typedef enum MacIdeaV2Status {
    MACIDEA_V2_OK                 = 0,
    MACIDEA_V2_ERR_INVALID_ARG    = 1,
    MACIDEA_V2_ERR_INVALID_UTF8   = 2,
    MACIDEA_V2_ERR_UNKNOWN_HANDLE = 3,
    MACIDEA_V2_ERR_STALE_REVISION = 4,
    MACIDEA_V2_ERR_OUT_OF_RANGE   = 5,
    MACIDEA_V2_ERR_CANCELLED      = 6,
    MACIDEA_V2_ERR_LIMIT_EXCEEDED = 7,
    MACIDEA_V2_ERR_PANIC          = 255
} MacIdeaV2Status;

typedef struct MacIdeaV2AbiInfo {
    uint32_t abi_major;
    uint32_t abi_minor;
    uint64_t capability_flags;
    uint32_t max_open_handles;
    uint32_t reserved;
} MacIdeaV2AbiInfo;

typedef struct MacIdeaV2ByteSlice {
    const uint8_t *ptr;
    size_t len;
} MacIdeaV2ByteSlice;

typedef struct MacIdeaV2OwnedBytes {
    uint8_t *ptr;
    size_t len;
    size_t cap;
} MacIdeaV2OwnedBytes;

typedef struct MacIdeaV2Error {
    int32_t status;
    uint32_t reserved;
    MacIdeaV2OwnedBytes message;
} MacIdeaV2Error;

typedef struct MacIdeaV2TextEdit {
    uint64_t start_utf16;
    uint64_t end_utf16;
    MacIdeaV2ByteSlice utf8_text;
} MacIdeaV2TextEdit;

typedef struct MacIdeaV2LineEditResult {
    uint32_t flags;
    uint32_t reserved;
    uint64_t replaced_start_utf16;
    uint64_t replaced_len_utf16;
    uint64_t selection_start_utf16;
    uint64_t selection_len_utf16;
    MacIdeaV2OwnedBytes replacement_utf8;
} MacIdeaV2LineEditResult;

typedef struct MacIdeaV2FoldRegion {
    uint32_t start_line;
    uint32_t end_line;
    uint8_t kind;
    uint8_t flags;
    uint16_t reserved;
} MacIdeaV2FoldRegion;

typedef struct MacIdeaV2DiffHunk {
    uint32_t old_start_line;
    uint32_t old_line_count;
    uint32_t new_start_line;
    uint32_t new_line_count;
    uint32_t text_byte_offset;
    uint32_t text_byte_len;
} MacIdeaV2DiffHunk;

/* 1. Version & capability negotiation (lock-free, never allocates) */
MacIdeaV2AbiInfo macidea_core_v2_abi_info(void);

/* 2. Memory ownership release (NULL/len==0/cap==0 are safe no-ops) */
void macidea_core_v2_free_bytes(MacIdeaV2OwnedBytes buf);
void macidea_core_v2_free_error(MacIdeaV2Error *err);

/* 3. Phase 2A stateless binary APIs (zero JSON escaping, compact delta output) */
int32_t macidea_core_v2_stateless_line_edit(
    MacIdeaV2ByteSlice source_utf8,
    uint32_t operation_kind,
    uint64_t selection_start_utf16,
    uint64_t selection_len_utf16,
    MacIdeaV2ByteSlice comment_token_utf8,
    MacIdeaV2LineEditResult *out_result,
    MacIdeaV2Error *out_error);

int32_t macidea_core_v2_stateless_diff(
    MacIdeaV2ByteSlice old_utf8,
    MacIdeaV2ByteSlice new_utf8,
    uint32_t max_hunks,
    MacIdeaV2OwnedBytes *out_packed_hunks,
    MacIdeaV2OwnedBytes *out_hunk_text_blob,
    uint32_t *out_flags,
    MacIdeaV2Error *out_error);

/* 4. Phase 2B stateful document handle lifecycle (thread-safe registry, RwLock per handle) */
int32_t macidea_core_v2_doc_open(
    MacIdeaV2ByteSlice initial_utf8,
    MacIdeaV2ByteSlice path_utf8,
    uint64_t *out_handle,
    uint64_t *out_revision,
    MacIdeaV2Error *out_error);

int32_t macidea_core_v2_doc_apply_edits(
    uint64_t handle,
    uint64_t expected_revision,
    const MacIdeaV2TextEdit *edits,
    size_t edit_count,
    uint64_t *out_new_revision,
    MacIdeaV2Error *out_error);

int32_t macidea_core_v2_doc_close(uint64_t handle);

/* 5. Phase 2B O(log N + delta) operations on warm document handle */
int32_t macidea_core_v2_doc_line_edit(
    uint64_t handle,
    uint64_t expected_revision,
    uint32_t operation_kind,
    uint64_t selection_start_utf16,
    uint64_t selection_len_utf16,
    MacIdeaV2ByteSlice comment_token_utf8,
    MacIdeaV2LineEditResult *out_result,
    MacIdeaV2Error *out_error);

int32_t macidea_core_v2_doc_fold_regions(
    uint64_t handle,
    uint64_t expected_revision,
    uint32_t max_regions,
    MacIdeaV2OwnedBytes *out_packed_regions,
    uint32_t *out_flags,
    MacIdeaV2Error *out_error);

int32_t macidea_core_v2_doc_diff_against_base(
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
