#include "android_driver.h"

#include <android/log.h>
#include <errno.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define VITRO_LOG_TAG "VitroAndroid"

static JavaVM *g_vitro_jvm = NULL;
static vitro_android_driver_t *g_active_driver = NULL;

typedef struct vitro_android_batch_msg {
    uint8_t *buf;
    size_t len;
} vitro_android_batch_msg_t;

typedef struct vitro_android_op_ctx {
    vitro_android_driver_t *driver;
    JNIEnv *env;
} vitro_android_op_ctx_t;

typedef struct vitro_android_ext_methods {
    vitro_android_driver_t *driver;
    bool initialized;
    jmethodID on_update_prop_bytes;
    jmethodID on_canvas_fill_rect;
    jmethodID on_canvas_fill_rounded_rect;
    jmethodID on_canvas_stroke_rect;
    jmethodID on_canvas_fill_circle;
    jmethodID on_canvas_stroke_line;
    jmethodID on_canvas_clear;
} vitro_android_ext_methods_t;

static vitro_android_ext_methods_t g_ext_methods = {0};

static jmethodID vitro_find_optional_method(
    JNIEnv *env,
    jclass cls,
    const char *name,
    const char *sig
) {
    jmethodID mid = (*env)->GetMethodID(env, cls, name, sig);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        return NULL;
    }
    return mid;
}

static void vitro_ensure_ext_methods(vitro_android_driver_t *driver, JNIEnv *env) {
    if (driver == NULL || env == NULL || driver->host_bridge == NULL) {
        return;
    }
    if (g_ext_methods.initialized && g_ext_methods.driver == driver) {
        return;
    }
    memset(&g_ext_methods, 0, sizeof(g_ext_methods));
    g_ext_methods.driver = driver;
    g_ext_methods.initialized = true;

    jclass cls = (*env)->GetObjectClass(env, driver->host_bridge);
    if (cls == NULL) {
        return;
    }
    g_ext_methods.on_update_prop_bytes =
        vitro_find_optional_method(env, cls, "onUpdatePropBytes", "(ILjava/lang/String;[B)V");
    g_ext_methods.on_canvas_fill_rect =
        vitro_find_optional_method(env, cls, "onCanvasFillRect", "(IFFFFIIII)V");
    g_ext_methods.on_canvas_fill_rounded_rect =
        vitro_find_optional_method(env, cls, "onCanvasFillRoundedRect", "(IFFFFFIIII)V");
    g_ext_methods.on_canvas_stroke_rect =
        vitro_find_optional_method(env, cls, "onCanvasStrokeRect", "(IFFFFFIIII)V");
    g_ext_methods.on_canvas_fill_circle =
        vitro_find_optional_method(env, cls, "onCanvasFillCircle", "(IFFFIIII)V");
    g_ext_methods.on_canvas_stroke_line =
        vitro_find_optional_method(env, cls, "onCanvasStrokeLine", "(IFFFFFIIII)V");
    g_ext_methods.on_canvas_clear =
        vitro_find_optional_method(env, cls, "onCanvasClear", "(IIIII)V");
    (*env)->DeleteLocalRef(env, cls);
}

JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *reserved) {
    (void)reserved;
    g_vitro_jvm = vm;
    __android_log_print(ANDROID_LOG_INFO, VITRO_LOG_TAG, "JNI_OnLoad (ABI v%d)", VITRO_ABI_VERSION);
    return JNI_VERSION_1_6;
}

static JNIEnv *vitro_android_get_env(vitro_android_driver_t *driver, bool *did_attach) {
    *did_attach = false;
    JavaVM *vm = (driver != NULL && driver->jvm != NULL) ? driver->jvm : g_vitro_jvm;
    if (vm == NULL) {
        return NULL;
    }

    JNIEnv *env = NULL;
    jint rc = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
    if (rc == JNI_OK) {
        return env;
    }
    if (rc == JNI_EDETACHED) {
        if ((*vm)->AttachCurrentThread(vm, &env, NULL) == JNI_OK) {
            *did_attach = true;
            return env;
        }
    }
    return NULL;
}

static void vitro_android_release_env(vitro_android_driver_t *driver, bool did_attach) {
    if (!did_attach) {
        return;
    }
    JavaVM *vm = (driver != NULL && driver->jvm != NULL) ? driver->jvm : g_vitro_jvm;
    if (vm != NULL) {
        (*vm)->DetachCurrentThread(vm);
    }
}

static jstring vitro_new_jstring(JNIEnv *env, const char *data, size_t len) {
    if (data == NULL || len == 0) {
        return (*env)->NewStringUTF(env, "");
    }
    char *tmp = (char *)malloc(len + 1);
    if (tmp == NULL) {
        return (*env)->NewStringUTF(env, "");
    }
    memcpy(tmp, data, len);
    tmp[len] = '\0';
    jstring js = (*env)->NewStringUTF(env, tmp);
    free(tmp);
    return js;
}

