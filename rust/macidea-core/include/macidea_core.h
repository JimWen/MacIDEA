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

#ifdef __cplusplus
}
#endif

#endif
