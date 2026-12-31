/*
 * vitro_plugin.h — Native C plugin registry ABI for Vitro.
 *
 * Threading model: All registry operations (`vitro_plugin_register`, `vitro_plugin_unregister`,
 * `vitro_plugin_invoke`, `vitro_plugin_count`, `vitro_plugin_reset`) are thread-safe, serialized
 * with a pthread mutex on Unix or a CRITICAL_SECTION on Windows. The registry mutex is released
 * before invoking a plugin's handler callback so handlers may safely re-enter the registry.
 *
 * Memory ownership: `plugin_name` is copied into the registry on registration. `args_buf` and
 * `out_buf` are caller-owned buffers borrowed for the duration of `vitro_plugin_invoke`.
 */

#ifndef VITRO_PLUGIN_H
#define VITRO_PLUGIN_H

#include "vitro_protocol.h"

#ifdef __cplusplus
extern "C" {
#endif

#define VITRO_PLUGIN_ABI_VERSION 1
#define VITRO_MAX_PLUGINS 64

#define VITRO_ERR_NOT_FOUND (-20)
#define VITRO_ERR_INVALID_ARG (-21)

/*
 * Native plugin invocation callback.
 *
 * Implementations read `args_len` bytes from `args_buf` (which may be NULL when `args_len == 0`)
 * and write up to `out_cap` bytes into `out_buf`, setting `*out_len` to the number of bytes
 * written. If `out_cap` is smaller than the required output size, implementations should set
 * `*out_len` to the required byte count and return `VITRO_ERR_BUFFER_TOO_SMALL`.
 */
typedef int (*vitro_plugin_handler_fn)(
    const char *method,
    const uint8_t *args_buf,
    size_t args_len,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len,
    void *userdata
);

/*
 * Registers or replaces a plugin handler under `plugin_name`.
 * Returns VITRO_OK on success, VITRO_ERR_NULL_ARG if `plugin_name` or `fn` is NULL,
 * VITRO_ERR_INVALID_ARG if `plugin_name` is empty or exceeds the maximum name length,
 * or VITRO_ERR_BUFFER_TOO_SMALL if the registry already holds VITRO_MAX_PLUGINS entries.
 */
int vitro_plugin_register(const char *plugin_name, vitro_plugin_handler_fn fn, void *userdata);

/*
 * Removes the plugin registered under `plugin_name`.
 * Returns VITRO_OK on success, VITRO_ERR_NULL_ARG if `plugin_name` is NULL,
 * VITRO_ERR_INVALID_ARG if `plugin_name` is empty, or VITRO_ERR_NOT_FOUND if absent.
 */
int vitro_plugin_unregister(const char *plugin_name);

/*
 * Invokes `method` on the plugin registered under `plugin_name`.
 * Sets `*out_len = 0` before dispatching (when `out_len` is non-NULL).
 * Returns VITRO_OK on success, VITRO_ERR_NOT_FOUND if `plugin_name` is not registered,
 * VITRO_ERR_NULL_ARG / VITRO_ERR_INVALID_ARG on invalid arguments, or the handler's return code.
 */
int vitro_plugin_invoke(
    const char *plugin_name,
    const char *method,
    const uint8_t *args_buf,
    size_t args_len,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len
);

/* Returns the number of currently registered plugins. */
size_t vitro_plugin_count(void);

/* Clears all entries from the plugin registry. */
void vitro_plugin_reset(void);

#ifdef __cplusplus
}
#endif

#endif /* VITRO_PLUGIN_H */