static bool vitro_key_equals(const vitro_prop_t *prop, const char *lit) {
    size_t len = strlen(lit);
    return (prop->key_len == len && prop->key != NULL && memcmp(prop->key, lit, len) == 0);
}

static uint32_t vitro_read_u32_be(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static float vitro_read_f32_be(const uint8_t *p) {
    uint32_t bits = vitro_read_u32_be(p);
    float val = 0.0f;
    memcpy(&val, &bits, sizeof(val));
    return val;
}

static bool vitro_parse_hex_rgba_seg(const char *str, size_t len) {
    while (len > 0 && (*str == ' ' || *str == '\t')) {
        str++;
        len--;
    }
    while (len > 0 && (str[len - 1] == ' ' || str[len - 1] == '\t')) {
        len--;
    }
    if (len == 0 || str[0] != '#') {
        return false;
    }
    str++;
    len--;
    if (len != 6 && len != 8) {
        return false;
    }
    for (size_t i = 0; i < len; i++) {
        char c = str[i];
        bool ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
        if (!ok) {
            return false;
        }
    }
    return true;
}

static bool vitro_validate_linear_gradient(const char *data, size_t len) {
    if (data == NULL || len < 8 || strncmp(data, "linear:", 7) != 0) {
        return false;
    }
    char *tmp = (char *)malloc(len + 1);
    if (tmp == NULL) {
        return false;
    }
    memcpy(tmp, data, len);
    tmp[len] = '\0';

    const char *rest = tmp + 7;
    const char *colon = strchr(rest, ':');
    bool valid = false;
    if (colon != NULL && colon > rest) {
        char *end_ptr = NULL;
        double angle = strtod(rest, &end_ptr);
        if (end_ptr == colon && isfinite(angle)) {
            const char *p = colon + 1;
            size_t count = 0;
            valid = true;
            while (*p != '\0') {
                const char *comma = strchr(p, ',');
                size_t seg_len = (comma != NULL) ? (size_t)(comma - p) : strlen(p);
                if (!vitro_parse_hex_rgba_seg(p, seg_len)) {
                    valid = false;
                    break;
                }
                count++;
                if (comma == NULL) {
                    break;
                }
                p = comma + 1;
            }
            if (count < 2) {
                valid = false;
            }
        }
    }
    free(tmp);
    return valid;
}

static const char *vitro_map_sf_symbol_android(const char *sym, size_t len) {
    if (sym == NULL || len == 0) {
        return "";
    }
    static const struct {
        const char *sf;
        const char *android_name;
    } k_map[] = {
        {"magnifyingglass", "search"},
        {"plus.circle.fill", "add_circle"},
        {"plus.circle", "add_circle_outline"},
        {"plus", "add"},
        {"cpu", "memory"},
        {"checkmark.circle.fill", "check_circle"},
        {"checkmark.circle", "check_circle_outline"},
        {"checkmark", "check"},
        {"trash", "delete"},
        {"trash.fill", "delete"},
        {"gearshape", "settings"},
        {"gearshape.fill", "settings"},
        {"waveform.path.ecg", "monitor_heart"},
        {"tablecells", "grid_on"},
        {"slider.horizontal.3", "tune"},
        {"bolt.shield.fill", "security"},
        {"ladybug", "bug_report"},
        {"ladybug.fill", "bug_report"},
        {"xmark", "close"},
        {"xmark.circle.fill", "cancel"},
        {"chevron.right", "chevron_right"},
        {"chevron.left", "chevron_left"},
        {"chevron.down", "expand_more"},
        {"chevron.up", "expand_less"},
        {"arrow.clockwise", "refresh"},
        {"folder", "folder"},
        {"folder.fill", "folder"},
        {"doc.text", "description"},
        {"info.circle", "info"},
        {"exclamationmark.triangle.fill", "warning"},
    };
    for (size_t i = 0; i < sizeof(k_map) / sizeof(k_map[0]); i++) {
        if (strlen(k_map[i].sf) == len && memcmp(sym, k_map[i].sf, len) == 0) {
            return k_map[i].android_name;
        }
    }
    return NULL;
}

static void vitro_forward_prop_str(
    vitro_android_driver_t *driver,
    JNIEnv *env,
    uint32_t node_id,
    const char *key,
    const char *val_data,
    size_t val_len
) {
    if (driver->on_update_prop_string == NULL) {
        return;
    }
    jstring jkey = (*env)->NewStringUTF(env, key);
    jstring jval = vitro_new_jstring(env, val_data, val_len);
    (*env)->CallVoidMethod(
        env, driver->host_bridge, driver->on_update_prop_string,
        (jint)node_id, jkey, jval
    );
    (*env)->DeleteLocalRef(env, jval);
    (*env)->DeleteLocalRef(env, jkey);
}

static void vitro_forward_canvas_commands(
    vitro_android_driver_t *driver,
    JNIEnv *env,
    uint32_t node_id,
    jstring jkey,
    const uint8_t *bytes,
    size_t len
) {
    vitro_ensure_ext_methods(driver, env);

    /* Forward exact raw binary byte[] across JNI when supported by VitroHostBridge. */
    if (g_ext_methods.on_update_prop_bytes != NULL) {
        jsize jlen = (len <= (size_t)INT32_MAX) ? (jsize)len : 0;
        jbyteArray jarr = (*env)->NewByteArray(env, jlen);
        if (jarr != NULL) {
            if (jlen > 0 && bytes != NULL) {
                (*env)->SetByteArrayRegion(env, jarr, 0, jlen, (const jbyte *)bytes);
            }
            (*env)->CallVoidMethod(
                env, driver->host_bridge, g_ext_methods.on_update_prop_bytes,
                (jint)node_id, jkey, jarr
            );
            (*env)->DeleteLocalRef(env, jarr);
        }
    }

    if (bytes == NULL || len == 0) {
        return;
    }

    /* Decode and validate Big-Endian 2D Canvas opcodes 0x01..0x06 with strict bounds checks. */
    size_t pos = 0;
    while (pos < len) {
        uint8_t cmd = bytes[pos++];
        if (cmd == 0x01 && len - pos >= 20) {
            float x = vitro_read_f32_be(bytes + pos);
            float y = vitro_read_f32_be(bytes + pos + 4);
            float w = vitro_read_f32_be(bytes + pos + 8);
            float h = vitro_read_f32_be(bytes + pos + 12);
            if (isfinite(x) && isfinite(y) && isfinite(w) && isfinite(h) &&
                g_ext_methods.on_canvas_fill_rect != NULL) {
                (*env)->CallVoidMethod(
                    env, driver->host_bridge, g_ext_methods.on_canvas_fill_rect,
                    (jint)node_id, (jfloat)x, (jfloat)y, (jfloat)w, (jfloat)h,
                    (jint)bytes[pos + 16], (jint)bytes[pos + 17],
                    (jint)bytes[pos + 18], (jint)bytes[pos + 19]
                );
            }
            pos += 20;
        } else if (cmd == 0x02 && len - pos >= 24) {
            float x = vitro_read_f32_be(bytes + pos);
            float y = vitro_read_f32_be(bytes + pos + 4);
            float w = vitro_read_f32_be(bytes + pos + 8);
            float h = vitro_read_f32_be(bytes + pos + 12);
            float radius = vitro_read_f32_be(bytes + pos + 16);
            if (isfinite(x) && isfinite(y) && isfinite(w) && isfinite(h) && isfinite(radius) &&
                g_ext_methods.on_canvas_fill_rounded_rect != NULL) {
                (*env)->CallVoidMethod(
                    env, driver->host_bridge, g_ext_methods.on_canvas_fill_rounded_rect,
                    (jint)node_id, (jfloat)x, (jfloat)y, (jfloat)w, (jfloat)h, (jfloat)radius,
                    (jint)bytes[pos + 20], (jint)bytes[pos + 21],
                    (jint)bytes[pos + 22], (jint)bytes[pos + 23]
                );
            }
            pos += 24;
        } else if (cmd == 0x03 && len - pos >= 24) {
            float x = vitro_read_f32_be(bytes + pos);
            float y = vitro_read_f32_be(bytes + pos + 4);
            float w = vitro_read_f32_be(bytes + pos + 8);
            float h = vitro_read_f32_be(bytes + pos + 12);
            float lw = vitro_read_f32_be(bytes + pos + 16);
            if (isfinite(x) && isfinite(y) && isfinite(w) && isfinite(h) && isfinite(lw) &&
                g_ext_methods.on_canvas_stroke_rect != NULL) {
                (*env)->CallVoidMethod(
                    env, driver->host_bridge, g_ext_methods.on_canvas_stroke_rect,
                    (jint)node_id, (jfloat)x, (jfloat)y, (jfloat)w, (jfloat)h, (jfloat)lw,
                    (jint)bytes[pos + 20], (jint)bytes[pos + 21],
                    (jint)bytes[pos + 22], (jint)bytes[pos + 23]
                );
            }
            pos += 24;
        } else if (cmd == 0x04 && len - pos >= 16) {
            float cx = vitro_read_f32_be(bytes + pos);
            float cy = vitro_read_f32_be(bytes + pos + 4);
            float r = vitro_read_f32_be(bytes + pos + 8);
            if (isfinite(cx) && isfinite(cy) && isfinite(r) && r >= 0.0f &&
                g_ext_methods.on_canvas_fill_circle != NULL) {
                (*env)->CallVoidMethod(
                    env, driver->host_bridge, g_ext_methods.on_canvas_fill_circle,
                    (jint)node_id, (jfloat)cx, (jfloat)cy, (jfloat)r,
                    (jint)bytes[pos + 12], (jint)bytes[pos + 13],
                    (jint)bytes[pos + 14], (jint)bytes[pos + 15]
                );
            }
            pos += 16;
        } else if (cmd == 0x05 && len - pos >= 24) {
            float x1 = vitro_read_f32_be(bytes + pos);
            float y1 = vitro_read_f32_be(bytes + pos + 4);
            float x2 = vitro_read_f32_be(bytes + pos + 8);
            float y2 = vitro_read_f32_be(bytes + pos + 12);
            float lw = vitro_read_f32_be(bytes + pos + 16);
            if (isfinite(x1) && isfinite(y1) && isfinite(x2) && isfinite(y2) && isfinite(lw) &&
                g_ext_methods.on_canvas_stroke_line != NULL) {
                (*env)->CallVoidMethod(
                    env, driver->host_bridge, g_ext_methods.on_canvas_stroke_line,
                    (jint)node_id, (jfloat)x1, (jfloat)y1, (jfloat)x2, (jfloat)y2, (jfloat)lw,
                    (jint)bytes[pos + 20], (jint)bytes[pos + 21],
                    (jint)bytes[pos + 22], (jint)bytes[pos + 23]
                );
            }
            pos += 24;
        } else if (cmd == 0x06 && len - pos >= 4) {
            if (g_ext_methods.on_canvas_clear != NULL) {
                (*env)->CallVoidMethod(
                    env, driver->host_bridge, g_ext_methods.on_canvas_clear,
                    (jint)node_id,
                    (jint)bytes[pos], (jint)bytes[pos + 1],
                    (jint)bytes[pos + 2], (jint)bytes[pos + 3]
                );
            }
            pos += 4;
        } else {
            break;
        }
    }

    /* ASCII hex fallback for host bridges without onUpdatePropBytes/onCanvas*. */
    if (g_ext_methods.on_update_prop_bytes == NULL &&
        driver->on_update_prop_string != NULL &&
        pos > 0) {
        static const char k_hex[] = "0123456789abcdef";
        char *hex = (char *)malloc(pos * 2 + 1);
        if (hex != NULL) {
            for (size_t i = 0; i < pos; i++) {
                hex[i * 2] = k_hex[(bytes[i] >> 4) & 0x0FU];
                hex[i * 2 + 1] = k_hex[bytes[i] & 0x0FU];
            }
            hex[pos * 2] = '\0';
            vitro_forward_prop_str(driver, env, node_id, "commands_hex", hex, pos * 2);
            free(hex);
        }
    }
}

static void vitro_forward_prop(
    vitro_android_driver_t *driver,
    JNIEnv *env,
    uint32_t node_id,
    const vitro_prop_t *prop
) {
    if (driver->host_bridge == NULL || prop == NULL) {
        return;
    }
    jstring jkey = vitro_new_jstring(env, prop->key, prop->key_len);
    const vitro_val_t *val = &prop->value;

    /* Raw binary :canvas commands must never go through NewStringUTF. */
    if (vitro_key_equals(prop, "commands")) {
        if (val->type == VITRO_VAL_BINARY) {
            vitro_forward_canvas_commands(
                driver, env, node_id, jkey, val->as.binary_val.data, val->as.binary_val.len
            );
        } else if (val->type == VITRO_VAL_NIL) {
            vitro_forward_canvas_commands(driver, env, node_id, jkey, NULL, 0);
        }
        (*env)->DeleteLocalRef(env, jkey);
        return;
    }

    /* Normalize visual parity & accessibility props cleanly across JNI. */
    if (vitro_key_equals(prop, "background_gradient")) {
        if (val->type == VITRO_VAL_BINARY &&
            vitro_validate_linear_gradient(
                (const char *)val->as.binary_val.data, val->as.binary_val.len)) {
            vitro_forward_prop_str(
                driver, env, node_id, "background_gradient",
                (const char *)val->as.binary_val.data, val->as.binary_val.len
            );
        } else if (val->type == VITRO_VAL_NIL) {
            vitro_forward_prop_str(driver, env, node_id, "background_gradient", "", 0);
        }
        (*env)->DeleteLocalRef(env, jkey);
        return;
    }

    if (vitro_key_equals(prop, "symbol")) {
        const char *src = NULL;
        size_t slen = 0;
        if (val->type == VITRO_VAL_BINARY) {
            src = (const char *)val->as.binary_val.data;
            slen = val->as.binary_val.len;
        } else if (val->type == VITRO_VAL_ATOM) {
            src = val->as.atom_val.data;
            slen = val->as.atom_val.len;
        }
        vitro_forward_prop_str(driver, env, node_id, "symbol", src, slen);
        const char *mapped = vitro_map_sf_symbol_android(src, slen);
        if (mapped != NULL) {
            vitro_forward_prop_str(driver, env, node_id, "symbol_icon", mapped, strlen(mapped));
        }
        (*env)->DeleteLocalRef(env, jkey);
        return;
    }

    if (vitro_key_equals(prop, "animate_ms") || vitro_key_equals(prop, "letter_spacing")) {
        double num = 0.0;
        if (val->type == VITRO_VAL_FLOAT64) {
            num = isfinite(val->as.float64_val) ? val->as.float64_val : 0.0;
        } else if (val->type == VITRO_VAL_INT64) {
            num = (double)val->as.int64_val;
        }
        if (vitro_key_equals(prop, "animate_ms") && num < 0.0) {
            num = 0.0;
        }
        if (driver->on_update_prop_double != NULL) {
            (*env)->CallVoidMethod(
                env, driver->host_bridge, driver->on_update_prop_double,
                (jint)node_id, jkey, (jdouble)num
            );
        }
        (*env)->DeleteLocalRef(env, jkey);
        return;
    }

    if (vitro_key_equals(prop, "tabular_nums")) {
        bool b = (val->type == VITRO_VAL_BOOL) ? val->as.bool_val : false;
        if (driver->on_update_prop_bool != NULL) {
            (*env)->CallVoidMethod(
                env, driver->host_bridge, driver->on_update_prop_bool,
                (jint)node_id, jkey, (jboolean)(b ? JNI_TRUE : JNI_FALSE)
            );
        }
        (*env)->DeleteLocalRef(env, jkey);
        return;
    }

    if (vitro_key_equals(prop, "vibrancy") || vitro_key_equals(prop, "text_overflow") ||
        vitro_key_equals(prop, "a11y_label") || vitro_key_equals(prop, "a11y_role")) {
        if (val->type == VITRO_VAL_NIL && driver->on_update_prop_string != NULL) {
            jstring empty = (*env)->NewStringUTF(env, "");
            (*env)->CallVoidMethod(
                env, driver->host_bridge, driver->on_update_prop_string,
                (jint)node_id, jkey, empty
            );
            (*env)->DeleteLocalRef(env, empty);
            (*env)->DeleteLocalRef(env, jkey);
            return;
        }
    }

    if ((vitro_key_equals(prop, "symbol_color") || vitro_key_equals(prop, "focus_ring_color")) &&
        val->type == VITRO_VAL_NIL) {
        if (driver->on_update_prop_rgba != NULL) {
            (*env)->CallVoidMethod(
                env, driver->host_bridge, driver->on_update_prop_rgba,
                (jint)node_id, jkey, (jint)0, (jint)0, (jint)0, (jint)0
            );
        }
        (*env)->DeleteLocalRef(env, jkey);
        return;
    }

    switch (val->type) {
        case VITRO_VAL_BINARY:
            if (driver->on_update_prop_string != NULL) {
                jstring jval = vitro_new_jstring(
                    env,
                    (const char *)val->as.binary_val.data,
                    val->as.binary_val.len
                );
                (*env)->CallVoidMethod(
                    env, driver->host_bridge, driver->on_update_prop_string,
                    (jint)node_id, jkey, jval
                );
                (*env)->DeleteLocalRef(env, jval);
            }
            break;

        case VITRO_VAL_ATOM:
            if (driver->on_update_prop_string != NULL) {
                jstring jval = vitro_new_jstring(
                    env,
                    val->as.atom_val.data,
                    val->as.atom_val.len
                );
                (*env)->CallVoidMethod(
                    env, driver->host_bridge, driver->on_update_prop_string,
                    (jint)node_id, jkey, jval
                );
                (*env)->DeleteLocalRef(env, jval);
            }
            break;

        case VITRO_VAL_INT64:
            if (driver->on_update_prop_int != NULL) {
                (*env)->CallVoidMethod(
                    env, driver->host_bridge, driver->on_update_prop_int,
                    (jint)node_id, jkey, (jlong)val->as.int64_val
                );
            }
            break;

        case VITRO_VAL_FLOAT64:
            if (driver->on_update_prop_double != NULL) {
                (*env)->CallVoidMethod(
                    env, driver->host_bridge, driver->on_update_prop_double,
                    (jint)node_id, jkey, (jdouble)val->as.float64_val
                );
            }
            break;

        case VITRO_VAL_BOOL:
            if (driver->on_update_prop_bool != NULL) {
                (*env)->CallVoidMethod(
                    env, driver->host_bridge, driver->on_update_prop_bool,
                    (jint)node_id, jkey, (jboolean)(val->as.bool_val ? JNI_TRUE : JNI_FALSE)
                );
            }
            break;

        case VITRO_VAL_RGBA:
            if (driver->on_update_prop_rgba != NULL) {
                (*env)->CallVoidMethod(
                    env, driver->host_bridge, driver->on_update_prop_rgba,
                    (jint)node_id, jkey,
                    (jint)val->as.rgba_val.r,
                    (jint)val->as.rgba_val.g,
                    (jint)val->as.rgba_val.b,
                    (jint)val->as.rgba_val.a
                );
            }
            break;

        case VITRO_VAL_NIL:
        default:
            break;
    }

    (*env)->DeleteLocalRef(env, jkey);
}

static int vitro_android_op_cb(const vitro_op_t *op, void *userdata) {
    vitro_android_op_ctx_t *ctx = (vitro_android_op_ctx_t *)userdata;
    vitro_android_driver_t *d = ctx->driver;
    JNIEnv *env = ctx->env;

    if (d == NULL || env == NULL || d->host_bridge == NULL) {
        return VITRO_OK;
    }

    switch (op->type) {
        case VITRO_OP_CREATE_NODE:
            if (d->on_create_node != NULL) {
                (*env)->CallVoidMethod(
                    env, d->host_bridge, d->on_create_node,
                    (jint)op->as.create_node.node_id,
                    (jint)op->as.create_node.primitive
                );
            }
            break;

        case VITRO_OP_UPDATE_PROPS:
            for (uint16_t i = 0; i < op->as.update_props.prop_count; i++) {
                vitro_forward_prop(
                    d, env, op->as.update_props.node_id, &op->as.update_props.props[i]
                );
            }
            break;

        case VITRO_OP_SET_FRAME:
            if (d->on_set_frame != NULL) {
                (*env)->CallVoidMethod(
                    env, d->host_bridge, d->on_set_frame,
                    (jint)op->as.set_frame.node_id,
                    (jfloat)op->as.set_frame.x,
                    (jfloat)op->as.set_frame.y,
                    (jfloat)op->as.set_frame.w,
                    (jfloat)op->as.set_frame.h
                );
            }
            break;

        case VITRO_OP_INSERT_CHILD:
            if (d->on_insert_child != NULL) {
                (*env)->CallVoidMethod(
                    env, d->host_bridge, d->on_insert_child,
                    (jint)op->as.insert_child.parent_id,
                    (jint)op->as.insert_child.child_id,
                    (jint)op->as.insert_child.index
                );
            }
            break;

        case VITRO_OP_REMOVE_NODE:
            if (d->on_remove_node != NULL) {
                (*env)->CallVoidMethod(
                    env, d->host_bridge, d->on_remove_node,
                    (jint)op->as.remove_node.parent_id,
                    (jint)op->as.remove_node.child_id
                );
            }
            break;

        case VITRO_OP_DESTROY_NODE:
            if (d->on_destroy_node != NULL) {
                (*env)->CallVoidMethod(
                    env, d->host_bridge, d->on_destroy_node,
                    (jint)op->as.destroy_node.node_id
                );
            }
            break;

        case VITRO_OP_COMMIT_BATCH:
            if (d->on_commit_batch != NULL) {
                (*env)->CallVoidMethod(
                    env, d->host_bridge, d->on_commit_batch,
                    (jint)op->as.commit_batch.batch_id
                );
            }
            break;
    }

    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionDescribe(env);
        (*env)->ExceptionClear(env);
        return -100;
    }

    return VITRO_OK;
}

