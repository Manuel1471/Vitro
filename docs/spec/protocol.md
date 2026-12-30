# Vitro Binary Wire Protocol Specification (v1)

This document defines the binary wire protocol between the pure-Elixir Vitro runtime and native platform backends (NIFs, Ports, or OS renderer bridges).

All multi-byte integers and IEEE 754 floating-point values are encoded in **Big-Endian (network byte order)**.

---

## 1. Frame Structure

Every mutation packet sent from Elixir to the native backend is framed with an 8-byte header followed by `op_count` contiguous operations:

```text
+---+---+---+---+----------------+
| 'V' | 'T' | 'R' | version (u8) | op_count (u32, BE) |
+---+---+---+---+----------------+
|<--------- 4 bytes ------------>|<----- 4 bytes --->|
|<-------------------- 8 bytes --------------------->|
```

Bitstring layout:

```elixir
<<"VTR", version::8, op_count::big-unsigned-32, ops_payload::binary>>
```

- **Magic**: `<<"VTR">>` (`0x56, 0x54, 0x52`)
- **Version**: `1` (`0x01`)
- **`op_count`**: Unsigned 32-bit integer specifying the exact number of operations in `ops_payload`.

---

## 2. Mutation Opcodes (Elixir -> Native OS Backend)

Mutation opcodes occupy range `0x01..0x7F`.

| Opcode | Name           | Wire Format |
| ------ | -------------- | ----------- |
| `0x01` | `CREATE_NODE`  | `<<0x01, node_id::32, primitive_tag::8>>` |
| `0x02` | `UPDATE_PROPS` | `<<0x02, node_id::32, prop_count::16, props::binary>>` |
| `0x03` | `SET_FRAME`    | `<<0x03, node_id::32, x::float-32, y::float-32, w::float-32, h::float-32>>` |
| `0x04` | `INSERT_CHILD` | `<<0x04, parent_id::32, child_id::32, index::32>>` |
| `0x05` | `REMOVE_NODE`  | `<<0x05, parent_id::32, child_id::32>>` |
| `0x06` | `DESTROY_NODE` | `<<0x06, node_id::32>>` |
| `0x07` | `COMMIT_BATCH` | `<<0x07, batch_id::32>>` |

*(All integer fields are unsigned big-endian unless explicitly noted as `signed` or `float`.)*

### 2.1 `0x01` `CREATE_NODE`

```elixir
<<0x01, node_id::32, primitive_tag::8>>
```

- Creates a native node identified by `node_id` (`u32`, non-zero) of type `primitive_tag` (`0x01..0x07`, see `primitives.md`).

### 2.2 `0x02` `UPDATE_PROPS`

```elixir
<<0x02, node_id::32, prop_count::16, props::binary>>
```

Each entry in `props` (`prop_count` total entries) is encoded as:

```elixir
<<key_len::16, key::binary-size(key_len), val_type::8, payload::binary>>
```

- `key`: UTF-8 property name bytes (e.g., `"background_color"`).

#### Property Value Types (`val_type`)

| `val_type` | Type Name       | Payload Layout                                  | Notes |
| ---------- | --------------- | ----------------------------------------------- | ----- |
| `0x00`     | `nil`           | *(0 bytes)*                                     | Unsets / resets to default |
| `0x01`     | `bool`          | `<<val::8>>` (`0` = `false`, `1` = `true`)      | Any non-zero value invalid or normalized per validation rules |
| `0x02`     | `int64`         | `<<val::signed-64>>`                            | Signed 64-bit integer |
| `0x03`     | `float64`       | `<<val::float-64>>`                             | IEEE 754 double-precision float |
| `0x04`     | `binary/string` | `<<len::32, bytes::binary-size(len)>>`          | UTF-8 string or raw binary |
| `0x05`     | `atom`          | `<<len::16, utf8::binary-size(len)>>`           | Decoded safely on BEAM via `String.to_existing_atom/1` |
| `0x06`     | `rgba`          | `<<r::8, g::8, b::8, a::8>>`                    | 8-bit per channel RGBA color |

### 2.3 `0x03` `SET_FRAME`

```elixir
<<0x03, node_id::32, x::float-32, y::float-32, w::float-32, h::float-32>>
```

- Sets the computed bounding frame of `node_id` in logical points relative to its parent's content origin:
  - `x`, `y`: Origin coordinates (`float-32`)
  - `w`, `h`: Width and height (`float-32`, `>= 0.0`)

### 2.4 `0x04` `INSERT_CHILD`

```elixir
<<0x04, parent_id::32, child_id::32, index::32>>
```

- Inserts `child_id` into `parent_id`'s child list at 0-based `index`.

### 2.5 `0x05` `REMOVE_NODE`

```elixir
<<0x05, parent_id::32, child_id::32>>
```

- Detaches `child_id` from `parent_id` without destroying `child_id`.

