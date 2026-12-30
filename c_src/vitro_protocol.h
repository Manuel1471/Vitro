#ifndef VITRO_PROTOCOL_H
#define VITRO_PROTOCOL_H

#include "vitro_driver.h"

#ifdef __cplusplus
extern "C" {
#endif

#define VITRO_PROTOCOL_MAGIC_0 'V'
#define VITRO_PROTOCOL_MAGIC_1 'T'
#define VITRO_PROTOCOL_MAGIC_2 'R'
#define VITRO_PROTOCOL_VERSION 1U
#define VITRO_PROTOCOL_HEADER_SIZE 8U

typedef enum vitro_protocol_error {
    VITRO_OK = 0,
    VITRO_ERR_NULL_ARG = -1,
    VITRO_ERR_TRUNCATED = -2,
    VITRO_ERR_INVALID_MAGIC = -3,
    VITRO_ERR_UNSUPPORTED_VERSION = -4,
    VITRO_ERR_TRAILING_BYTES = -5,
    VITRO_ERR_UNKNOWN_OPCODE = -6,
    VITRO_ERR_INVALID_PRIMITIVE = -7,
    VITRO_ERR_UNKNOWN_VAL_TYPE = -8,
    VITRO_ERR_INVALID_BOOL = -9,
    VITRO_ERR_INVALID_FLOAT = -10,
    VITRO_ERR_UNKNOWN_EVENT = -11,
    VITRO_ERR_BUFFER_TOO_SMALL = -12,
    VITRO_ERR_ALLOC = -13
} vitro_protocol_error_t;

/*
 * Decodes a Big-Endian v1 mutation batch frame ("VTR", version=1, op_count, ops...).
 * Pointers inside vitro_prop_t and vitro_val_t borrow directly into `buf` and are
 * only valid for the duration of the `cb` invocation (and lifetime of `buf`).
 *
 * Returns 0 (VITRO_OK) on success, a negative error code on malformed input,
 * or any non-zero value returned by `cb`.
 */
int vitro_protocol_decode_batch(
    const uint8_t *buf,
    size_t len,
    vitro_op_cb cb,
    void *userdata
);

/*
 * Encodes a single native OS event (0x81..0x8A) in Big-Endian wire format.
 * On success, writes `*out_len` bytes into `out_buf` and returns VITRO_OK (0).
 * If `out_cap` is insufficient and `out_len` is non-NULL, sets `*out_len` to the
 * required size and returns VITRO_ERR_BUFFER_TOO_SMALL.
 */
int vitro_protocol_encode_event(
    const vitro_event_t *ev,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len
);

#ifdef __cplusplus
}
#endif

#endif /* VITRO_PROTOCOL_H */
