/*
 * vitro_plugin.c — Thread-safe native plugin registry implementation.
 */

#include "vitro_plugin.h"

#include <string.h>

#define VITRO_PLUGIN_NAME_MAX 128U

typedef struct vitro_plugin_entry {
    bool active;
    char name[VITRO_PLUGIN_NAME_MAX];
    vitro_plugin_handler_fn fn;
    void *userdata;
} vitro_plugin_entry_t;

static vitro_plugin_entry_t g_plugins[VITRO_MAX_PLUGINS];

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>

static CRITICAL_SECTION g_registry_lock;
static INIT_ONCE g_registry_init_once = INIT_ONCE_STATIC_INIT;

static BOOL CALLBACK vitro_plugin_init_lock_once(PINIT_ONCE once, PVOID param, PVOID *ctx) {
    (void)once;
    (void)param;
    (void)ctx;
    InitializeCriticalSection(&g_registry_lock);
    return TRUE;
}

static inline void vitro_registry_lock(void) {
    (void)InitOnceExecuteOnce(&g_registry_init_once, vitro_plugin_init_lock_once, NULL, NULL);
    EnterCriticalSection(&g_registry_lock);
}

static inline void vitro_registry_unlock(void) {
    LeaveCriticalSection(&g_registry_lock);
}
#else
#include <pthread.h>

static pthread_mutex_t g_registry_lock = PTHREAD_MUTEX_INITIALIZER;

static inline void vitro_registry_lock(void) {
    (void)pthread_mutex_lock(&g_registry_lock);
}

static inline void vitro_registry_unlock(void) {
    (void)pthread_mutex_unlock(&g_registry_lock);
}
#endif

/* Must be called with `g_registry_lock` held. */
static int find_plugin_slot(const char *plugin_name) {
    for (size_t i = 0U; i < (size_t)VITRO_MAX_PLUGINS; i++) {
        if (g_plugins[i].active && strcmp(g_plugins[i].name, plugin_name) == 0) {
            return (int)i;
        }
    }
    return -1;
}

int vitro_plugin_register(const char *plugin_name, vitro_plugin_handler_fn fn, void *userdata) {
    if (plugin_name == NULL || fn == NULL) {
        return VITRO_ERR_NULL_ARG;
    }

    size_t name_len = strlen(plugin_name);
    if (name_len == 0U || name_len >= VITRO_PLUGIN_NAME_MAX) {
        return VITRO_ERR_INVALID_ARG;
    }

    vitro_registry_lock();

    int slot = find_plugin_slot(plugin_name);
    if (slot >= 0) {
        g_plugins[slot].fn = fn;
        g_plugins[slot].userdata = userdata;
        vitro_registry_unlock();
        return VITRO_OK;
    }

    int free_slot = -1;
    for (size_t i = 0U; i < (size_t)VITRO_MAX_PLUGINS; i++) {
        if (!g_plugins[i].active) {
            free_slot = (int)i;
            break;
        }
    }

    if (free_slot < 0) {
        vitro_registry_unlock();
        return VITRO_ERR_BUFFER_TOO_SMALL;
    }

    g_plugins[free_slot].active = true;
    memcpy(g_plugins[free_slot].name, plugin_name, name_len + 1U);
    g_plugins[free_slot].fn = fn;
    g_plugins[free_slot].userdata = userdata;

    vitro_registry_unlock();
    return VITRO_OK;
}

int vitro_plugin_unregister(const char *plugin_name) {
    if (plugin_name == NULL) {
        return VITRO_ERR_NULL_ARG;
    }
    if (plugin_name[0] == '\0') {
        return VITRO_ERR_INVALID_ARG;
    }

    vitro_registry_lock();

    int slot = find_plugin_slot(plugin_name);
    if (slot < 0) {
        vitro_registry_unlock();
        return VITRO_ERR_NOT_FOUND;
    }

    memset(&g_plugins[slot], 0, sizeof(g_plugins[slot]));

    vitro_registry_unlock();
    return VITRO_OK;
}

int vitro_plugin_invoke(
    const char *plugin_name,
    const char *method,
    const uint8_t *args_buf,
    size_t args_len,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len
) {
    if (out_len != NULL) {
        *out_len = 0U;
    }
    if (plugin_name == NULL || method == NULL || out_len == NULL) {
        return VITRO_ERR_NULL_ARG;
    }
    if (plugin_name[0] == '\0' || method[0] == '\0') {
        return VITRO_ERR_INVALID_ARG;
    }
    if (args_buf == NULL && args_len > 0U) {
        return VITRO_ERR_NULL_ARG;
    }
    if (out_buf == NULL && out_cap > 0U) {
        return VITRO_ERR_NULL_ARG;
    }

    vitro_registry_lock();

    int slot = find_plugin_slot(plugin_name);
    if (slot < 0) {
        vitro_registry_unlock();
        return VITRO_ERR_NOT_FOUND;
    }

    vitro_plugin_handler_fn fn = g_plugins[slot].fn;
    void *userdata = g_plugins[slot].userdata;

    vitro_registry_unlock();

    return fn(method, args_buf, args_len, out_buf, out_cap, out_len, userdata);
}

size_t vitro_plugin_count(void) {
    size_t count = 0U;

    vitro_registry_lock();
    for (size_t i = 0U; i < (size_t)VITRO_MAX_PLUGINS; i++) {
        if (g_plugins[i].active) {
            count++;
        }
    }
    vitro_registry_unlock();

    return count;
}

void vitro_plugin_reset(void) {
    vitro_registry_lock();
    memset(g_plugins, 0, sizeof(g_plugins));
    vitro_registry_unlock();
}
