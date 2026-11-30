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
