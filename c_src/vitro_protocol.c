/*
 * vitro_protocol.c — Big-Endian binary wire codec for Vitro v1 mutation batches and native events.
 *
 * Threading model: Stateless and reentrant; safe to call concurrently from any thread provided
 * caller-supplied input/output buffers do not alias.
 *
 * Memory ownership: Zero-copy batch decoding. String, atom, and binary slices in `vitro_op_t` and
 * `vitro_prop_t` point directly into the caller's input `buf` and are valid only during `cb`.
 */

#include "vitro_protocol.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define VITRO_STACK_PROPS_CAP 64U

typedef struct vitro_cursor {
    const uint8_t *ptr;
    size_t remaining;
} vitro_cursor_t;

static inline bool read_u8(vitro_cursor_t *c, uint8_t *out) {
    if (c->remaining < 1U) {
        return false;
    }
    *out = c->ptr[0];
    c->ptr += 1U;
    c->remaining -= 1U;
    return true;
}

static inline bool read_u16(vitro_cursor_t *c, uint16_t *out) {
    if (c->remaining < 2U) {
        return false;
    }
    *out = ((uint16_t)c->ptr[0] << 8) | (uint16_t)c->ptr[1];
    c->ptr += 2U;
    c->remaining -= 2U;
    return true;
}

static inline bool read_u32(vitro_cursor_t *c, uint32_t *out) {
    if (c->remaining < 4U) {
        return false;
    }
    *out = ((uint32_t)c->ptr[0] << 24) |
           ((uint32_t)c->ptr[1] << 16) |
           ((uint32_t)c->ptr[2] << 8) |
           (uint32_t)c->ptr[3];
    c->ptr += 4U;
    c->remaining -= 4U;
    return true;
}

static inline bool read_i64(vitro_cursor_t *c, int64_t *out) {
    if (c->remaining < 8U) {
        return false;
    }
    uint64_t u = ((uint64_t)c->ptr[0] << 56) |
                 ((uint64_t)c->ptr[1] << 48) |
                 ((uint64_t)c->ptr[2] << 40) |
                 ((uint64_t)c->ptr[3] << 32) |
                 ((uint64_t)c->ptr[4] << 24) |
                 ((uint64_t)c->ptr[5] << 16) |
                 ((uint64_t)c->ptr[6] << 8) |
                 (uint64_t)c->ptr[7];
    /* memcpy avoids strict-aliasing / unaligned-access UB when reinterpreting wire bits. */
    memcpy(out, &u, sizeof(*out));
    c->ptr += 8U;
    c->remaining -= 8U;
    return true;
}

static inline bool read_f32_bits(vitro_cursor_t *c, float *out) {
    uint32_t u = 0;
    if (!read_u32(c, &u)) {
        return false;
    }
    memcpy(out, &u, sizeof(*out));
    return true;
}

static inline bool read_f64_bits(vitro_cursor_t *c, double *out) {
    if (c->remaining < 8U) {
        return false;
    }
    uint64_t u = ((uint64_t)c->ptr[0] << 56) |
                 ((uint64_t)c->ptr[1] << 48) |
                 ((uint64_t)c->ptr[2] << 40) |
                 ((uint64_t)c->ptr[3] << 32) |
                 ((uint64_t)c->ptr[4] << 24) |
                 ((uint64_t)c->ptr[5] << 16) |
                 ((uint64_t)c->ptr[6] << 8) |
                 (uint64_t)c->ptr[7];
    memcpy(out, &u, sizeof(*out));
    c->ptr += 8U;
    c->remaining -= 8U;
    return true;
}

static inline bool read_bytes(vitro_cursor_t *c, size_t n, const uint8_t **out_ptr) {
    /* Compare n against c->remaining directly rather than c->ptr + n to avoid pointer overflow. */
    if (n > c->remaining) {
        return false;
    }
    /* Zero-copy slice into caller's frame; return non-NULL sentinel for empty slices. */
    *out_ptr = (n > 0U) ? c->ptr : (const uint8_t *)"";
    c->ptr += n;
    c->remaining -= n;
    return true;
}

static inline void write_u8(uint8_t *dst, uint8_t val) {
    dst[0] = val;
}

static inline void write_u16(uint8_t *dst, uint16_t val) {
    dst[0] = (uint8_t)((val >> 8) & 0xFFU);
    dst[1] = (uint8_t)(val & 0xFFU);
}