### 2.6 `0x06` `DESTROY_NODE`

```elixir
<<0x06, node_id::32>>
```

- Destroys `node_id` and releases all associated native resources.

### 2.7 `0x07` `COMMIT_BATCH`

```elixir
<<0x07, batch_id::32>>
```

- Marks the end of an atomic UI update transaction identified by `batch_id`, flushing pending layout/property/tree changes to the native compositor.

---

## 3. Event Opcodes (Native OS Backend -> Elixir)

Event opcodes occupy range `0x80..0xFF` (high bit `1` set to clearly distinguish incoming OS events from outgoing mutations).

| Opcode | Name            | Wire Format |
| ------ | --------------- | ----------- |
| `0x81` | `POINTER_DOWN`  | `<<0x81, node_id::32, x::float-32, y::float-32, button::8, modifiers::8>>` |
| `0x82` | `POINTER_UP`    | `<<0x82, node_id::32, x::float-32, y::float-32, button::8, modifiers::8>>` |
| `0x83` | `POINTER_MOVE`  | `<<0x83, node_id::32, x::float-32, y::float-32, button::8, modifiers::8>>` |
| `0x84` | `KEY_DOWN`      | `<<0x84, node_id::32, key_code::32, modifiers::8, text_len::16, text::binary-size(text_len)>>` |
| `0x85` | `KEY_UP`        | `<<0x85, node_id::32, key_code::32, modifiers::8, text_len::16, text::binary-size(text_len)>>` |
| `0x86` | `TEXT_CHANGED`  | `<<0x86, node_id::32, text_len::32, text::binary-size(text_len)>>` |
| `0x87` | `FOCUS_CHANGED` | `<<0x87, node_id::32, focused::8>>` |
| `0x88` | `SCROLL`        | `<<0x88, node_id::32, scroll_x::float-32, scroll_y::float-32>>` |
| `0x89` | `WINDOW_RESIZE` | `<<0x89, node_id::32, width::float-32, height::float-32>>` |
| `0x8A` | `WINDOW_CLOSE`  | `<<0x8A, node_id::32>>` |

### Event Field Conventions

- **`button` (`u8`)**: `0` = none/unspecified, `1` = primary (left), `2` = secondary (right), `3` = middle/auxiliary.
- **`modifiers` (`u8` bitmask)**:
  - Bit `0` (`0x01`): Shift
  - Bit `1` (`0x02`): Control
  - Bit `2` (`0x04`): Alt / Option
  - Bit `3` (`0x08`): Super / Command / Meta
- **`focused` (`u8`)**: `0` = blurred/lost focus, `1` = focused.
- **`x`, `y` (`float-32`)**: Pointer coordinates in logical points relative to `node_id`'s frame origin.
- **`text`**: UTF-8 encoded string (may be empty, `text_len == 0`, for non-character keys).

---

## 4. Protocol Invariants & Error Handling Guarantees

1. **Zero-Crash Decoder Guarantee**:
   - Malformed, truncated, oversized, or corrupted binary frames arriving from a native backend **must never crash the BEAM process** (no uncaught `MatchError`, `FunctionClauseError`, or `ArgumentError` escaping the decoder).
   - All decode entry points must return explicit `{:ok, ...}` or `{:error, reason}` tuples.

2. **Atom Table Exhaustion Protection**:
   - Decoding `0x05` (`atom`) **must** use `String.to_existing_atom/1` wrapped in an `ArgumentError` handler (or an explicit allowlist lookup) so untrusted or corrupt bytes cannot allocate new atoms in the BEAM atom table. Unknown atoms must yield `{:error, {:unknown_atom, utf8}}`.

3. **Exact Framing & Bounds Validation**:
   - Magic bytes must equal `"VTR"` and `version` must equal `1`; unsupported versions return `{:error, {:unsupported_version, version}}`.
   - Every length-prefixed field (`key_len`, `len`, `text_len`) must be validated against remaining binary byte size before slicing/matching, and trailing garbage or mismatched `op_count` must return `{:error, reason}` rather than silently dropping data.

4. **Finite Floating-Point Expectations**:
   - Encoders and decoders operate on IEEE 754 `float-32` / `float-64`. Non-finite values (`NaN`, `Infinity`) in native/wire streams must not cause runtime exceptions during decoding.

5. **Zero-Copy & Iolist Efficiency**:
   - Outgoing mutation encoders should construct `iolist()` payloads without intermediate binary concatenation until transmission at the port/NIF boundary.
   - Incoming event decoders should rely on binary pattern matching (`<<...>>`) to extract sub-binaries without unnecessary copying.

6. **Idempotent & Ordered Mutation Semantics**:
   - Operations within a frame execute strictly in sequential order (`0..op_count - 1`).
   - Node ID `0` is reserved and invalid for `CREATE_NODE` and target operations.
