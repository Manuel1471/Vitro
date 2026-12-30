#ifndef VITRO_WINDOWS_WIN32_DRIVER_H
#define VITRO_WINDOWS_WIN32_DRIVER_H

#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif

#include <windows.h>
#include <stddef.h>
#include <stdint.h>

#include "../vitro_driver.h"
#include "../vitro_protocol.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct vitro_win32_driver vitro_win32_driver_t;

void vitro_win32_enable_dpi_awareness(void);

vitro_win32_driver_t *vitro_win32_driver_new(
    HINSTANCE hinstance,
    vitro_event_cb callback,
    void *userdata
);

void vitro_win32_driver_free(vitro_win32_driver_t *driver);

int vitro_win32_apply_batch(
    vitro_win32_driver_t *driver,
    const uint8_t *buf,
    size_t len
);

#ifdef __cplusplus
}
#endif

#endif /* VITRO_WINDOWS_WIN32_DRIVER_H */
