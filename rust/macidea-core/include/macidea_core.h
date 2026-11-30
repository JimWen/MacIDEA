#ifndef MACIDEA_CORE_PUBLIC_H
#define MACIDEA_CORE_PUBLIC_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

const char *macidea_core_version(void);
int32_t macidea_core_git_askpass(const char *prompt);
char *macidea_core_execute_json(const char *request);
char *macidea_core_execute_json_with_events(const char *request, void (*callback)(const char *, void *), void *context);
char *macidea_core_lsp_provider_catalog_json(const char *workspace_root);
int32_t macidea_core_cancel(const char *operation_id);
void macidea_core_free_string(char *value);
char *macidea_vdoc_open(const char *path);
char *macidea_vdoc_read_lines(uint64_t handle, uint64_t start_line, uint64_t line_count, uint64_t max_chars_per_line);
char *macidea_vdoc_find(uint64_t handle, const char *query, int32_t case_sensitive, uint64_t max_matches, uint64_t start_offset);
char *macidea_vdoc_edit(uint64_t handle, uint64_t start_byte, uint64_t end_byte, const char *replacement);
int32_t macidea_vdoc_close(uint64_t handle);

#ifdef __cplusplus
}
#endif

#endif
