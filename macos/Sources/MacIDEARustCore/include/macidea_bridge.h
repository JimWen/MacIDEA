#ifndef MACIDEA_BRIDGE_H
#define MACIDEA_BRIDGE_H

#include <stdint.h>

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

#ifdef __cplusplus
}
#endif

#endif