static inline void write_u32(uint8_t *dst, uint32_t val) {
    dst[0] = (uint8_t)((val >> 24) & 0xFFU);
    dst[1] = (uint8_t)((val >> 16) & 0xFFU);
    dst[2] = (uint8_t)((val >> 8) & 0xFFU);
    dst[3] = (uint8_t)(val & 0xFFU);
}

static inline void write_f32(uint8_t *dst, float val) {
    uint32_t u = 0;
    memcpy(&u, &val, sizeof(u));
    write_u32(dst, u);
}

static int decode_prop_value(vitro_cursor_t *c, uint8_t val_type, vitro_val_t *out_val) {
    switch (val_type) {
    case VITRO_VAL_NIL:
        out_val->type = VITRO_VAL_NIL;
        return VITRO_OK;

    case VITRO_VAL_BOOL: {
        uint8_t b = 0;
        if (!read_u8(c, &b)) {
            return VITRO_ERR_TRUNCATED;
        }
        if (b > 1U) {
            return VITRO_ERR_INVALID_BOOL;
        }
        out_val->type = VITRO_VAL_BOOL;
        out_val->as.bool_val = (b == 1U);
        return VITRO_OK;
    }

    case VITRO_VAL_INT64: {
        int64_t v = 0;
        if (!read_i64(c, &v)) {
            return VITRO_ERR_TRUNCATED;
        }
        out_val->type = VITRO_VAL_INT64;
        out_val->as.int64_val = v;
        return VITRO_OK;
    }

    case VITRO_VAL_FLOAT64: {
        double d = 0.0;
        if (!read_f64_bits(c, &d)) {
            return VITRO_ERR_TRUNCATED;
        }
        if (!isfinite(d)) {
            return VITRO_ERR_INVALID_FLOAT;
        }
        out_val->type = VITRO_VAL_FLOAT64;
        out_val->as.float64_val = d;
        return VITRO_OK;
    }

    case VITRO_VAL_BINARY: {
        uint32_t blen = 0;
        const uint8_t *bptr = NULL;
        if (!read_u32(c, &blen)) {
            return VITRO_ERR_TRUNCATED;
        }
        if (!read_bytes(c, (size_t)blen, &bptr)) {
            return VITRO_ERR_TRUNCATED;
        }
        out_val->type = VITRO_VAL_BINARY;
        out_val->as.binary_val.data = bptr;
        out_val->as.binary_val.len = blen;
        return VITRO_OK;
    }

    case VITRO_VAL_ATOM: {
        uint16_t alen = 0;
        const uint8_t *aptr = NULL;
        if (!read_u16(c, &alen)) {
            return VITRO_ERR_TRUNCATED;
        }
        if (!read_bytes(c, (size_t)alen, &aptr)) {
            return VITRO_ERR_TRUNCATED;
        }
        out_val->type = VITRO_VAL_ATOM;
        out_val->as.atom_val.data = (const char *)aptr;
        out_val->as.atom_val.len = alen;
        return VITRO_OK;
    }

    case VITRO_VAL_RGBA: {
        const uint8_t *rgba = NULL;
        if (!read_bytes(c, 4U, &rgba)) {
            return VITRO_ERR_TRUNCATED;
        }
        out_val->type = VITRO_VAL_RGBA;
        out_val->as.rgba_val.r = rgba[0];
        out_val->as.rgba_val.g = rgba[1];
        out_val->as.rgba_val.b = rgba[2];
        out_val->as.rgba_val.a = rgba[3];
        return VITRO_OK;
    }

    default:
        return VITRO_ERR_UNKNOWN_VAL_TYPE;
    }
}

