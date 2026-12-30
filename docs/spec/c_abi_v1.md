# Vitro C ABI v1 Specification (Frozen)

**ABI Version:** `VITRO_ABI_VERSION` = `1`  
**Header Files:** `c_src/vitro_driver.h`, `c_src/vitro_protocol.h`  
**Status:** Frozen for v1.0 (`VITRO_ABI_VERSION 1`)

This document is the formal specification of Vitro's stable C Application Binary Interface (v1) between the Erlang BEAM runtime (via NIFs or stdio host processes) and native OS drivers.

---

## 1. ABI Versioning & Freeze Guarantees

```c
#define VITRO_ABI_VERSION 1
```

Under `VITRO_ABI_VERSION == 1`:

1. Existing enum discriminants (`vitro_primitive_t`, `vitro_val_type_t`, `vitro_op_type_t`, `vitro_event_type_t`, `vitro_pointer_button`, `vitro_modifier_mask`, `vitro_font_weight`, `vitro_protocol_error_t`) **must never change**.
2. Existing struct field order, types, and union member layouts (`vitro_rgba_t`, `vitro_val_t`, `vitro_prop_t`, `vitro_op_t`, `vitro_event_t`, `vitro_text_query_t`, `vitro_text_result_t`) **must remain binary-compatible**.
3. `vitro_driver.h` and `vitro_protocol.h` compile cleanly under C11 (`-std=c11`) and Objective-C / C++ (`#ifdef __cplusplus extern "C"`).
4. Zero third-party header dependencies: only standard C headers (`<stdbool.h>`, `<stddef.h>`, `<stdint.h>`) are required by `vitro_driver.h`.

---

## 2. Enumerations & Constants

### 2.1 Native Primitives (`vitro_primitive_t`)

```c
typedef enum vitro_primitive {
    VITRO_PRIM_WINDOW      = 1,
    VITRO_PRIM_VIEW        = 2,
    VITRO_PRIM_TEXT        = 3,
    VITRO_PRIM_TEXT_INPUT  = 4,
    VITRO_PRIM_IMAGE       = 5,
    VITRO_PRIM_SCROLL_VIEW = 6,
    VITRO_PRIM_CANVAS      = 7
} vitro_primitive_t;
```

### 2.2 Property Value Types (`vitro_val_type_t`)

```c
typedef enum vitro_val_type {
    VITRO_VAL_NIL     = 0,
    VITRO_VAL_BOOL    = 1,
    VITRO_VAL_INT64   = 2,
    VITRO_VAL_FLOAT64 = 3,
    VITRO_VAL_BINARY  = 4,
    VITRO_VAL_ATOM    = 5,
    VITRO_VAL_RGBA    = 6
} vitro_val_type_t;
```

### 2.3 Mutation Opcodes (`vitro_op_type_t`)

Mutation opcodes occupy `0x01..0x07` (subset of `0x01..0x7F`):

```c
typedef enum vitro_op_type {
    VITRO_OP_CREATE_NODE  = 0x01,
    VITRO_OP_UPDATE_PROPS = 0x02,
    VITRO_OP_SET_FRAME    = 0x03,
    VITRO_OP_INSERT_CHILD = 0x04,
    VITRO_OP_REMOVE_NODE  = 0x05,
    VITRO_OP_DESTROY_NODE = 0x06,
    VITRO_OP_COMMIT_BATCH = 0x07
} vitro_op_type_t;
```

### 2.4 Event Opcodes (`vitro_event_type_t`)

Event opcodes occupy `0x81..0x8A` (high bit `0x80` set):

```c
typedef enum vitro_event_type {
    VITRO_EVENT_POINTER_DOWN  = 0x81,
    VITRO_EVENT_POINTER_UP    = 0x82,
    VITRO_EVENT_POINTER_MOVE  = 0x83,
    VITRO_EVENT_KEY_DOWN      = 0x84,
    VITRO_EVENT_KEY_UP        = 0x85,
    VITRO_EVENT_TEXT_CHANGED  = 0x86,
    VITRO_EVENT_FOCUS_CHANGED = 0x87,
    VITRO_EVENT_SCROLL        = 0x88,
    VITRO_EVENT_WINDOW_RESIZE = 0x89,
    VITRO_EVENT_WINDOW_CLOSE  = 0x8A
} vitro_event_type_t;
```

### 2.5 Pointer Buttons, Modifier Masks, and Font Weights

```c
enum vitro_pointer_button {
    VITRO_BUTTON_NONE      = 0,
    VITRO_BUTTON_PRIMARY   = 1,
    VITRO_BUTTON_SECONDARY = 2,
    VITRO_BUTTON_MIDDLE    = 3
};

enum vitro_modifier_mask {
    VITRO_MOD_SHIFT = 0x01,
    VITRO_MOD_CTRL  = 0x02,
    VITRO_MOD_ALT   = 0x04,
    VITRO_MOD_SUPER = 0x08
};

enum vitro_font_weight {
    VITRO_FONT_WEIGHT_REGULAR  = 0,
    VITRO_FONT_WEIGHT_BOLD     = 1,
    VITRO_FONT_WEIGHT_MEDIUM   = 2,
    VITRO_FONT_WEIGHT_LIGHT    = 3,
    VITRO_FONT_WEIGHT_SEMIBOLD = 4
};
```

