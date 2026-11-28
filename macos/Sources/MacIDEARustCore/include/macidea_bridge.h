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

#ifdef __cplusplus
}
#endif

#endif