static int vitro_android_looper_cb(int fd, int events, void *data) {
    (void)events;
    vitro_android_driver_t *driver = (vitro_android_driver_t *)data;
    vitro_android_batch_msg_t msg;

    ssize_t n = read(fd, &msg, sizeof(msg));
    if (n == (ssize_t)sizeof(msg)) {
        if (msg.buf != NULL) {
            vitro_android_apply_batch(driver, msg.buf, msg.len);
            free(msg.buf);
        }
    }
    return 1;
}

int vitro_android_init(
    vitro_android_driver_t *driver,
    JNIEnv *env,
    jobject host_bridge,
    ALooper *main_looper,
    vitro_event_cb event_cb,
    void *userdata
) {
    if (driver == NULL || env == NULL || host_bridge == NULL) {
        return VITRO_ERR_NULL_ARG;
    }

    memset(driver, 0, sizeof(*driver));
    driver->pipe_fds[0] = -1;
    driver->pipe_fds[1] = -1;
    (*env)->GetJavaVM(env, &driver->jvm);
    driver->host_bridge = (*env)->NewGlobalRef(env, host_bridge);
    driver->main_looper = main_looper ? main_looper : ALooper_forThread();
    driver->event_cb = event_cb;
    driver->event_userdata = userdata;

    jclass cls = (*env)->GetObjectClass(env, host_bridge);
    if (cls != NULL) {
        driver->on_create_node = (*env)->GetMethodID(env, cls, "onCreateNode", "(II)V");
        driver->on_update_prop_string =
            (*env)->GetMethodID(env, cls, "onUpdatePropString", "(ILjava/lang/String;Ljava/lang/String;)V");
        driver->on_update_prop_int =
            (*env)->GetMethodID(env, cls, "onUpdatePropInt", "(ILjava/lang/String;J)V");
        driver->on_update_prop_double =
            (*env)->GetMethodID(env, cls, "onUpdatePropDouble", "(ILjava/lang/String;D)V");
        driver->on_update_prop_bool =
            (*env)->GetMethodID(env, cls, "onUpdatePropBool", "(ILjava/lang/String;Z)V");
        driver->on_update_prop_rgba =
            (*env)->GetMethodID(env, cls, "onUpdatePropRgba", "(ILjava/lang/String;IIII)V");
        driver->on_set_frame = (*env)->GetMethodID(env, cls, "onSetFrame", "(IFFFF)V");
        driver->on_insert_child = (*env)->GetMethodID(env, cls, "onInsertChild", "(III)V");
        driver->on_remove_node = (*env)->GetMethodID(env, cls, "onRemoveNode", "(II)V");
        driver->on_destroy_node = (*env)->GetMethodID(env, cls, "onDestroyNode", "(I)V");
        driver->on_commit_batch = (*env)->GetMethodID(env, cls, "onCommitBatch", "(I)V");
        (*env)->DeleteLocalRef(env, cls);
    }

    if (pipe(driver->pipe_fds) == 0 && driver->main_looper != NULL) {
        ALooper_acquire(driver->main_looper);
        ALooper_addFd(
            driver->main_looper,
            driver->pipe_fds[0],
            ALOOPER_POLL_CALLBACK,
            ALOOPER_EVENT_INPUT,
            vitro_android_looper_cb,
            driver
        );
    }

    g_active_driver = driver;
    return VITRO_OK;
}