### 2.6 Wire Framing Constants & Error Codes (`c_src/vitro_protocol.h`)

```c
#define VITRO_PROTOCOL_MAGIC_0 'V'
#define VITRO_PROTOCOL_MAGIC_1 'T'
#define VITRO_PROTOCOL_MAGIC_2 'R'
#define VITRO_PROTOCOL_VERSION 1U
#define VITRO_PROTOCOL_HEADER_SIZE 8U

typedef enum vitro_protocol_error {
    VITRO_OK                      = 0,
    VITRO_ERR_NULL_ARG            = -1,
    VITRO_ERR_TRUNCATED           = -2,
    VITRO_ERR_INVALID_MAGIC       = -3,
    VITRO_ERR_UNSUPPORTED_VERSION = -4,
    VITRO_ERR_TRAILING_BYTES      = -5,
    VITRO_ERR_UNKNOWN_OPCODE      = -6,
    VITRO_ERR_INVALID_PRIMITIVE   = -7,
    VITRO_ERR_UNKNOWN_VAL_TYPE    = -8,
    VITRO_ERR_INVALID_BOOL        = -9,
    VITRO_ERR_INVALID_FLOAT       = -10,
    VITRO_ERR_UNKNOWN_EVENT       = -11,
    VITRO_ERR_BUFFER_TOO_SMALL    = -12,
    VITRO_ERR_ALLOC               = -13
} vitro_protocol_error_t;
```

| Error Code | Value | Meaning |
| --- | --- | --- |
| `VITRO_OK` | `0` | Operation succeeded |
| `VITRO_ERR_NULL_ARG` | `-1` | Required pointer argument was `NULL` |
| `VITRO_ERR_TRUNCATED` | `-2` | Input buffer ended before frame/op/event completed |
| `VITRO_ERR_INVALID_MAGIC` | `-3` | Header magic bytes were not `"VTR"` |
| `VITRO_ERR_UNSUPPORTED_VERSION` | `-4` | Header version byte != `1` |
| `VITRO_ERR_TRAILING_BYTES` | `-5` | Unparsed bytes remained after `op_count` operations |
| `VITRO_ERR_UNKNOWN_OPCODE` | `-6` | Mutation opcode outside `0x01..0x07` |
| `VITRO_ERR_INVALID_PRIMITIVE` | `-7` | Primitive tag outside `1..7` |
| `VITRO_ERR_UNKNOWN_VAL_TYPE` | `-8` | Property value type outside `0..6` |
| `VITRO_ERR_INVALID_BOOL` | `-9` | Boolean payload byte was neither `0` nor `1` |
| `VITRO_ERR_INVALID_FLOAT` | `-10` | Non-finite IEEE 754 float (`NaN` or `Inf`) encountered |
| `VITRO_ERR_UNKNOWN_EVENT` | `-11` | Event type outside `0x81..0x8A` |
| `VITRO_ERR_BUFFER_TOO_SMALL` | `-12` | Output buffer capacity smaller than required `*out_len` |
| `VITRO_ERR_ALLOC` | `-13` | Heap allocation failure (e.g. > `64` props or query array) |

---

## 3. Structs, Unions, and Callbacks

### 3.1 Property Values & Properties

```c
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
```

Note: `key`, `binary_val.data`, and `atom_val.data` are **length-delimited** and **not guaranteed to be NUL-terminated**. Drivers must always respect `key_len` / `len`.

### 3.2 Mutation Operation (`vitro_op_t`)

```c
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
```

### 3.3 OS Input / Lifecycle Event (`vitro_event_t`)

```c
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
```

For `VITRO_EVENT_WINDOW_CLOSE` (`0x8A`), only `type` and `node_id` are read; the `as` union is unused.

### 3.4 Text Measurement (`vitro_text_query_t`, `vitro_text_result_t`)

```c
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
```

### 3.5 Callbacks & Entry Points

```c
typedef int (*vitro_op_cb)(const vitro_op_t *op, void *userdata);
typedef void (*vitro_event_cb)(const vitro_event_t *event, void *userdata);

int vitro_protocol_decode_batch(
    const uint8_t *buf,
    size_t len,
    vitro_op_cb cb,
    void *userdata
);

int vitro_protocol_encode_event(
    const vitro_event_t *ev,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len
);

int vitro_measure_text_batch(
    const vitro_text_query_t *queries,
    size_t count,
    vitro_text_result_t *out_results
);
```

---

## 4. Zero-Copy Borrowing & Memory Lifetime Guarantees

Vitro's C protocol layer is designed for zero-copy decoding and minimal heap allocations:

