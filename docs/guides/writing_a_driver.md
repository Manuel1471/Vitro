# Writing a Vitro Platform Driver

This guide explains how to implement a new platform rendering and input driver against Vitro's Elixir `Vitro.Driver` behaviour and frozen C ABI v1 (`c_src/vitro_driver.h`).

---

## 1. Two-Layer Driver Contract

Every Vitro driver consists of:

1. **An Elixir `Vitro.Driver` module** (`lib/vitro/driver/<platform>.ex`) implementing 3 callbacks:
   - `apply_batch(driver, batch_iodata) :: :ok | {:error, term()}`
   - `measure_text(driver, queries) :: {:ok, [Vitro.TextMetrics.Result.t()]} | {:error, term()}`
   - `subscribe(driver, pid) :: :ok`
2. **A native OS backend** linked against `c_src/vitro_driver.h` and `c_src/vitro_protocol.c` that:
   - Decodes `"VTR"` v1 batches via `vitro_protocol_decode_batch/4`
   - Renders and lays out the 7 primitives (`0x01..0x07`)
   - Encodes OS input/lifecycle events (`0x81..0x8A`) via `vitro_protocol_encode_event/4`
   - Optionally implements `vitro_measure_text_batch/3` for native OS font measurement

All layout math, diffing, theming, and widget state stay in Elixir. Your native driver only manages native OS surfaces/views, paint properties, and raw input events.

---

## 2. Implementing the Native Backend in C

### 2.1 Reuse `vitro_protocol.c`

Never write a custom binary wire parser. Compile `c_src/vitro_protocol.c` directly into your driver binary or shared library and call:

```c
#include "vitro_driver.h"
#include "vitro_protocol.h"

static int on_op(const vitro_op_t *op, void *userdata) {
    MyDriver *drv = (MyDriver *)userdata;

    switch (op->type) {
    case VITRO_OP_CREATE_NODE:
        return my_create_node(drv, op->as.create_node.node_id, op->as.create_node.primitive);

    case VITRO_OP_UPDATE_PROPS:
        return my_update_props(drv, op->as.update_props.node_id,
                               op->as.update_props.props, op->as.update_props.prop_count);

    case VITRO_OP_SET_FRAME:
        return my_set_frame(drv, op->as.set_frame.node_id,
                            op->as.set_frame.x, op->as.set_frame.y,
                            op->as.set_frame.w, op->as.set_frame.h);

    case VITRO_OP_INSERT_CHILD:
        return my_insert_child(drv, op->as.insert_child.parent_id,
                               op->as.insert_child.child_id, op->as.insert_child.index);

    case VITRO_OP_REMOVE_NODE:
        return my_remove_node(drv, op->as.remove_node.parent_id, op->as.remove_node.child_id);

    case VITRO_OP_DESTROY_NODE:
        return my_destroy_node(drv, op->as.destroy_node.node_id);

    case VITRO_OP_COMMIT_BATCH:
        return my_commit_batch(drv, op->as.commit_batch.batch_id);
    }
    return 0;
}
```

And invoke:

```c
int rc = vitro_protocol_decode_batch(buf, len, on_op, drv);
```

### 2.2 Critical ABI Rules

1. **Zero-Copy Pointer Borrowing:** Inside `on_op`, `prop->key`, `prop->value.as.binary_val.data`, and `prop->value.as.atom_val.data` point directly into `buf` and are **not NUL-terminated**. Copy any string/binary you need to retain past the callback using `key_len` / `len`.
2. **Coordinate System:** `VITRO_OP_SET_FRAME` passes `{x, y, w, h}` in **logical points** relative to the parent's top-left origin (`y` increases downward). Platform backends with flipped coordinates (like macOS AppKit) should use flipped view containers or transform coordinates locally.
3. **Node Lifecycle:**
   - `node_id == 0` is reserved/invalid.
   - `VITRO_OP_REMOVE_NODE` detaches `child_id` from `parent_id` **without destroying it** (supporting reparenting).
   - `VITRO_OP_DESTROY_NODE` detaches if attached and frees native resources for that node (and any children if destroyed out-of-order).
   - Stage visual invalidation until `VITRO_OP_COMMIT_BATCH` so each frame updates atomically.

### 2.3 The 7 Primitives to Support

See [Native Primitives Specification](../spec/primitives.md) for full property schemas:

