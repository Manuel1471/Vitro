#ifndef VITRO_LINUX_GTK4_DRIVER_H
#define VITRO_LINUX_GTK4_DRIVER_H

#include <gtk/gtk.h>
#include <stddef.h>
#include <stdint.h>

#include "../vitro_driver.h"
#include "../vitro_protocol.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct vitro_gtk4_driver vitro_gtk4_driver_t;

vitro_gtk4_driver_t *vitro_gtk4_driver_new(
    vitro_event_cb callback,
    void *userdata
);

void vitro_gtk4_driver_free(vitro_gtk4_driver_t *driver);

int vitro_gtk4_apply_batch(
    vitro_gtk4_driver_t *driver,
    const uint8_t *buf,
    size_t len
);

#ifdef __cplusplus
}
#endif

#endif /* VITRO_LINUX_GTK4_DRIVER_H */