1. **Mutation Batch Borrowing (`vitro_protocol_decode_batch`):**
   - `buf` is read in-place via a cursor (`vitro_cursor_t`) decoding Big-Endian fields without mutating or duplicating the batch buffer.
   - Inside `vitro_op_cb`:
     - `op->as.update_props.props[i].key` points directly into `buf`.
     - `op->as.update_props.props[i].value.as.binary_val.data` points directly into `buf`.
     - `op->as.update_props.props[i].value.as.atom_val.data` points directly into `buf`.
   - **Lifetime rule:** Borrowed pointers and the `props` array itself are valid **only during the synchronous `vitro_op_cb` callback invocation** (and while `buf` remains alive). Drivers that retain strings, keys, or canvas command buffers after returning from `vitro_op_cb` **must** copy them into driver-owned storage.
   - **Stack fast-path:** `decode_update_props` uses a stack buffer of `VITRO_STACK_PROPS_CAP` (`64`) `vitro_prop_t` entries and only falls back to `malloc`/`free` when `prop_count > 64`.
   - **Early abort:** Returning any non-zero integer from `cb` halts batch decoding immediately and propagates that exact return code from `vitro_protocol_decode_batch`.

2. **NIF Binary Borrowing (`c_src/vitro_nif.c`):**
   - `validate_batch/1` uses `enif_inspect_binary` to obtain a read-only pointer directly to the BEAM binary payload and passes it straight to `vitro_protocol_decode_batch` with zero copies.
   - `measure_text_batch/1` inspects each query's `text` and `font_family` binaries via `enif_inspect_binary` (again zero-copy) and uses a stack array for up to `VITRO_NIF_STACK_QUERIES` (`16`) queries before falling back to `enif_alloc`/`enif_free`.
   - `vitro_measure_text_batch` must be **thread-safe** because BEAM scheduler threads may call the NIF concurrently.

3. **Event Encoding (`vitro_protocol_encode_event`):**
   - Caller supplies `out_buf` (typically a stack buffer such as 512 bytes) and `out_cap`.
   - If `out_cap` is smaller than the encoded event, `vitro_protocol_encode_event` writes the exact required byte length to `*out_len` and returns `VITRO_ERR_BUFFER_TOO_SMALL` (`-12`) without writing out of bounds.
   - Pointers in `ev->as.key.text` and `ev->as.text_changed.text` only need to remain valid until `vitro_protocol_encode_event` returns.

4. **Finite Float Enforcement:**
   - Both `vitro_protocol_decode_batch` (`VITRO_OP_SET_FRAME`, `VITRO_VAL_FLOAT64`) and `vitro_protocol_encode_event` (`pointer`, `scroll`, `window_resize`) validate `isfinite(...)`, returning `VITRO_ERR_INVALID_FLOAT` (`-10`) on `NaN` or `Infinity`.

---

## 5. NIF & Host Process Integration

Vitro supports two complementary native integration boundaries over C ABI v1:

### 5.1 In-Process BEAM NIF (`Elixir.Vitro.Driver.MacOS.NIF`)

Implemented in `c_src/vitro_nif.c` and compiled to `priv/vitro_macos_nif.so`, exposing:

| Elixir Function | C NIF Function | Purpose |
| --- | --- | --- |
| `abi_version/0` | `nif_abi_version` | Returns `VITRO_ABI_VERSION` (`1`) |
| `validate_batch/1` | `nif_validate_batch` | Zero-copy validation of a `"VTR"` v1 binary batch via `vitro_protocol_decode_batch`; returns `:ok` or `{:error, int_rc}` |
| `measure_text_batch/1` | `nif_measure_text_batch` | Takes list of `{text, font_family, font_size, font_weight_int, max_width_or_neg1, line_height}` tuples; calls `vitro_measure_text_batch`; returns `{:ok, [{w, h, baseline, line_count}, ...]}` or `{:error, int_rc}` |

### 5.2 Out-of-Process Main-Thread Host (`Port` `{:packet, 4}`)

On platforms where the OS UI toolkit owns the process main thread (e.g. macOS `NSApplication` in `c_src/macos/vitro_macos_host.m`), Vitro runs a thin native host binary spawned via Erlang `Port.open({:spawn_executable, host_path}, [:binary, {:packet, 4}, :exit_status])`:

- **Elixir -> Host (`stdin`)**: 4-byte Big-Endian packet length prefix followed by a complete `"VTR"` v1 mutation batch. A background reader thread reads frames (bounded by `VITRO_HOST_MAX_FRAME_SIZE`, 64 MiB) and synchronously dispatches `vitro_protocol_decode_batch` onto the OS main thread (`dispatch_sync(dispatch_get_main_queue(), ...)`).
- **Host -> Elixir (`stdout`)**: On UI input/window events, the OS driver invokes `vitro_event_cb`, which encodes `vitro_event_t` via `vitro_protocol_encode_event` and writes a 4-byte Big-Endian length prefix + event bytes to `stdout` guarded by a mutex.
- **Fault isolation**: Because business logic never runs inside the host and protocol validation rejects corrupt packets without crashing, OS driver failures cannot corrupt BEAM state, and exiting stdin cleanly terminates the host event loop.
