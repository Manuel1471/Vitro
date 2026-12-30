#ifndef VITRO_ANDROID_DRIVER_H
#define VITRO_ANDROID_DRIVER_H

#include <android/looper.h>
#include <jni.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "../vitro_driver.h"
#include "../vitro_protocol.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct vitro_android_driver {
    JavaVM *jvm;
    jobject host_bridge;
    ALooper *main_looper;
    int pipe_fds[2];
    vitro_event_cb event_cb;
    void *event_userdata;
    jmethodID on_create_node;
    jmethodID on_update_prop_string;
    jmethodID on_update_prop_int;
    jmethodID on_update_prop_double;
    jmethodID on_update_prop_bool;
    jmethodID on_update_prop_rgba;
    jmethodID on_set_frame;
    jmethodID on_insert_child;
    jmethodID on_remove_node;
    jmethodID on_destroy_node;
    jmethodID on_commit_batch;
} vitro_android_driver_t;

JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *reserved);

int vitro_android_init(
    vitro_android_driver_t *driver,
    JNIEnv *env,
    jobject host_bridge,
    ALooper *main_looper,
    vitro_event_cb event_cb,
    void *userdata
);

void vitro_android_shutdown(vitro_android_driver_t *driver, JNIEnv *env);

int vitro_android_apply_batch(
    vitro_android_driver_t *driver,
    const uint8_t *buf,
    size_t len
);

int vitro_android_dispatch_batch_on_main_thread(
    vitro_android_driver_t *driver,
    const uint8_t *buf,
    size_t len
);

int vitro_android_handle_native_event(
    vitro_android_driver_t *driver,
    const vitro_event_t *ev
);

#ifdef __cplusplus
}
#endif

#endif /* VITRO_ANDROID_DRIVER_H */
