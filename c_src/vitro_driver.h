/*
 * vitro_driver.h — Shared C ABI between the Elixir runtime, NIFs, protocol codec, and native drivers.
 *
 * Threading model: Defines pure data types and entry points; thread safety depends on the call site
 * (`vitro_measure_text_batch` is safe from any BEAM scheduler thread, while UI op callbacks run on
 * the platform UI main thread).
 *
 * Memory ownership: All pointer slices inside `vitro_prop_t`, `vitro_val_t`, `vitro_event_t`, and
 * `vitro_text_query_t` are borrowed views valid only for the synchronous callback or call duration.
 */

#ifndef VITRO_DRIVER_H
#define VITRO_DRIVER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define VITRO_ABI_VERSION 1

typedef enum vitro_primitive {
    VITRO_PRIM_WINDOW = 1,
    VITRO_PRIM_VIEW = 2,
    VITRO_PRIM_TEXT = 3,
    VITRO_PRIM_TEXT_INPUT = 4,
    VITRO_PRIM_IMAGE = 5,
    VITRO_PRIM_SCROLL_VIEW = 6,
    VITRO_PRIM_CANVAS = 7
} vitro_primitive_t;

typedef enum vitro_val_type {
    VITRO_VAL_NIL = 0,
    VITRO_VAL_BOOL = 1,
    VITRO_VAL_INT64 = 2,
    VITRO_VAL_FLOAT64 = 3,
    VITRO_VAL_BINARY = 4,
    VITRO_VAL_ATOM = 5,
    VITRO_VAL_RGBA = 6
} vitro_val_type_t;

typedef struct vitro_rgba {
    uint8_t r;
    uint8_t g;
    uint8_t b;
    uint8_t a;
} vitro_rgba_t;

typedef struct vitro_val {
    vitro_val_type_t type;
    union {
        bool bool_val;
        int64_t int64_val;
        double float64_val;
        struct {
            const uint8_t *data;
            uint32_t len;
        } binary_val;
        struct {
            const char *data;
            uint16_t len;
        } atom_val;
        vitro_rgba_t rgba_val;
    } as;
} vitro_val_t;

typedef struct vitro_prop {
    const char *key;
    uint16_t key_len;
    vitro_val_t value;
} vitro_prop_t;

typedef enum vitro_op_type {
    VITRO_OP_CREATE_NODE = 0x01,
    VITRO_OP_UPDATE_PROPS = 0x02,
    VITRO_OP_SET_FRAME = 0x03,
    VITRO_OP_INSERT_CHILD = 0x04,
    VITRO_OP_REMOVE_NODE = 0x05,
    VITRO_OP_DESTROY_NODE = 0x06,
    VITRO_OP_COMMIT_BATCH = 0x07
} vitro_op_type_t;

typedef struct vitro_op {
    vitro_op_type_t type;
    union {
        struct {
            uint32_t node_id;
            vitro_primitive_t primitive;
        } create_node;
        struct {
            uint32_t node_id;
            uint16_t prop_count;
            const vitro_prop_t *props;
        } update_props;
        struct {
            uint32_t node_id;
            float x;
            float y;
            float w;
            float h;
        } set_frame;
        struct {
            uint32_t parent_id;
            uint32_t child_id;
            uint32_t index;
        } insert_child;
        struct {
            uint32_t parent_id;
            uint32_t child_id;
        } remove_node;
        struct {
            uint32_t node_id;
        } destroy_node;
        struct {
            uint32_t batch_id;
        } commit_batch;
    } as;
} vitro_op_t;

typedef enum vitro_event_type {
    VITRO_EVENT_POINTER_DOWN = 0x81,
    VITRO_EVENT_POINTER_UP = 0x82,
    VITRO_EVENT_POINTER_MOVE = 0x83,
    VITRO_EVENT_KEY_DOWN = 0x84,
    VITRO_EVENT_KEY_UP = 0x85,
    VITRO_EVENT_TEXT_CHANGED = 0x86,
    VITRO_EVENT_FOCUS_CHANGED = 0x87,
    VITRO_EVENT_SCROLL = 0x88,
    VITRO_EVENT_WINDOW_RESIZE = 0x89,
    VITRO_EVENT_WINDOW_CLOSE = 0x8A
} vitro_event_type_t;

enum vitro_pointer_button {
    VITRO_BUTTON_NONE = 0,
    VITRO_BUTTON_PRIMARY = 1,
    VITRO_BUTTON_SECONDARY = 2,
    VITRO_BUTTON_MIDDLE = 3
};

enum vitro_modifier_mask {
    VITRO_MOD_SHIFT = 0x01,
    VITRO_MOD_CTRL = 0x02,
    VITRO_MOD_ALT = 0x04,
    VITRO_MOD_SUPER = 0x08
};

typedef struct vitro_event {
    vitro_event_type_t type;
    uint32_t node_id;
    union {
        struct {
            float x;
            float y;
            uint8_t button;
            uint8_t modifiers;
        } pointer;
        struct {
            uint32_t key_code;
            uint8_t modifiers;
            const char *text;
            uint16_t text_len;
        } key;
        struct {
            const char *text;
            uint32_t text_len;
        } text_changed;
        struct {
            bool focused;
        } focus_changed;
        struct {
            float scroll_x;
            float scroll_y;
        } scroll;
        struct {
            float width;
            float height;
        } window_resize;
    } as;
} vitro_event_t;

enum vitro_font_weight {
    VITRO_FONT_WEIGHT_REGULAR = 0,
    VITRO_FONT_WEIGHT_BOLD = 1,
    VITRO_FONT_WEIGHT_MEDIUM = 2,
    VITRO_FONT_WEIGHT_LIGHT = 3,
    VITRO_FONT_WEIGHT_SEMIBOLD = 4
};

typedef struct vitro_text_query {
    const char *text;
    size_t text_len;
    const char *font_family;
    size_t font_family_len;
    double font_size;
    uint8_t font_weight;
    double max_width; /* < 0 means :infinity */
    double line_height;
} vitro_text_query_t;

typedef struct vitro_text_result {
    double width;
    double height;
    double baseline;
    uint32_t line_count;
} vitro_text_result_t;

typedef int (*vitro_op_cb)(const vitro_op_t *op, void *userdata);
typedef void (*vitro_event_cb)(const vitro_event_t *event, void *userdata);

int vitro_measure_text_batch(
    const vitro_text_query_t *queries,
    size_t count,
    vitro_text_result_t *out_results
);

#ifdef __cplusplus
}
#endif

#endif /* VITRO_DRIVER_H */