void vitro_android_shutdown(vitro_android_driver_t *driver, JNIEnv *env) {
    if (driver == NULL) {
        return;
    }

    if (g_active_driver == driver) {
        g_active_driver = NULL;
    }
    if (g_ext_methods.driver == driver) {
        memset(&g_ext_methods, 0, sizeof(g_ext_methods));
    }

    if (driver->main_looper != NULL) {
        if (driver->pipe_fds[0] >= 0) {
            ALooper_removeFd(driver->main_looper, driver->pipe_fds[0]);
        }
        ALooper_release(driver->main_looper);
        driver->main_looper = NULL;
    }

    if (driver->pipe_fds[0] >= 0) {
        close(driver->pipe_fds[0]);
        driver->pipe_fds[0] = -1;
    }
    if (driver->pipe_fds[1] >= 0) {
        close(driver->pipe_fds[1]);
        driver->pipe_fds[1] = -1;
    }

    if (env != NULL && driver->host_bridge != NULL) {
        (*env)->DeleteGlobalRef(env, driver->host_bridge);
        driver->host_bridge = NULL;
    }
}

int vitro_android_apply_batch(
    vitro_android_driver_t *driver,
    const uint8_t *buf,
    size_t len
) {
    if (driver == NULL || buf == NULL) {
        return VITRO_ERR_NULL_ARG;
    }

    bool did_attach = false;
    JNIEnv *env = vitro_android_get_env(driver, &did_attach);
    if (env == NULL) {
        return VITRO_ERR_NULL_ARG;
    }

    vitro_android_op_ctx_t ctx = {.driver = driver, .env = env};
    int rc = vitro_protocol_decode_batch(buf, len, vitro_android_op_cb, &ctx);
    vitro_android_release_env(driver, did_attach);
    return rc;
}

