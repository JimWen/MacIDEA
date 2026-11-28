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