static int decode_update_props(
    vitro_cursor_t *c,
    vitro_op_cb cb,
    void *userdata
) {
    uint32_t node_id = 0;
    uint16_t prop_count = 0;

    if (!read_u32(c, &node_id) || !read_u16(c, &prop_count)) {
        return VITRO_ERR_TRUNCATED;
    }

    /* Each property entry requires at least key_len (2) + val_type (1) = 3 bytes; reject
     * impossible counts before allocating, and keep typical prop lists on the stack. */
    if ((size_t)prop_count * 3U > c->remaining) {
        return VITRO_ERR_TRUNCATED;
    }

    vitro_prop_t stack_props[VITRO_STACK_PROPS_CAP];
    vitro_prop_t *heap_props = NULL;
    vitro_prop_t *props = NULL;

    if (prop_count > 0U) {
        if (prop_count <= VITRO_STACK_PROPS_CAP) {
            props = stack_props;
        } else {
            heap_props = (vitro_prop_t *)malloc((size_t)prop_count * sizeof(vitro_prop_t));
            if (heap_props == NULL) {
                return VITRO_ERR_ALLOC;
            }
            props = heap_props;
        }
    }

    int rc = VITRO_OK;
    for (uint16_t i = 0; i < prop_count; i++) {
        uint16_t key_len = 0;
        const uint8_t *key_ptr = NULL;
        uint8_t val_type = 0;

        if (!read_u16(c, &key_len)) {
            rc = VITRO_ERR_TRUNCATED;
            goto cleanup;
        }
        if (!read_bytes(c, (size_t)key_len, &key_ptr)) {
            rc = VITRO_ERR_TRUNCATED;
            goto cleanup;
        }
        if (!read_u8(c, &val_type)) {
            rc = VITRO_ERR_TRUNCATED;
            goto cleanup;
        }

        props[i].key = (const char *)key_ptr;
        props[i].key_len = key_len;
        rc = decode_prop_value(c, val_type, &props[i].value);
        if (rc != VITRO_OK) {
            goto cleanup;
        }
    }

    if (cb != NULL) {
        vitro_op_t op;
        op.type = VITRO_OP_UPDATE_PROPS;
        op.as.update_props.node_id = node_id;
        op.as.update_props.prop_count = prop_count;
        op.as.update_props.props = props;
        rc = cb(&op, userdata);
    }

cleanup:
    free(heap_props);
    return rc;
}

int vitro_protocol_decode_batch(
    const uint8_t *buf,
    size_t len,
    vitro_op_cb cb,
    void *userdata
) {
    if (buf == NULL) {
        return VITRO_ERR_NULL_ARG;
    }

    /* Framing: 3-byte magic "VTR" + 1-byte version + 4-byte Big-Endian op_count. */
    if (len < VITRO_PROTOCOL_HEADER_SIZE) {
        return VITRO_ERR_TRUNCATED;
    }

    if (buf[0] != VITRO_PROTOCOL_MAGIC_0 ||
        buf[1] != VITRO_PROTOCOL_MAGIC_1 ||
        buf[2] != VITRO_PROTOCOL_MAGIC_2) {
        return VITRO_ERR_INVALID_MAGIC;
    }

    if (buf[3] != VITRO_PROTOCOL_VERSION) {
        return VITRO_ERR_UNSUPPORTED_VERSION;
    }

    vitro_cursor_t c = {
        .ptr = buf + 4U,
        .remaining = len - 4U
    };

    uint32_t op_count = 0;
    if (!read_u32(&c, &op_count)) {
        return VITRO_ERR_TRUNCATED;
    }

    for (uint32_t i = 0; i < op_count; i++) {
        uint8_t opcode = 0;
        if (!read_u8(&c, &opcode)) {
            return VITRO_ERR_TRUNCATED;
        }

        vitro_op_t op;
        int rc = VITRO_OK;

        switch (opcode) {
        case VITRO_OP_CREATE_NODE: {
            uint32_t node_id = 0;
            uint8_t prim = 0;
            if (!read_u32(&c, &node_id) || !read_u8(&c, &prim)) {
                return VITRO_ERR_TRUNCATED;
            }
            if (prim < VITRO_PRIM_WINDOW || prim > VITRO_PRIM_CANVAS) {
                return VITRO_ERR_INVALID_PRIMITIVE;
            }
            op.type = VITRO_OP_CREATE_NODE;
            op.as.create_node.node_id = node_id;
            op.as.create_node.primitive = (vitro_primitive_t)prim;
            if (cb != NULL) {
                rc = cb(&op, userdata);
            }
            break;
        }

        case VITRO_OP_UPDATE_PROPS:
            rc = decode_update_props(&c, cb, userdata);
            break;

        case VITRO_OP_SET_FRAME: {
            uint32_t node_id = 0;
            float x = 0.0f, y = 0.0f, w = 0.0f, h = 0.0f;
            /* Fixed 20-byte payload (node_id + 4 floats): validate once upfront. */
            if (c.remaining < 20U) {
                return VITRO_ERR_TRUNCATED;
            }
            (void)read_u32(&c, &node_id);
            (void)read_f32_bits(&c, &x);
            (void)read_f32_bits(&c, &y);
            (void)read_f32_bits(&c, &w);
            (void)read_f32_bits(&c, &h);
            if (!isfinite(x) || !isfinite(y) || !isfinite(w) || !isfinite(h)) {
                return VITRO_ERR_INVALID_FLOAT;
            }
            op.type = VITRO_OP_SET_FRAME;
            op.as.set_frame.node_id = node_id;
            op.as.set_frame.x = x;
            op.as.set_frame.y = y;
            op.as.set_frame.w = w;
            op.as.set_frame.h = h;
            if (cb != NULL) {
                rc = cb(&op, userdata);
            }
            break;
        }

        case VITRO_OP_INSERT_CHILD: {
            uint32_t parent_id = 0, child_id = 0, index = 0;
            if (!read_u32(&c, &parent_id) ||
                !read_u32(&c, &child_id) ||
                !read_u32(&c, &index)) {
                return VITRO_ERR_TRUNCATED;
            }
            op.type = VITRO_OP_INSERT_CHILD;
            op.as.insert_child.parent_id = parent_id;
            op.as.insert_child.child_id = child_id;
            op.as.insert_child.index = index;
            if (cb != NULL) {
                rc = cb(&op, userdata);
            }
            break;
        }

        case VITRO_OP_REMOVE_NODE: {
            uint32_t parent_id = 0, child_id = 0;
            if (!read_u32(&c, &parent_id) || !read_u32(&c, &child_id)) {
                return VITRO_ERR_TRUNCATED;
            }
            op.type = VITRO_OP_REMOVE_NODE;
            op.as.remove_node.parent_id = parent_id;
            op.as.remove_node.child_id = child_id;
            if (cb != NULL) {
                rc = cb(&op, userdata);
            }
            break;
        }

        case VITRO_OP_DESTROY_NODE: {
            uint32_t node_id = 0;
            if (!read_u32(&c, &node_id)) {
                return VITRO_ERR_TRUNCATED;
            }
            op.type = VITRO_OP_DESTROY_NODE;
            op.as.destroy_node.node_id = node_id;
            if (cb != NULL) {
                rc = cb(&op, userdata);
            }
            break;
        }

        case VITRO_OP_COMMIT_BATCH: {
            uint32_t batch_id = 0;
            if (!read_u32(&c, &batch_id)) {
                return VITRO_ERR_TRUNCATED;
            }
            op.type = VITRO_OP_COMMIT_BATCH;
            op.as.commit_batch.batch_id = batch_id;
            if (cb != NULL) {
                rc = cb(&op, userdata);
            }
            break;
        }

        default:
            return VITRO_ERR_UNKNOWN_OPCODE;
        }

        if (rc != VITRO_OK) {
            return rc;
        }
    }

    /* Reject trailing garbage so frame length and op payloads must match exactly. */
    if (c.remaining != 0U) {
        return VITRO_ERR_TRAILING_BYTES;
    }

    return VITRO_OK;
}