int vitro_android_dispatch_batch_on_main_thread(
    vitro_android_driver_t *driver,
    const uint8_t *buf,
    size_t len
) {
    if (driver == NULL || buf == NULL) {
        return VITRO_ERR_NULL_ARG;
    }
    if (driver->pipe_fds[1] < 0) {
        return vitro_android_apply_batch(driver, buf, len);
    }

    uint8_t *copy = (uint8_t *)malloc(len);
    if (copy == NULL) {
        return VITRO_ERR_ALLOC;
    }
    memcpy(copy, buf, len);

    vitro_android_batch_msg_t msg = {.buf = copy, .len = len};
    ssize_t written = write(driver->pipe_fds[1], &msg, sizeof(msg));
    if (written != (ssize_t)sizeof(msg)) {
        free(copy);
        return -errno;
    }
    return VITRO_OK;
}

int vitro_android_handle_native_event(
    vitro_android_driver_t *driver,
    const vitro_event_t *ev
) {
    if (driver == NULL || ev == NULL) {
        return VITRO_ERR_NULL_ARG;
    }
    if (driver->event_cb != NULL) {
        driver->event_cb(ev, driver->event_userdata);
    }
    return VITRO_OK;
}

/* --- JNI Bridge Entry Points --- */

JNIEXPORT jint JNICALL
Java_dev_vitro_VitroHostBridge_nativeAbiVersion(JNIEnv *env, jobject thiz) {
    (void)env;
    (void)thiz;
    return VITRO_ABI_VERSION;
}