| Tag | `vitro_primitive_t` | Native Mapping Responsibilities |
| --- | --- | --- |
| `1` | `VITRO_PRIM_WINDOW` | OS window, title, resizable, visible, background color, resize/close events |
| `2` | `VITRO_PRIM_VIEW` | Generic container: background color, border color/width/radius, opacity, clip, visible, z_index, pointer/focus events |
| `3` | `VITRO_PRIM_TEXT` | Styled text display: `content`, `font_family`, `font_size`, `font_weight`, `color`, `align`, `line_height`, `max_lines`, `selectable` |
| `4` | `VITRO_PRIM_TEXT_INPUT` | Editable text field: `value`, `placeholder`, `placeholder_color`, `multiline`, `secure`, `disabled`, `max_length`, `TEXT_CHANGED` / `FOCUS_CHANGED` / key events |
| `5` | `VITRO_PRIM_IMAGE` | Image view: `source`, `fit` (`contain`, `cover`, `fill`, `none`), `opacity`, `border_radius` |
| `6` | `VITRO_PRIM_SCROLL_VIEW` | Clipped scroll container: `direction`, `scroll_x`, `scroll_y`, `content_width`, `content_height`, `show_scrollbars`, `SCROLL` events |
| `7` | `VITRO_PRIM_CANVAS` | 2D drawing surface: `commands` binary, `antialias`, pointer events |

### 2.4 Emitting Events Back to Elixir

Construct a `vitro_event_t` and encode it with `vitro_protocol_encode_event/4`:

```c
vitro_event_t ev = {
    .type = VITRO_EVENT_POINTER_DOWN,
    .node_id = target_node_id,
    .as.pointer = {
        .x = local_x,
        .y = local_y,
        .button = VITRO_BUTTON_PRIMARY,
        .modifiers = current_modifiers
    }
};

uint8_t buf[512];
size_t out_len = 0;
if (vitro_protocol_encode_event(&ev, buf, sizeof(buf), &out_len) == VITRO_OK) {
    send_packet_to_beam(buf, out_len);
}
```

If `out_len > sizeof(buf)` (e.g., long `VITRO_EVENT_TEXT_CHANGED`), `vitro_protocol_encode_event` returns `VITRO_ERR_BUFFER_TOO_SMALL` and writes the exact required size into `out_len` so you can allocate dynamically and retry.

### 2.5 Main-Thread Event Loop Model

Desktop and mobile OS toolkits require UI mutations and event loops on the OS main thread. Two proven integration patterns are supported:

- **Out-of-process Host (`Port` `{:packet, 4}`):** Recommended for desktop OSes (used by `c_src/macos/vitro_macos_host.m`). The native executable runs the OS main loop on thread 0, reads 4-byte BE length-prefixed batches from `stdin` on a worker thread, dispatches `vitro_protocol_decode_batch` synchronously to the main thread, and writes 4-byte BE length-prefixed events to `stdout`.
- **Embedded Host / Mobile:** The native app owns the main thread, initializes ERTS/BEAM on a background thread (or links a NIF/port bridge), and dispatches batches onto the platform main looper (`dispatch_async(dispatch_get_main_queue(), ...)` on iOS, `ALooper`/Handler on Android).

### 2.6 Native Text Measurement

Implement `vitro_measure_text_batch(queries, count, out_results)` using the platform font engine (CoreText, Pango, DirectWrite, Android StaticLayout). Populate `width`, `height`, `baseline`, and `line_count` in logical points, treating `max_width < 0` as unbounded (`:infinity`).

---

## 3. Implementing the Elixir Driver Module

Your Elixir `GenServer` implements `Vitro.Driver`:

```elixir
defmodule MyPlatform.Driver do
  use GenServer
  @behaviour Vitro.Driver

  alias Vitro.Protocol.Event
  alias Vitro.TextMetrics.{Cache, MonospaceMeasurer}

  @impl Vitro.Driver
  def apply_batch(driver, batch_iodata) do
    binary = IO.iodata_to_binary(batch_iodata)
    GenServer.call(driver, {:apply_batch, binary})
  end

  @impl Vitro.Driver
  def measure_text(driver, queries) when is_list(queries) do
    GenServer.call(driver, {:measure_text, queries})
  end

  @impl Vitro.Driver
  def subscribe(driver, pid) when is_pid(pid) do
    GenServer.call(driver, {:subscribe, pid})
  end
end
```

Key requirements for the Elixir side:
- Monitor subscribed PIDs with `Process.monitor/1` and clean up on `:DOWN`.
- Decode incoming event binaries via `Vitro.Protocol.Event.decode/1` and broadcast `{:vitro_event, event}` to every subscriber.
- Support a headless test mode (like `launch_host: false` in `Vitro.Driver.MacOS`) so CI tests can verify text caching, subscriber lifecycle, and contract compliance without a display server.

---

## 4. Testing Your Driver

1. Verify C compilation with strict warnings (`-Wall -Wextra -Werror`) against `c_src/vitro_driver.h` and `c_src/vitro_protocol.h`.
2. Validate protocol compatibility against `Vitro.Protocol` and `Vitro.Protocol.Event` roundtrips.
3. Run your driver with `Vitro.Runtime` (and `Vitro.Driver.Memory` as a behavioral reference) across mount, partial update, resize, text change, pointer click, and destroy batches.