int vitro_protocol_encode_event(
    const vitro_event_t *ev,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len
) {
    if (ev == NULL || out_len == NULL) {
        return VITRO_ERR_NULL_ARG;
    }

    /* Report required size in *out_len on VITRO_ERR_BUFFER_TOO_SMALL so callers can retry. */
    size_t needed = 0;

    switch (ev->type) {
    case VITRO_EVENT_POINTER_DOWN:
    case VITRO_EVENT_POINTER_UP:
    case VITRO_EVENT_POINTER_MOVE:
        if (!isfinite(ev->as.pointer.x) || !isfinite(ev->as.pointer.y)) {
            return VITRO_ERR_INVALID_FLOAT;
        }
        needed = 15U;
        if (out_cap < needed) {
            *out_len = needed;
            return VITRO_ERR_BUFFER_TOO_SMALL;
        }
        if (out_buf == NULL) {
            return VITRO_ERR_NULL_ARG;
        }
        write_u8(out_buf, (uint8_t)ev->type);
        write_u32(out_buf + 1U, ev->node_id);
        write_f32(out_buf + 5U, ev->as.pointer.x);
        write_f32(out_buf + 9U, ev->as.pointer.y);
        write_u8(out_buf + 13U, ev->as.pointer.button);
        write_u8(out_buf + 14U, ev->as.pointer.modifiers);
        *out_len = needed;
        return VITRO_OK;

    case VITRO_EVENT_KEY_DOWN:
    case VITRO_EVENT_KEY_UP: {
        uint16_t text_len = ev->as.key.text_len;
        if (text_len > 0U && ev->as.key.text == NULL) {
            return VITRO_ERR_NULL_ARG;
        }
        needed = 12U + (size_t)text_len;
        if (out_cap < needed) {
            *out_len = needed;
            return VITRO_ERR_BUFFER_TOO_SMALL;
        }
        if (out_buf == NULL) {
            return VITRO_ERR_NULL_ARG;
        }
        write_u8(out_buf, (uint8_t)ev->type);
        write_u32(out_buf + 1U, ev->node_id);
        write_u32(out_buf + 5U, ev->as.key.key_code);
        write_u8(out_buf + 9U, ev->as.key.modifiers);
        write_u16(out_buf + 10U, text_len);
        if (text_len > 0U) {
            memcpy(out_buf + 12U, ev->as.key.text, (size_t)text_len);
        }
        *out_len = needed;
        return VITRO_OK;
    }

    case VITRO_EVENT_TEXT_CHANGED: {
        uint32_t text_len = ev->as.text_changed.text_len;
        if (text_len > 0U && ev->as.text_changed.text == NULL) {
            return VITRO_ERR_NULL_ARG;
        }
#if SIZE_MAX <= UINT32_MAX
        /* Prevent 32-bit size_t wraparound on `9U + (size_t)text_len`. */
        if ((size_t)text_len > SIZE_MAX - 9U) {
            return VITRO_ERR_BUFFER_TOO_SMALL;
        }
#endif
        needed = 9U + (size_t)text_len;
        if (out_cap < needed) {
            *out_len = needed;
            return VITRO_ERR_BUFFER_TOO_SMALL;
        }
        if (out_buf == NULL) {
            return VITRO_ERR_NULL_ARG;
        }
        write_u8(out_buf, (uint8_t)VITRO_EVENT_TEXT_CHANGED);
        write_u32(out_buf + 1U, ev->node_id);
        write_u32(out_buf + 5U, text_len);
        if (text_len > 0U) {
            memcpy(out_buf + 9U, ev->as.text_changed.text, (size_t)text_len);
        }
        *out_len = needed;
        return VITRO_OK;
    }

    case VITRO_EVENT_FOCUS_CHANGED:
        needed = 6U;
        if (out_cap < needed) {
            *out_len = needed;
            return VITRO_ERR_BUFFER_TOO_SMALL;
        }
        if (out_buf == NULL) {
            return VITRO_ERR_NULL_ARG;
        }
        write_u8(out_buf, (uint8_t)VITRO_EVENT_FOCUS_CHANGED);
        write_u32(out_buf + 1U, ev->node_id);
        write_u8(out_buf + 5U, ev->as.focus_changed.focused ? 1U : 0U);
        *out_len = needed;
        return VITRO_OK;

    case VITRO_EVENT_SCROLL:
        if (!isfinite(ev->as.scroll.scroll_x) || !isfinite(ev->as.scroll.scroll_y)) {
            return VITRO_ERR_INVALID_FLOAT;
        }
        needed = 13U;
        if (out_cap < needed) {
            *out_len = needed;
            return VITRO_ERR_BUFFER_TOO_SMALL;
        }
        if (out_buf == NULL) {
            return VITRO_ERR_NULL_ARG;
        }
        write_u8(out_buf, (uint8_t)VITRO_EVENT_SCROLL);
        write_u32(out_buf + 1U, ev->node_id);
        write_f32(out_buf + 5U, ev->as.scroll.scroll_x);
        write_f32(out_buf + 9U, ev->as.scroll.scroll_y);
        *out_len = needed;
        return VITRO_OK;

    case VITRO_EVENT_WINDOW_RESIZE:
        if (!isfinite(ev->as.window_resize.width) || !isfinite(ev->as.window_resize.height)) {
            return VITRO_ERR_INVALID_FLOAT;
        }
        needed = 13U;
        if (out_cap < needed) {
            *out_len = needed;
            return VITRO_ERR_BUFFER_TOO_SMALL;
        }
        if (out_buf == NULL) {
            return VITRO_ERR_NULL_ARG;
        }
        write_u8(out_buf, (uint8_t)VITRO_EVENT_WINDOW_RESIZE);
        write_u32(out_buf + 1U, ev->node_id);
        write_f32(out_buf + 5U, ev->as.window_resize.width);
        write_f32(out_buf + 9U, ev->as.window_resize.height);
        *out_len = needed;
        return VITRO_OK;

    case VITRO_EVENT_WINDOW_CLOSE:
        needed = 5U;
        if (out_cap < needed) {
            *out_len = needed;
            return VITRO_ERR_BUFFER_TOO_SMALL;
        }
        if (out_buf == NULL) {
            return VITRO_ERR_NULL_ARG;
        }
        write_u8(out_buf, (uint8_t)VITRO_EVENT_WINDOW_CLOSE);
        write_u32(out_buf + 1U, ev->node_id);
        *out_len = needed;
        return VITRO_OK;

    default:
        return VITRO_ERR_UNKNOWN_EVENT;
    }
}