JNIEXPORT jint JNICALL
Java_dev_vitro_VitroHostBridge_nativeApplyBatch(JNIEnv *env, jobject thiz, jbyteArray batch) {
    (void)thiz;
    if (g_active_driver == NULL || batch == NULL) {
        return VITRO_ERR_NULL_ARG;
    }
    jsize len = (*env)->GetArrayLength(env, batch);
    jbyte *bytes = (*env)->GetByteArrayElements(env, batch, NULL);
    if (bytes == NULL) {
        return VITRO_ERR_ALLOC;
    }
    int rc = vitro_android_apply_batch(g_active_driver, (const uint8_t *)bytes, (size_t)len);
    (*env)->ReleaseByteArrayElements(env, batch, bytes, JNI_ABORT);
    return (jint)rc;
}

JNIEXPORT void JNICALL
Java_dev_vitro_VitroHostBridge_nativeEmitPointerEvent(
    JNIEnv *env,
    jobject thiz,
    jint type,
    jint node_id,
    jfloat x,
    jfloat y,
    jint button,
    jint modifiers
) {
    (void)env;
    (void)thiz;
    if (g_active_driver == NULL) {
        return;
    }
    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = (vitro_event_type_t)type;
    ev.node_id = (uint32_t)node_id;
    ev.as.pointer.x = (float)x;
    ev.as.pointer.y = (float)y;
    ev.as.pointer.button = (uint8_t)button;
    ev.as.pointer.modifiers = (uint8_t)modifiers;
    vitro_android_handle_native_event(g_active_driver, &ev);
}

