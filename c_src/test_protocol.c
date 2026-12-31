#include "vitro_protocol.h"
#include "vitro_plugin.h"

#include <inttypes.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FUZZ_ITERATIONS 10000U
#define FUZZ_MAX_LEN 1024U
#define FUZZ_SEED UINT64_C(0x9E3779B97F4A7C15)

#define ASSERT_TRUE(cond)                                                       \
    do {                                                                        \
        if (!(cond)) {                                                          \
            fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);     \
            exit(1);                                                            \
        }                                                                       \
    } while (0)

#define ASSERT_EQ_INT(expected, actual)                                         \
    do {                                                                        \
        int _exp = (expected);                                                  \
        int _act = (actual);                                                    \
        if (_exp != _act) {                                                     \
            fprintf(stderr, "FAIL %s:%d: expected %d, got %d (%s vs %s)\n",     \
                    __FILE__, __LINE__, _exp, _act, #expected, #actual);        \
            exit(1);                                                            \
        }                                                                       \
    } while (0)

#define ASSERT_EQ_U32(expected, actual)                                         \
    do {                                                                        \
        uint32_t _exp = (expected);                                             \
        uint32_t _act = (actual);                                               \
        if (_exp != _act) {                                                     \
            fprintf(stderr, "FAIL %s:%d: expected %" PRIu32 ", got %" PRIu32    \
                    " (%s vs %s)\n", __FILE__, __LINE__, _exp, _act,            \
                    #expected, #actual);                                        \
            exit(1);                                                            \
        }                                                                       \
    } while (0)

#define ASSERT_EQ_SIZE(expected, actual)                                        \
    do {                                                                        \
        size_t _exp = (expected);                                               \
        size_t _act = (actual);                                                 \
        if (_exp != _act) {                                                     \
            fprintf(stderr, "FAIL %s:%d: expected %zu, got %zu (%s vs %s)\n",   \
                    __FILE__, __LINE__, _exp, _act, #expected, #actual);        \
            exit(1);                                                            \
        }                                                                       \
    } while (0)

typedef struct byte_writer {
    uint8_t *buf;
    size_t len;
    size_t cap;
} byte_writer_t;

static void bw_init(byte_writer_t *w, size_t initial_cap) {
    w->buf = (uint8_t *)malloc(initial_cap > 0U ? initial_cap : 1U);
    ASSERT_TRUE(w->buf != NULL);
    w->len = 0U;
    w->cap = initial_cap > 0U ? initial_cap : 1U;
}

static void bw_free(byte_writer_t *w) {
    free(w->buf);
    w->buf = NULL;
    w->len = 0U;
    w->cap = 0U;
}

static void bw_reserve(byte_writer_t *w, size_t extra) {
    if (w->len + extra <= w->cap) {
        return;
    }
    size_t new_cap = w->cap;
    while (new_cap < w->len + extra) {
        new_cap *= 2U;
    }
    uint8_t *next = (uint8_t *)realloc(w->buf, new_cap);
    ASSERT_TRUE(next != NULL);
    w->buf = next;
    w->cap = new_cap;
}

static void bw_u8(byte_writer_t *w, uint8_t v) {
    bw_reserve(w, 1U);
    w->buf[w->len++] = v;
}

static void bw_u16(byte_writer_t *w, uint16_t v) {
    bw_reserve(w, 2U);
    w->buf[w->len++] = (uint8_t)((v >> 8) & 0xFFU);
    w->buf[w->len++] = (uint8_t)(v & 0xFFU);
}

static void bw_u32(byte_writer_t *w, uint32_t v) {
    bw_reserve(w, 4U);
    w->buf[w->len++] = (uint8_t)((v >> 24) & 0xFFU);
    w->buf[w->len++] = (uint8_t)((v >> 16) & 0xFFU);
    w->buf[w->len++] = (uint8_t)((v >> 8) & 0xFFU);
    w->buf[w->len++] = (uint8_t)(v & 0xFFU);
}

static void bw_i64(byte_writer_t *w, int64_t v) {
    uint64_t u = 0;
    memcpy(&u, &v, sizeof(u));
    bw_reserve(w, 8U);
    for (int shift = 56; shift >= 0; shift -= 8) {
        w->buf[w->len++] = (uint8_t)((u >> shift) & 0xFFU);
    }
}

static void bw_f32(byte_writer_t *w, float v) {
    uint32_t u = 0;
    memcpy(&u, &v, sizeof(u));
    bw_u32(w, u);
}

static void bw_f64(byte_writer_t *w, double v) {
    uint64_t u = 0;
    memcpy(&u, &v, sizeof(u));
    bw_reserve(w, 8U);
    for (int shift = 56; shift >= 0; shift -= 8) {
        w->buf[w->len++] = (uint8_t)((u >> shift) & 0xFFU);
    }
}

static void bw_bytes(byte_writer_t *w, const void *data, size_t n) {
    if (n == 0U) {
        return;
    }
    bw_reserve(w, n);
    memcpy(w->buf + w->len, data, n);
    w->len += n;
}

static void bw_header(byte_writer_t *w, uint32_t op_count) {
    bw_u8(w, VITRO_PROTOCOL_MAGIC_0);
    bw_u8(w, VITRO_PROTOCOL_MAGIC_1);
    bw_u8(w, VITRO_PROTOCOL_MAGIC_2);
    bw_u8(w, VITRO_PROTOCOL_VERSION);
    bw_u32(w, op_count);
}

static uint32_t read_be_u32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static uint16_t read_be_u16(const uint8_t *p) {
    return (uint16_t)(((uint16_t)p[0] << 8) | (uint16_t)p[1]);
}

static float read_be_f32(const uint8_t *p) {
    uint32_t u = read_be_u32(p);
    float f = 0.0f;
    memcpy(&f, &u, sizeof(f));
    return f;
}

/* Build a batch exercising all 7 mutation opcodes and all 7 value types. */
static void build_full_roundtrip_batch(byte_writer_t *w) {
    static const uint8_t bin_payload[] = {0xDE, 0xAD, 0x00, 0xBE, 0xEF};
    static const char atom_payload[] = "flex_column";

    bw_header(w, 8U);

    /* Op 0: CREATE_NODE (window) */
    bw_u8(w, VITRO_OP_CREATE_NODE);
    bw_u32(w, 1001U);
    bw_u8(w, VITRO_PRIM_WINDOW);

    /* Op 1: CREATE_NODE (canvas) */
    bw_u8(w, VITRO_OP_CREATE_NODE);
    bw_u32(w, 1002U);
    bw_u8(w, VITRO_PRIM_CANVAS);

    /* Op 2: UPDATE_PROPS with all 7 value types + an 8th bool=false prop */
    bw_u8(w, VITRO_OP_UPDATE_PROPS);
    bw_u32(w, 1002U);
    bw_u16(w, 8U);

    /* Prop 0: NIL */
    bw_u16(w, 3U);
    bw_bytes(w, "nil", 3U);
    bw_u8(w, VITRO_VAL_NIL);

    /* Prop 1: BOOL true */
    bw_u16(w, 7U);
    bw_bytes(w, "visible", 7U);
    bw_u8(w, VITRO_VAL_BOOL);
    bw_u8(w, 1U);

    /* Prop 2: BOOL false */
    bw_u16(w, 8U);
    bw_bytes(w, "disabled", 8U);
    bw_u8(w, VITRO_VAL_BOOL);
    bw_u8(w, 0U);

    /* Prop 3: INT64 */
    bw_u16(w, 5U);
    bw_bytes(w, "count", 5U);
    bw_u8(w, VITRO_VAL_INT64);
    bw_i64(w, INT64_C(-9876543210123));

    /* Prop 4: FLOAT64 */
    bw_u16(w, 7U);
    bw_bytes(w, "opacity", 7U);
    bw_u8(w, VITRO_VAL_FLOAT64);
    bw_f64(w, 0.875);

    /* Prop 5: BINARY (with embedded NUL byte) */
    bw_u16(w, 4U);
    bw_bytes(w, "blob", 4U);
    bw_u8(w, VITRO_VAL_BINARY);
    bw_u32(w, (uint32_t)sizeof(bin_payload));
    bw_bytes(w, bin_payload, sizeof(bin_payload));

    /* Prop 6: ATOM */
    bw_u16(w, 6U);
    bw_bytes(w, "layout", 6U);
    bw_u8(w, VITRO_VAL_ATOM);
    bw_u16(w, (uint16_t)(sizeof(atom_payload) - 1U));
    bw_bytes(w, atom_payload, sizeof(atom_payload) - 1U);

    /* Prop 7: RGBA */
    bw_u16(w, 2U);
    bw_bytes(w, "bg", 2U);
    bw_u8(w, VITRO_VAL_RGBA);
    bw_u8(w, 0x12U);
    bw_u8(w, 0x34U);
    bw_u8(w, 0x56U);
    bw_u8(w, 0xFEU);

    /* Op 3: SET_FRAME */
    bw_u8(w, VITRO_OP_SET_FRAME);
    bw_u32(w, 1002U);
    bw_f32(w, 12.5f);
    bw_f32(w, 24.25f);
    bw_f32(w, 320.0f);
    bw_f32(w, 180.5f);

    /* Op 4: INSERT_CHILD */
    bw_u8(w, VITRO_OP_INSERT_CHILD);
    bw_u32(w, 1001U);
    bw_u32(w, 1002U);
    bw_u32(w, 3U);

    /* Op 5: REMOVE_NODE */
    bw_u8(w, VITRO_OP_REMOVE_NODE);
    bw_u32(w, 1001U);
    bw_u32(w, 1002U);

    /* Op 6: DESTROY_NODE */
    bw_u8(w, VITRO_OP_DESTROY_NODE);
    bw_u32(w, 1002U);

    /* Op 7: COMMIT_BATCH */
    bw_u8(w, VITRO_OP_COMMIT_BATCH);
    bw_u32(w, 4242U);
}

typedef struct roundtrip_state {
    uint32_t op_index;
} roundtrip_state_t;

static int roundtrip_cb(const vitro_op_t *op, void *userdata) {
    static const uint8_t expected_bin[] = {0xDE, 0xAD, 0x00, 0xBE, 0xEF};
    roundtrip_state_t *st = (roundtrip_state_t *)userdata;

    switch (st->op_index) {
    case 0U:
        ASSERT_EQ_INT(VITRO_OP_CREATE_NODE, op->type);
        ASSERT_EQ_U32(1001U, op->as.create_node.node_id);
        ASSERT_EQ_INT(VITRO_PRIM_WINDOW, op->as.create_node.primitive);
        break;
    case 1U:
        ASSERT_EQ_INT(VITRO_OP_CREATE_NODE, op->type);
        ASSERT_EQ_U32(1002U, op->as.create_node.node_id);
        ASSERT_EQ_INT(VITRO_PRIM_CANVAS, op->as.create_node.primitive);
        break;
    case 2U: {
        ASSERT_EQ_INT(VITRO_OP_UPDATE_PROPS, op->type);
        ASSERT_EQ_U32(1002U, op->as.update_props.node_id);
        ASSERT_EQ_U32(8U, op->as.update_props.prop_count);
        const vitro_prop_t *p = op->as.update_props.props;

        ASSERT_EQ_U32(3U, p[0].key_len);
        ASSERT_TRUE(memcmp(p[0].key, "nil", 3U) == 0);
        ASSERT_EQ_INT(VITRO_VAL_NIL, p[0].value.type);

        ASSERT_EQ_U32(7U, p[1].key_len);
        ASSERT_TRUE(memcmp(p[1].key, "visible", 7U) == 0);
        ASSERT_EQ_INT(VITRO_VAL_BOOL, p[1].value.type);
        ASSERT_TRUE(p[1].value.as.bool_val == true);

        ASSERT_EQ_U32(8U, p[2].key_len);
        ASSERT_TRUE(memcmp(p[2].key, "disabled", 8U) == 0);
        ASSERT_EQ_INT(VITRO_VAL_BOOL, p[2].value.type);
        ASSERT_TRUE(p[2].value.as.bool_val == false);

        ASSERT_EQ_U32(5U, p[3].key_len);
        ASSERT_TRUE(memcmp(p[3].key, "count", 5U) == 0);
        ASSERT_EQ_INT(VITRO_VAL_INT64, p[3].value.type);
        ASSERT_TRUE(p[3].value.as.int64_val == INT64_C(-9876543210123));

        ASSERT_EQ_U32(7U, p[4].key_len);
        ASSERT_TRUE(memcmp(p[4].key, "opacity", 7U) == 0);
        ASSERT_EQ_INT(VITRO_VAL_FLOAT64, p[4].value.type);
        ASSERT_TRUE(p[4].value.as.float64_val == 0.875);

        ASSERT_EQ_U32(4U, p[5].key_len);
        ASSERT_TRUE(memcmp(p[5].key, "blob", 4U) == 0);
        ASSERT_EQ_INT(VITRO_VAL_BINARY, p[5].value.type);
        ASSERT_EQ_U32(5U, p[5].value.as.binary_val.len);
        ASSERT_TRUE(memcmp(p[5].value.as.binary_val.data, expected_bin, 5U) == 0);

        ASSERT_EQ_U32(6U, p[6].key_len);
        ASSERT_TRUE(memcmp(p[6].key, "layout", 6U) == 0);
        ASSERT_EQ_INT(VITRO_VAL_ATOM, p[6].value.type);
        ASSERT_EQ_U32(11U, p[6].value.as.atom_val.len);
        ASSERT_TRUE(memcmp(p[6].value.as.atom_val.data, "flex_column", 11U) == 0);

        ASSERT_EQ_U32(2U, p[7].key_len);
        ASSERT_TRUE(memcmp(p[7].key, "bg", 2U) == 0);
        ASSERT_EQ_INT(VITRO_VAL_RGBA, p[7].value.type);
        ASSERT_EQ_U32(0x12U, p[7].value.as.rgba_val.r);
        ASSERT_EQ_U32(0x34U, p[7].value.as.rgba_val.g);
        ASSERT_EQ_U32(0x56U, p[7].value.as.rgba_val.b);
        ASSERT_EQ_U32(0xFEU, p[7].value.as.rgba_val.a);
        break;
    }
    case 3U:
        ASSERT_EQ_INT(VITRO_OP_SET_FRAME, op->type);
        ASSERT_EQ_U32(1002U, op->as.set_frame.node_id);
        ASSERT_TRUE(op->as.set_frame.x == 12.5f);
        ASSERT_TRUE(op->as.set_frame.y == 24.25f);
        ASSERT_TRUE(op->as.set_frame.w == 320.0f);
        ASSERT_TRUE(op->as.set_frame.h == 180.5f);
        break;
    case 4U:
        ASSERT_EQ_INT(VITRO_OP_INSERT_CHILD, op->type);
        ASSERT_EQ_U32(1001U, op->as.insert_child.parent_id);
        ASSERT_EQ_U32(1002U, op->as.insert_child.child_id);
        ASSERT_EQ_U32(3U, op->as.insert_child.index);
        break;
    case 5U:
        ASSERT_EQ_INT(VITRO_OP_REMOVE_NODE, op->type);
        ASSERT_EQ_U32(1001U, op->as.remove_node.parent_id);
        ASSERT_EQ_U32(1002U, op->as.remove_node.child_id);
        break;
    case 6U:
        ASSERT_EQ_INT(VITRO_OP_DESTROY_NODE, op->type);
        ASSERT_EQ_U32(1002U, op->as.destroy_node.node_id);
        break;
    case 7U:
        ASSERT_EQ_INT(VITRO_OP_COMMIT_BATCH, op->type);
        ASSERT_EQ_U32(4242U, op->as.commit_batch.batch_id);
        break;
    default:
        ASSERT_TRUE(0 && "unexpected extra op");
        break;
    }

    st->op_index++;
    return VITRO_OK;
}

static int heap_props_cb(const vitro_op_t *op, void *userdata) {
    uint32_t *seen = (uint32_t *)userdata;
    ASSERT_EQ_INT(VITRO_OP_UPDATE_PROPS, op->type);
    ASSERT_EQ_U32(72U, op->as.update_props.prop_count);
    for (uint16_t i = 0U; i < op->as.update_props.prop_count; i++) {
        ASSERT_EQ_U32(1U, op->as.update_props.props[i].key_len);
        ASSERT_EQ_INT(VITRO_VAL_INT64, op->as.update_props.props[i].value.type);
        ASSERT_TRUE(op->as.update_props.props[i].value.as.int64_val == (int64_t)i);
    }
    (*seen)++;
    return VITRO_OK;
}

static int abort_early_cb(const vitro_op_t *op, void *userdata) {
    (void)op;
    uint32_t *calls = (uint32_t *)userdata;
    (*calls)++;
    return 77;
}

static void test_roundtrip_and_errors(void) {
    /* 1. Full 7-opcode / 7-val-type roundtrip */
    byte_writer_t w;
    bw_init(&w, 256U);
    build_full_roundtrip_batch(&w);

    roundtrip_state_t st = {0U};
    int rc = vitro_protocol_decode_batch(w.buf, w.len, roundtrip_cb, &st);
    ASSERT_EQ_INT(VITRO_OK, rc);
    ASSERT_EQ_U32(8U, st.op_index);

    /* Trailing byte must fail */
    bw_u8(&w, 0xAAU);
    st.op_index = 0U;
    rc = vitro_protocol_decode_batch(w.buf, w.len, NULL, NULL);
    ASSERT_EQ_INT(VITRO_ERR_TRAILING_BYTES, rc);
    bw_free(&w);

    /* 2. Heap-allocated props path (> 64 props) and error cleanup without leaks */
    bw_init(&w, 1024U);
    bw_header(&w, 1U);
    bw_u8(&w, VITRO_OP_UPDATE_PROPS);
    bw_u32(&w, 99U);
    bw_u16(&w, 72U);
    for (uint16_t i = 0U; i < 72U; i++) {
        uint8_t k = (uint8_t)('a' + (i % 26U));
        bw_u16(&w, 1U);
        bw_u8(&w, k);
        bw_u8(&w, VITRO_VAL_INT64);
        bw_i64(&w, (int64_t)i);
    }
    uint32_t seen = 0U;
    rc = vitro_protocol_decode_batch(w.buf, w.len, heap_props_cb, &seen);
    ASSERT_EQ_INT(VITRO_OK, rc);
    ASSERT_EQ_U32(1U, seen);

    /* Corrupt last value type inside heap_props path to test leak-free cleanup */
    w.buf[w.len - 9U] = 0xFEU;
    rc = vitro_protocol_decode_batch(w.buf, w.len, NULL, NULL);
    ASSERT_EQ_INT(VITRO_ERR_UNKNOWN_VAL_TYPE, rc);
    bw_free(&w);

    /* 3. Specific validation error codes */
    ASSERT_EQ_INT(VITRO_ERR_NULL_ARG, vitro_protocol_decode_batch(NULL, 8U, NULL, NULL));

    uint8_t bad_magic[8] = {'B', 'A', 'D', 1, 0, 0, 0, 0};
    ASSERT_EQ_INT(VITRO_ERR_INVALID_MAGIC, vitro_protocol_decode_batch(bad_magic, sizeof(bad_magic), NULL, NULL));

    uint8_t bad_ver[8] = {'V', 'T', 'R', 2, 0, 0, 0, 0};
    ASSERT_EQ_INT(VITRO_ERR_UNSUPPORTED_VERSION, vitro_protocol_decode_batch(bad_ver, sizeof(bad_ver), NULL, NULL));

    uint8_t bad_op[9] = {'V', 'T', 'R', 1, 0, 0, 0, 1, 0x7F};
    ASSERT_EQ_INT(VITRO_ERR_UNKNOWN_OPCODE, vitro_protocol_decode_batch(bad_op, sizeof(bad_op), NULL, NULL));

    uint8_t bad_prim[14] = {'V', 'T', 'R', 1, 0, 0, 0, 1, VITRO_OP_CREATE_NODE, 0, 0, 0, 1, 99};
    ASSERT_EQ_INT(VITRO_ERR_INVALID_PRIMITIVE, vitro_protocol_decode_batch(bad_prim, sizeof(bad_prim), NULL, NULL));

    /* Non-finite float32 in SET_FRAME (NaN: 0x7FC00000) */
    uint8_t nan_frame[29] = {
        'V', 'T', 'R', 1, 0, 0, 0, 1,
        VITRO_OP_SET_FRAME, 0, 0, 0, 1,
        0x7F, 0xC0, 0x00, 0x00,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    };
    ASSERT_EQ_INT(VITRO_ERR_INVALID_FLOAT, vitro_protocol_decode_batch(nan_frame, sizeof(nan_frame), NULL, NULL));

    /* Invalid bool (2) and non-finite float64 (+Inf: 0x7FF0000000000000) */
    uint8_t bad_bool[20] = {
        'V', 'T', 'R', 1, 0, 0, 0, 1,
        VITRO_OP_UPDATE_PROPS, 0, 0, 0, 1, 0, 1,
        0, 1, 'b', VITRO_VAL_BOOL, 2
    };
    ASSERT_EQ_INT(VITRO_ERR_INVALID_BOOL, vitro_protocol_decode_batch(bad_bool, sizeof(bad_bool), NULL, NULL));

    uint8_t inf_f64[27] = {
        'V', 'T', 'R', 1, 0, 0, 0, 1,
        VITRO_OP_UPDATE_PROPS, 0, 0, 0, 1, 0, 1,
        0, 1, 'f', VITRO_VAL_FLOAT64,
        0x7F, 0xF0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    };
    ASSERT_EQ_INT(VITRO_ERR_INVALID_FLOAT, vitro_protocol_decode_batch(inf_f64, sizeof(inf_f64), NULL, NULL));

    /* Callback early-stop propagation */
    uint8_t two_commits[18] = {
        'V', 'T', 'R', 1, 0, 0, 0, 2,
        VITRO_OP_COMMIT_BATCH, 0, 0, 0, 1,
        VITRO_OP_COMMIT_BATCH, 0, 0, 0, 2
    };
    uint32_t calls = 0U;
    ASSERT_EQ_INT(77, vitro_protocol_decode_batch(two_commits, sizeof(two_commits), abort_early_cb, &calls));
    ASSERT_EQ_U32(1U, calls);
}

static void check_event_too_small(const vitro_event_t *ev, size_t expected_needed) {
    uint8_t small[64];
    size_t out_len = 0U;

    ASSERT_EQ_INT(VITRO_ERR_BUFFER_TOO_SMALL,
                  vitro_protocol_encode_event(ev, small, 0U, &out_len));
    ASSERT_EQ_SIZE(expected_needed, out_len);

    if (expected_needed > 0U) {
        out_len = 0U;
        ASSERT_EQ_INT(VITRO_ERR_BUFFER_TOO_SMALL,
                      vitro_protocol_encode_event(ev, small, expected_needed - 1U, &out_len));
        ASSERT_EQ_SIZE(expected_needed, out_len);
    }
}

static void test_encode_all_events(void) {
    uint8_t buf[128];
    size_t out_len = 0U;

    /* 0x81..0x83: POINTER_DOWN, POINTER_UP, POINTER_MOVE */
    const vitro_event_type_t ptr_types[3] = {
        VITRO_EVENT_POINTER_DOWN,
        VITRO_EVENT_POINTER_UP,
        VITRO_EVENT_POINTER_MOVE
    };
    for (size_t i = 0U; i < 3U; i++) {
        vitro_event_t ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = ptr_types[i];
        ev.node_id = 0x10203040U + (uint32_t)i;
        ev.as.pointer.x = 123.5f + (float)i;
        ev.as.pointer.y = -45.25f;
        ev.as.pointer.button = (uint8_t)(VITRO_BUTTON_PRIMARY + i);
        ev.as.pointer.modifiers = VITRO_MOD_SHIFT | VITRO_MOD_SUPER;

        check_event_too_small(&ev, 15U);
        ASSERT_EQ_INT(VITRO_OK, vitro_protocol_encode_event(&ev, buf, sizeof(buf), &out_len));
        ASSERT_EQ_SIZE(15U, out_len);
        ASSERT_EQ_U32((uint32_t)ptr_types[i], buf[0]);
        ASSERT_EQ_U32(ev.node_id, read_be_u32(buf + 1U));
        ASSERT_TRUE(read_be_f32(buf + 5U) == ev.as.pointer.x);
        ASSERT_TRUE(read_be_f32(buf + 9U) == ev.as.pointer.y);
        ASSERT_EQ_U32(ev.as.pointer.button, buf[13]);
        ASSERT_EQ_U32(ev.as.pointer.modifiers, buf[14]);
    }

    /* 0x84..0x85: KEY_DOWN, KEY_UP */
    const vitro_event_type_t key_types[2] = {
        VITRO_EVENT_KEY_DOWN,
        VITRO_EVENT_KEY_UP
    };
    for (size_t i = 0U; i < 2U; i++) {
        vitro_event_t ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = key_types[i];
        ev.node_id = 55U + (uint32_t)i;
        ev.as.key.key_code = 0x0041U;
        ev.as.key.modifiers = VITRO_MOD_CTRL | VITRO_MOD_ALT;
        ev.as.key.text = "A";
        ev.as.key.text_len = 1U;

        check_event_too_small(&ev, 13U);
        ASSERT_EQ_INT(VITRO_OK, vitro_protocol_encode_event(&ev, buf, sizeof(buf), &out_len));
        ASSERT_EQ_SIZE(13U, out_len);
        ASSERT_EQ_U32((uint32_t)key_types[i], buf[0]);
        ASSERT_EQ_U32(ev.node_id, read_be_u32(buf + 1U));
        ASSERT_EQ_U32(0x0041U, read_be_u32(buf + 5U));
        ASSERT_EQ_U32(ev.as.key.modifiers, buf[9]);
        ASSERT_EQ_U32(1U, read_be_u16(buf + 10U));
        ASSERT_EQ_U32((uint32_t)'A', buf[12]);
    }

    /* 0x86: TEXT_CHANGED */
    {
        vitro_event_t ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = VITRO_EVENT_TEXT_CHANGED;
        ev.node_id = 777U;
        ev.as.text_changed.text = "hello";
        ev.as.text_changed.text_len = 5U;

        check_event_too_small(&ev, 14U);
        ASSERT_EQ_INT(VITRO_OK, vitro_protocol_encode_event(&ev, buf, sizeof(buf), &out_len));
        ASSERT_EQ_SIZE(14U, out_len);
        ASSERT_EQ_U32(VITRO_EVENT_TEXT_CHANGED, buf[0]);
        ASSERT_EQ_U32(777U, read_be_u32(buf + 1U));
        ASSERT_EQ_U32(5U, read_be_u32(buf + 5U));
        ASSERT_TRUE(memcmp(buf + 9U, "hello", 5U) == 0);
    }

    /* 0x87: FOCUS_CHANGED */
    {
        vitro_event_t ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = VITRO_EVENT_FOCUS_CHANGED;
        ev.node_id = 888U;
        ev.as.focus_changed.focused = true;

        check_event_too_small(&ev, 6U);
        ASSERT_EQ_INT(VITRO_OK, vitro_protocol_encode_event(&ev, buf, sizeof(buf), &out_len));
        ASSERT_EQ_SIZE(6U, out_len);
        ASSERT_EQ_U32(VITRO_EVENT_FOCUS_CHANGED, buf[0]);
        ASSERT_EQ_U32(888U, read_be_u32(buf + 1U));
        ASSERT_EQ_U32(1U, buf[5]);

        ev.as.focus_changed.focused = false;
        ASSERT_EQ_INT(VITRO_OK, vitro_protocol_encode_event(&ev, buf, sizeof(buf), &out_len));
        ASSERT_EQ_U32(0U, buf[5]);
    }

    /* 0x88: SCROLL */
    {
        vitro_event_t ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = VITRO_EVENT_SCROLL;
        ev.node_id = 999U;
        ev.as.scroll.scroll_x = -3.5f;
        ev.as.scroll.scroll_y = 42.0f;

        check_event_too_small(&ev, 13U);
        ASSERT_EQ_INT(VITRO_OK, vitro_protocol_encode_event(&ev, buf, sizeof(buf), &out_len));
        ASSERT_EQ_SIZE(13U, out_len);
        ASSERT_EQ_U32(VITRO_EVENT_SCROLL, buf[0]);
        ASSERT_EQ_U32(999U, read_be_u32(buf + 1U));
        ASSERT_TRUE(read_be_f32(buf + 5U) == -3.5f);
        ASSERT_TRUE(read_be_f32(buf + 9U) == 42.0f);
    }

    /* 0x89: WINDOW_RESIZE */
    {
        vitro_event_t ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = VITRO_EVENT_WINDOW_RESIZE;
        ev.node_id = 1U;
        ev.as.window_resize.width = 1280.0f;
        ev.as.window_resize.height = 720.0f;

        check_event_too_small(&ev, 13U);
        ASSERT_EQ_INT(VITRO_OK, vitro_protocol_encode_event(&ev, buf, sizeof(buf), &out_len));
        ASSERT_EQ_SIZE(13U, out_len);
        ASSERT_EQ_U32(VITRO_EVENT_WINDOW_RESIZE, buf[0]);
        ASSERT_EQ_U32(1U, read_be_u32(buf + 1U));
        ASSERT_TRUE(read_be_f32(buf + 5U) == 1280.0f);
        ASSERT_TRUE(read_be_f32(buf + 9U) == 720.0f);
    }

    /* 0x8A: WINDOW_CLOSE */
    {
        vitro_event_t ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = VITRO_EVENT_WINDOW_CLOSE;
        ev.node_id = 1U;

        check_event_too_small(&ev, 5U);
        ASSERT_EQ_INT(VITRO_OK, vitro_protocol_encode_event(&ev, buf, sizeof(buf), &out_len));
        ASSERT_EQ_SIZE(5U, out_len);
        ASSERT_EQ_U32(VITRO_EVENT_WINDOW_CLOSE, buf[0]);
        ASSERT_EQ_U32(1U, read_be_u32(buf + 1U));
    }

    /* NULL and unknown event checks */
    {
        vitro_event_t bad_ev;
        memset(&bad_ev, 0, sizeof(bad_ev));
        bad_ev.type = (vitro_event_type_t)0xFF;
        ASSERT_EQ_INT(VITRO_ERR_UNKNOWN_EVENT,
                      vitro_protocol_encode_event(&bad_ev, buf, sizeof(buf), &out_len));
        ASSERT_EQ_INT(VITRO_ERR_NULL_ARG,
                      vitro_protocol_encode_event(NULL, buf, sizeof(buf), &out_len));
        ASSERT_EQ_INT(VITRO_ERR_NULL_ARG,
                      vitro_protocol_encode_event(&bad_ev, buf, sizeof(buf), NULL));
    }
}

static size_t test_exhaustive_truncation(void) {
    byte_writer_t w;
    bw_init(&w, 256U);
    build_full_roundtrip_batch(&w);

    for (size_t trunc_len = 0U; trunc_len < w.len; trunc_len++) {
        /* Allocate exact trunc_len bytes so ASan catches any 1-byte over-read. */
        uint8_t *exact = (uint8_t *)malloc(trunc_len > 0U ? trunc_len : 1U);
        ASSERT_TRUE(exact != NULL);
        if (trunc_len > 0U) {
            memcpy(exact, w.buf, trunc_len);
        }
        int rc = vitro_protocol_decode_batch(exact, trunc_len, NULL, NULL);
        if (rc >= 0) {
            fprintf(stderr, "FAIL truncation at %zu/%zu returned %d\n",
                    trunc_len, w.len, rc);
            free(exact);
            bw_free(&w);
            exit(1);
        }
        free(exact);
    }

    size_t total_len = w.len;
    bw_free(&w);
    return total_len;
}

/* Deterministic xorshift64* PRNG */
static uint64_t xorshift64star(uint64_t *state) {
    uint64_t x = *state;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    *state = x;
    return x * UINT64_C(0x2545F4914F6CDD1D);
}

static uint32_t rng_range(uint64_t *state, uint32_t bound) {
    return (uint32_t)(xorshift64star(state) % (uint64_t)bound);
}

static int fuzz_touch_pointers_cb(const vitro_op_t *op, void *userdata) {
    uint64_t *acc = (uint64_t *)userdata;
    *acc ^= (uint64_t)op->type;
    if (op->type == VITRO_OP_UPDATE_PROPS) {
        for (uint16_t i = 0U; i < op->as.update_props.prop_count; i++) {
            const vitro_prop_t *p = &op->as.update_props.props[i];
            for (uint16_t k = 0U; k < p->key_len; k++) {
                *acc += (uint8_t)p->key[k];
            }
            if (p->value.type == VITRO_VAL_BINARY) {
                for (uint32_t b = 0U; b < p->value.as.binary_val.len; b++) {
                    *acc += p->value.as.binary_val.data[b];
                }
            } else if (p->value.type == VITRO_VAL_ATOM) {
                for (uint16_t a = 0U; a < p->value.as.atom_val.len; a++) {
                    *acc += (uint8_t)p->value.as.atom_val.data[a];
                }
            }
        }
    }
    return VITRO_OK;
}

static void write_be32_raw(uint8_t *dst, uint32_t v) {
    dst[0] = (uint8_t)((v >> 24) & 0xFFU);
    dst[1] = (uint8_t)((v >> 16) & 0xFFU);
    dst[2] = (uint8_t)((v >> 8) & 0xFFU);
    dst[3] = (uint8_t)(v & 0xFFU);
}

static void write_be16_raw(uint8_t *dst, uint16_t v) {
    dst[0] = (uint8_t)((v >> 8) & 0xFFU);
    dst[1] = (uint8_t)(v & 0xFFU);
}

static void test_deterministic_fuzzer(uint64_t *out_checksum) {
    uint64_t rng = FUZZ_SEED;
    uint64_t checksum = 0U;

    byte_writer_t valid_template;
    bw_init(&valid_template, 256U);
    build_full_roundtrip_batch(&valid_template);

    for (uint32_t iter = 0U; iter < FUZZ_ITERATIONS; iter++) {
        uint32_t strategy = iter % 4U;
        size_t len = (size_t)rng_range(&rng, FUZZ_MAX_LEN + 1U);
        uint8_t *buf = (uint8_t *)malloc(len > 0U ? len : 1U);
        ASSERT_TRUE(buf != NULL);

        for (size_t i = 0U; i < len; i++) {
            buf[i] = (uint8_t)(xorshift64star(&rng) & 0xFFU);
        }

        if (strategy == 1U && len >= 8U) {
            /* Valid header + adversarial op_count + random opcodes/payloads */
            buf[0] = VITRO_PROTOCOL_MAGIC_0;
            buf[1] = VITRO_PROTOCOL_MAGIC_1;
            buf[2] = VITRO_PROTOCOL_MAGIC_2;
            buf[3] = VITRO_PROTOCOL_VERSION;
            uint32_t op_cnt = 0U;
            switch (rng_range(&rng, 4U)) {
            case 0U: op_cnt = 0U; break;
            case 1U: op_cnt = rng_range(&rng, 32U); break;
            case 2U: op_cnt = 0xFFFFFFFFU; break;
            default: op_cnt = 0x80000000U | rng_range(&rng, 1024U); break;
            }
            write_be32_raw(buf + 4U, op_cnt);
        } else if (strategy == 2U && len >= 24U) {
            /* Structured adversarial ops: huge lengths & huge/nested prop counts */
            buf[0] = VITRO_PROTOCOL_MAGIC_0;
            buf[1] = VITRO_PROTOCOL_MAGIC_1;
            buf[2] = VITRO_PROTOCOL_MAGIC_2;
            buf[3] = VITRO_PROTOCOL_VERSION;
            uint32_t op_cnt = 1U + rng_range(&rng, 5U);
            write_be32_raw(buf + 4U, op_cnt);

            size_t pos = 8U;
            for (uint32_t op_i = 0U; op_i < op_cnt && pos < len; op_i++) {
                uint8_t opcode = (uint8_t)(1U + rng_range(&rng, 8U));
                buf[pos++] = opcode;
                if (opcode == VITRO_OP_UPDATE_PROPS && pos + 9U <= len) {
                    write_be32_raw(buf + pos, 1U);
                    pos += 4U;
                    uint16_t prop_cnt = (rng_range(&rng, 2U) == 0U)
                        ? 0xFFFFU
                        : (uint16_t)(1U + rng_range(&rng, 100U));
                    write_be16_raw(buf + pos, prop_cnt);
                    pos += 2U;
                    if (pos + 7U <= len) {
                        uint16_t klen = (rng_range(&rng, 2U) == 0U)
                            ? 0xFFFFU
                            : (uint16_t)rng_range(&rng, 16U);
                        write_be16_raw(buf + pos, klen);
                        pos += 2U;
                        if (klen < 16U && pos + klen + 5U <= len) {
                            pos += klen;
                            uint8_t vtype = (uint8_t)rng_range(&rng, 8U);
                            buf[pos++] = vtype;
                            if (vtype == VITRO_VAL_BINARY && pos + 4U <= len) {
                                write_be32_raw(buf + pos, 0xFFFFFFFFU);
                                pos += 4U;
                            } else if (vtype == VITRO_VAL_ATOM && pos + 2U <= len) {
                                write_be16_raw(buf + pos, 0xFFFFU);
                                pos += 2U;
                            }
                        }
                    }
                } else {
                    pos += (size_t)rng_range(&rng, 16U);
                }
            }
        } else if (strategy == 3U && valid_template.len > 0U) {
            /* Mutated valid batch: bit flips, length overwrites, trailing garbage */
            free(buf);
            size_t extra = (size_t)rng_range(&rng, 32U);
            len = valid_template.len + extra;
            buf = (uint8_t *)malloc(len);
            ASSERT_TRUE(buf != NULL);
            memcpy(buf, valid_template.buf, valid_template.len);
            for (size_t i = valid_template.len; i < len; i++) {
                buf[i] = (uint8_t)(xorshift64star(&rng) & 0xFFU);
            }
            uint32_t flips = 1U + rng_range(&rng, 6U);
            for (uint32_t f = 0U; f < flips; f++) {
                size_t idx = (size_t)rng_range(&rng, (uint32_t)len);
                buf[idx] ^= (uint8_t)(1U << rng_range(&rng, 8U));
            }
            if (rng_range(&rng, 3U) == 0U && len > 16U) {
                /* Overwrite an interior 32-bit length with 0xFFFFFFFF */
                size_t idx = 8U + (size_t)rng_range(&rng, (uint32_t)(len - 12U));
                write_be32_raw(buf + idx, 0xFFFFFFFFU);
            }
        }

        int rc = vitro_protocol_decode_batch(buf, len, fuzz_touch_pointers_cb, &checksum);
        checksum ^= (uint64_t)(uint32_t)rc;
        free(buf);
    }

    bw_free(&valid_template);
    *out_checksum = checksum;
}

static int test_plugin_echo_v1(
    const char *method,
    const uint8_t *args_buf,
    size_t args_len,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len,
    void *userdata
) {
    int tag = (userdata != NULL) ? *(const int *)userdata : 0;
    char prefix[32];
    int n = snprintf(prefix, sizeof(prefix), "%s:%d:", method, tag);
    ASSERT_TRUE(n > 0 && (size_t)n < sizeof(prefix));

    size_t needed = (size_t)n + args_len;
    *out_len = needed;
    if (out_buf == NULL || out_cap < needed) {
        return VITRO_ERR_BUFFER_TOO_SMALL;
    }

    memcpy(out_buf, prefix, (size_t)n);
    if (args_len > 0U) {
        memcpy(out_buf + (size_t)n, args_buf, args_len);
    }
    return VITRO_OK;
}

static int test_plugin_echo_v2(
    const char *method,
    const uint8_t *args_buf,
    size_t args_len,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len,
    void *userdata
) {
    (void)method;
    (void)args_buf;
    (void)args_len;
    int tag = (userdata != NULL) ? *(const int *)userdata : 0;
    char tmp[32];
    int n = snprintf(tmp, sizeof(tmp), "v2:%d", tag);
    ASSERT_TRUE(n > 0 && (size_t)n < sizeof(tmp));

    *out_len = (size_t)n;
    if (out_buf == NULL || out_cap < (size_t)n) {
        return VITRO_ERR_BUFFER_TOO_SMALL;
    }
    memcpy(out_buf, tmp, (size_t)n);
    return VITRO_OK;
}

static void test_plugin_registry(void) {
    vitro_plugin_reset();
    ASSERT_EQ_INT(1, VITRO_PLUGIN_ABI_VERSION);
    ASSERT_EQ_INT(64, VITRO_MAX_PLUGINS);
    ASSERT_EQ_INT(-20, VITRO_ERR_NOT_FOUND);
    ASSERT_EQ_SIZE(0U, vitro_plugin_count());

    uint8_t out[64];
    size_t out_len = 999U;

    /* NULL and invalid arguments */
    ASSERT_EQ_INT(VITRO_ERR_NULL_ARG, vitro_plugin_register(NULL, test_plugin_echo_v1, NULL));
    ASSERT_EQ_INT(VITRO_ERR_NULL_ARG, vitro_plugin_register("echo", NULL, NULL));
    ASSERT_EQ_INT(VITRO_ERR_INVALID_ARG, vitro_plugin_register("", test_plugin_echo_v1, NULL));
    ASSERT_EQ_INT(VITRO_ERR_NULL_ARG, vitro_plugin_unregister(NULL));
    ASSERT_EQ_INT(VITRO_ERR_INVALID_ARG, vitro_plugin_unregister(""));
    ASSERT_EQ_INT(VITRO_ERR_NOT_FOUND, vitro_plugin_unregister("missing"));

    ASSERT_EQ_INT(VITRO_ERR_NULL_ARG,
                  vitro_plugin_invoke(NULL, "ping", NULL, 0U, out, sizeof(out), &out_len));
    ASSERT_EQ_INT(VITRO_ERR_NULL_ARG,
                  vitro_plugin_invoke("echo", NULL, NULL, 0U, out, sizeof(out), &out_len));
    ASSERT_EQ_INT(VITRO_ERR_NULL_ARG,
                  vitro_plugin_invoke("echo", "ping", NULL, 0U, out, sizeof(out), NULL));
    ASSERT_EQ_INT(VITRO_ERR_INVALID_ARG,
                  vitro_plugin_invoke("", "ping", NULL, 0U, out, sizeof(out), &out_len));
    ASSERT_EQ_INT(VITRO_ERR_INVALID_ARG,
                  vitro_plugin_invoke("echo", "", NULL, 0U, out, sizeof(out), &out_len));
    ASSERT_EQ_INT(VITRO_ERR_NULL_ARG,
                  vitro_plugin_invoke("echo", "ping", NULL, 4U, out, sizeof(out), &out_len));
    ASSERT_EQ_INT(VITRO_ERR_NULL_ARG,
                  vitro_plugin_invoke("echo", "ping", NULL, 0U, NULL, 4U, &out_len));

    /* Not found */
    out_len = 999U;
    ASSERT_EQ_INT(VITRO_ERR_NOT_FOUND,
                  vitro_plugin_invoke("echo", "ping", NULL, 0U, out, sizeof(out), &out_len));
    ASSERT_EQ_SIZE(0U, out_len);

    /* Register and invoke with buffer-too-small retry */
    int tag1 = 100;
    int tag2 = 200;
    ASSERT_EQ_INT(VITRO_OK, vitro_plugin_register("echo", test_plugin_echo_v1, &tag1));
    ASSERT_EQ_SIZE(1U, vitro_plugin_count());

    const uint8_t args[] = {'h', 'i'};
    out_len = 0U;
    ASSERT_EQ_INT(VITRO_ERR_BUFFER_TOO_SMALL,
                  vitro_plugin_invoke("echo", "say", args, sizeof(args), out, 2U, &out_len));
    ASSERT_EQ_SIZE(10U, out_len); /* "say:100:hi" */

    out_len = 0U;
    ASSERT_EQ_INT(VITRO_ERR_BUFFER_TOO_SMALL,
                  vitro_plugin_invoke("echo", "say", args, sizeof(args), NULL, 0U, &out_len));
    ASSERT_EQ_SIZE(10U, out_len);

    out_len = 0U;
    ASSERT_EQ_INT(VITRO_OK,
                  vitro_plugin_invoke("echo", "say", args, sizeof(args), out, sizeof(out), &out_len));
    ASSERT_EQ_SIZE(10U, out_len);
    ASSERT_TRUE(memcmp(out, "say:100:hi", 10U) == 0);

    /* Duplicate overwrite updates handler & userdata without increasing count */
    ASSERT_EQ_INT(VITRO_OK, vitro_plugin_register("echo", test_plugin_echo_v2, &tag2));
    ASSERT_EQ_SIZE(1U, vitro_plugin_count());

    out_len = 0U;
    ASSERT_EQ_INT(VITRO_OK,
                  vitro_plugin_invoke("echo", "say", args, sizeof(args), out, sizeof(out), &out_len));
    ASSERT_EQ_SIZE(6U, out_len);
    ASSERT_TRUE(memcmp(out, "v2:200", 6U) == 0);

    /* Unregister */
    ASSERT_EQ_INT(VITRO_OK, vitro_plugin_register("other", test_plugin_echo_v1, &tag1));
    ASSERT_EQ_SIZE(2U, vitro_plugin_count());
    ASSERT_EQ_INT(VITRO_OK, vitro_plugin_unregister("echo"));
    ASSERT_EQ_SIZE(1U, vitro_plugin_count());
    ASSERT_EQ_INT(VITRO_ERR_NOT_FOUND, vitro_plugin_unregister("echo"));
    ASSERT_EQ_INT(VITRO_ERR_NOT_FOUND,
                  vitro_plugin_invoke("echo", "say", args, sizeof(args), out, sizeof(out), &out_len));
    ASSERT_EQ_INT(VITRO_OK,
                  vitro_plugin_invoke("other", "ok", NULL, 0U, out, sizeof(out), &out_len));
    ASSERT_EQ_SIZE(7U, out_len);
    ASSERT_TRUE(memcmp(out, "ok:100:", 7U) == 0);
    ASSERT_EQ_INT(VITRO_OK, vitro_plugin_unregister("other"));
    ASSERT_EQ_SIZE(0U, vitro_plugin_count());

    /* Capacity limit (VITRO_MAX_PLUGINS == 64) */
    for (size_t i = 0U; i < (size_t)VITRO_MAX_PLUGINS; i++) {
        char name[32];
        snprintf(name, sizeof(name), "plugin_%zu", i);
        ASSERT_EQ_INT(VITRO_OK, vitro_plugin_register(name, test_plugin_echo_v2, &tag1));
    }
    ASSERT_EQ_SIZE((size_t)VITRO_MAX_PLUGINS, vitro_plugin_count());
    ASSERT_EQ_INT(VITRO_ERR_BUFFER_TOO_SMALL,
                  vitro_plugin_register("plugin_overflow", test_plugin_echo_v2, &tag1));
    ASSERT_EQ_SIZE((size_t)VITRO_MAX_PLUGINS, vitro_plugin_count());
    ASSERT_EQ_INT(VITRO_OK, vitro_plugin_register("plugin_0", test_plugin_echo_v1, &tag2));
    ASSERT_EQ_SIZE((size_t)VITRO_MAX_PLUGINS, vitro_plugin_count());

    vitro_plugin_reset();
    ASSERT_EQ_SIZE(0U, vitro_plugin_count());
}

int main(void) {
    test_roundtrip_and_errors();
    test_encode_all_events();
    size_t trunc_offsets = test_exhaustive_truncation();

    uint64_t fuzz_checksum = 0U;
    test_deterministic_fuzzer(&fuzz_checksum);
    test_plugin_registry();

#if defined(__has_feature)
#if __has_feature(address_sanitizer)
#define VITRO_HAS_ASAN 1
#endif
#endif
#if !defined(VITRO_HAS_ASAN) && defined(__SANITIZE_ADDRESS__)
#define VITRO_HAS_ASAN 1
#endif

    const char *sanitizer_mode =
#if defined(VITRO_HAS_ASAN)
        "ASan+UBSan";
#else
        "UBSan";
#endif
    printf("vitro_protocol C %s gate PASSED: "
           "7 opcodes + 7 value types + 10 events + %zu truncations + "
           "%u fuzz inputs (checksum=0x%016" PRIx64 ")\n",
           sanitizer_mode, trunc_offsets, FUZZ_ITERATIONS, fuzz_checksum);
    return 0;
}