JNIEXPORT void JNICALL
Java_dev_vitro_VitroHostBridge_nativeEmitTextChanged(
    JNIEnv *env,
    jobject thiz,
    jint node_id,
    jstring text
) {
    (void)thiz;
    if (g_active_driver == NULL || text == NULL) {
        return;
    }
    const char *utf8 = (*env)->GetStringUTFChars(env, text, NULL);
    jsize utf_len = (*env)->GetStringUTFLength(env, text);
    vitro_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = VITRO_EVENT_TEXT_CHANGED;
    ev.node_id = (uint32_t)node_id;
    ev.as.text_changed.text = utf8 ? utf8 : "";
    ev.as.text_changed.text_len = (uint32_t)(utf_len > 0 ? utf_len : 0);
    vitro_android_handle_native_event(g_active_driver, &ev);
    if (utf8 != NULL) {
        (*env)->ReleaseStringUTFChars(env, text, utf8);
    }
}

int vitro_measure_text_batch(
    const vitro_text_query_t *queries,
    size_t count,
    vitro_text_result_t *out_results
) {
    if (count == 0) {
        return VITRO_OK;
    }
    if (queries == NULL || out_results == NULL) {
        return VITRO_ERR_NULL_ARG;
    }

    for (size_t i = 0; i < count; i++) {
        const vitro_text_query_t *q = &queries[i];
        double font_size = (q->font_size > 0.0 && isfinite(q->font_size)) ? q->font_size : 14.0;
        double line_height = (q->line_height > 0.0 && isfinite(q->line_height)) ? q->line_height : 1.2;
        double advance = font_size * 0.56;
        double raw_width = (double)q->text_len * advance;

        uint32_t lines = 1;
        double width = raw_width;
        if (q->max_width > 0.0 && isfinite(q->max_width) && raw_width > q->max_width) {
            lines = (uint32_t)ceil(raw_width / q->max_width);
            width = q->max_width;
        }

        out_results[i].width = ceil(width);
        out_results[i].height = ceil((double)lines * font_size * line_height);
        out_results[i].baseline = font_size * 0.8;
        out_results[i].line_count = lines > 0 ? lines : 1;
    }

    return VITRO_OK;
}
