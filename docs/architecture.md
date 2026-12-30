# Vitro Architecture Guide

Vitro is a pure-Elixir, zero-dependency cross-platform native UI framework built for the BEAM. Rather than embedding a browser engine or WebView, Vitro keeps **90%+ of the framework in pure Elixir** and talks to a minimal OS native driver over a frozen C ABI (`VITRO_ABI_VERSION 1`) using **7 native UI primitives**.

---

## 1. Design Principles

1. **Pure Elixir Brain:** State management, OTP supervision, declarative UI trees, incremental diffing, Flexbox layout, themes, widgets, virtualization, animation, routing, and accessibility live in Elixir.
2. **Thin, Stateless Native Driver:** Native platform code (`c_src/`) contains zero application logic. It translates 7 primitive opcodes into native OS views and streams raw input/lifecycle events back to Elixir.
3. **120 Hz Frame Budget (`< 8 ms`):** Incremental reconciliation, memoized subtree skipping, dirty-ancestor layout pruning, ETS/atomics text metric caching, and compact Big-Endian binary batches keep partial updates on 1,000-node trees under `0.6 ms`.
4. **Real OTP Fault Tolerance:** Stateful components run in isolated, supervised `Vitro.Runtime.ComponentServer` processes. If a component crashes, its `DynamicSupervisor` restarts it and `Vitro.Runtime` heals the subtree without closing the window or losing sibling state.
5. **Headless Testability:** `Vitro.Driver.Memory` executes the exact same binary protocol in pure Elixir, letting full application flows, layout, and crash recovery run deterministically in `ExUnit` in milliseconds.

---

## 2. End-to-End Pipeline

```text
┌──────────────────────────────────────────────────────────────────────┐
│ User App (Vitro.App, Vitro.UI, Vitro.Widgets, Vitro.Component)       │
├──────────────────────────────────────────────────────────────────────┤
│ Vitro.Runtime (GenServer + DynamicSupervisor of ComponentServers)    │
│   ├─ Resolves component subtrees & tracks node ownership             │
│   ├─ Coalesces updates (frame_interval_ms)                           │
│   ├─ Routes & bubbles input events (on_click, on_change, focus...)   │
│   └─ Heals crashed components via :vitro_component_ready             │
├──────────────────────────────────────────────────────────────────────┤
│ Vitro.Reconciler                                                     │
│   ├─ O(1) :memo subtree skip                                         │
│   ├─ O(n) keyed/unkeyed matching + O(n log n) LIS minimal moves      │
│   └─ Emits mutation ops + dirty_layout_ids + event_map               │
├──────────────────────────────────────────────────────────────────────┤
│ Vitro.Layout (+ Vitro.TextMetrics.Cache)                             │
│   ├─ Flexbox (:column, :row, flex_grow/shrink, align, justify, gap)  │
│   ├─ O(1) dirty-ancestor skipping & subtree shifting                 │
│   └─ Emits only changed {:set_frame, id, x, y, w, h} ops             │
├──────────────────────────────────────────────────────────────────────┤
│ Vitro.Protocol & Vitro.Protocol.Event                                │
│   └─ Big-Endian v1 iolist frames ("VTR", v1, op_count, ops...)       │
├═══════════════════ C ABI v1 (c_src/vitro_driver.h) ══════════════════┤
│ Vitro.Driver (Memory / MacOS / Linux / Windows / IOS / Android)      │
│   ├─ Port ({:packet, 4}) -> Main-Thread Native Host / Driver         │
│   └─ NIF (vitro_nif.c)   -> Zero-copy validation + Text Measurement  │
└──────────────────────────────────────────────────────────────────────┘
```

---

## 3. Core Subsystems

### 3.1 Virtual UI Tree (`Vitro.Node` & `Vitro.Primitive`)

`Vitro.Primitive` defines the 7 native primitives (`0x01..0x07`):

- `:window` (`0x01`) — Top-level OS window surface
- `:view` (`0x02`) — Generic rectangular layout/paint container
- `:text` (`0x03`) — Styled text leaf
- `:text_input` (`0x04`) — Editable single-line, multi-line, or secure text field
- `:image` (`0x05`) — Raster image surface (`:contain`, `:cover`, `:fill`, `:none`)
- `:scroll_view` (`0x06`) — Clipped scrollable viewport
- `:canvas` (`0x07`) — 2D immediate-mode drawing surface

When `Vitro.Node.new/3` builds a node, it partitions every option at construction time into:

- **`layout`** (`width`, `height`, `min_*`, `max_*`, `padding`, `margin`, `gap`, `flex_grow`, `flex_shrink`, `justify`, `direction`, `position`, `top/left/right/bottom`, and `:align` on non-text nodes)
- **`visual`** (colors, borders, typography, `visible`, `opacity`, `z_index`, `value`, `commands`, etc.)
- **`events`** (`on_click`, `on_change`, `on_focus`, `on_blur`, `on_key_down`, `on_key_up`, `on_scroll`, `on_close`, `on_resize`)

Because properties are partitioned upfront, changing a color or an event handler never triggers a layout recalculation.

### 3.2 Incremental Reconciler (`Vitro.Reconciler`)

`Vitro.Reconciler.reconcile/2` diffs the new `%Vitro.Node{}` tree against retained `%Vitro.Reconciler.State{}`:

1. **Memoization Skip:** If `old_entry.memo != nil` and `old_entry.memo == new_node.memo` and types match, the entire subtree is skipped in O(1).
2. **Visual Diffing:** Only changed keys (or removed keys reset to `nil`) emit `{:update_props, id, changed_visual}`.
3. **Child Matching & Minimal Moves:** Keyed children match by `{type, key}` and unkeyed children match by index + type. Reordered surviving children compute the Longest Increasing Subsequence (LIS) in `O(n log n)` so stationary nodes emit zero move ops.
4. **Dirty Layout Set:** Only nodes whose `layout` map, child list, or intrinsic text properties (`content`, `font_family`, `font_size`, `font_weight`, `line_height`, `max_lines`) changed are added to `dirty_layout_ids`.
5. **Recursive Cleanup:** Unmounted subtrees emit `remove_node` + `destroy_node` and are pruned from `nodes` and `event_map`.

### 3.3 Flexbox Layout Engine & Text Metrics (`Vitro.Layout`, `Vitro.TextMetrics.Cache`)

`Vitro.Layout.compute/4` computes bounding boxes (`%Vitro.Layout.Box{x, y, width, height}`):

- **Flexbox Model:** Supports `:column` and `:row`, `{:percent, pct}` dimensions, `min_*`/`max_*` clamping, `padding`/`margin` shorthands, `gap`, multi-pass `flex_grow` / `flex_shrink` with clamping freeze, `justify` (`:start`, `:center`, `:end`, `:space_between`, `:space_around`, `:space_evenly`), `align` (`:stretch`, `:start`, `:center`, `:end`), and `position: :absolute` (`top`, `left`, `right`, `bottom`).
- **Dirty-Ancestor Pruning & Subtree Shifting:** `build_dirty_ancestors/2` marks only dirty nodes and their ancestor paths. Clean subtrees with unchanged constraints and origin are skipped in O(1); clean subtrees whose origin shifted by `(dx, dy)` are shifted recursively via `shift_subtree/5` without re-measuring children.
- **Lock-Free Text Metrics Cache:** `Vitro.TextMetrics.Cache` stores measured `%Vitro.TextMetrics.Result{}` entries in a public `:ets` table (`read_concurrency: true`) keyed by canonical `%Vitro.TextMetrics.Query{}` tuples and tracks hits/misses via `:atomics`. Batch misses are deduplicated before calling the configured `Vitro.TextMetrics.Measurer` (e.g., `Vitro.Driver.MacOS.NIF` CoreText or `Vitro.TextMetrics.MonospaceMeasurer`), and bounded eviction caps memory usage.

### 3.4 OTP Runtime & Self-Healing Components (`Vitro.Runtime`)

`Vitro.Runtime` is a `GenServer` that owns:

- The root `Vitro.App` state (`init/1`, `render/1`, `handle_event/3`, `handle_info/2`).
- A `DynamicSupervisor` managing `Vitro.Runtime.ComponentServer` processes (`restart: :permanent`).
- A `node_owners` map associating every rendered `node_id` with either `nil` (owned by root `Vitro.App`) or `comp_id` (owned by a `Vitro.Component`).

**Crash Isolation & Healing Flow:**
1. If a `ComponentServer` crashes (e.g. raises inside `handle_event/3` or `handle_info/2` or receives `Process.exit`), `Vitro.Runtime` receives `:DOWN` and marks that `comp_id` as restarting while keeping the rest of the UI tree and cached fallback intact.
2. `DynamicSupervisor` restarts the `ComponentServer`, which executes `mod.init(props)` and sends `{:vitro_component_ready, comp_id, new_pid}` to `Vitro.Runtime`.
3. `Vitro.Runtime` rebinds `new_pid`, marks `comp_id` dirty, re-renders, reconciles only the changed subtree, and commits the patch to the driver.

**Event Routing & Bubbling:**
- Incoming `{:vitro_event, %Vitro.Protocol.Event{}}` messages update runtime state (e.g., `window_resize` updates `viewport` and sets `layout_dirty_all: true`; `focus_changed` updates `focused_node_id`).
- `bubble_event/3` walks `parent_id` pointers in `reconciler.nodes` until a node's `event_map` contains the matching handler key (`:on_click`, `:on_change`, `:on_key_down`, `:on_key_up`, `:on_focus`, `:on_blur`, `:on_scroll`, `:on_close`, `:on_resize`), then dispatches to the owning `Vitro.App` or `ComponentServer`.

**Frame Coalescing:**
- When `frame_interval_ms == 0` (default), state changes flush synchronously.
- When `frame_interval_ms > 0` (e.g., `8` ms for 120 Hz or `16` ms for 60 Hz), multiple events/component dirty signals coalesce into a single `do_render/1` pass.

### 3.5 Binary Protocol v1 & C ABI v1

`Vitro.Protocol` encodes batches as `iolist()` frames starting with `<<"VTR", 1::8, op_count::32>>` followed by big-endian opcodes `0x01..0x07`. `Vitro.Protocol.Event` decodes big-endian OS events `0x81..0x8A` with strict length checks and `String.to_existing_atom/1` atom-table protection. See [Binary Protocol v1](spec/protocol.md) and [C ABI v1](spec/c_abi_v1.md).

### 3.6 Main-Thread Host Model & CoreText NIF

Because GUI frameworks like macOS AppKit require the OS event loop (`[NSApp run]`) on process thread 0:

- `Vitro.Driver.MacOS` spawns `priv/vitro_macos_host` over an Erlang `Port` with `{:packet, 4}`.
- `c_src/macos/vitro_macos_host.m` runs `[NSApp run]` on the main thread, reads length-prefixed batches on a background GCD queue, and synchronously dispatches `vitro_appkit_apply_batch` to the main queue.
- `c_src/vitro_nif.c` loads into the BEAM (`Vitro.Driver.MacOS.NIF`) to provide zero-copy `validate_batch/1` and thread-safe CoreText `measure_text_batch/1` (`c_src/macos/coretext_measurer.m`).

---

## 4. BEAM Ecosystem Superpowers & Tooling

- **DevTools (`Vitro.DevTools.Inspector`, `Vitro.DevTools.Profiler`):**
  - `Inspector.inspect_tree/2` & `format_tree/2` combine `Reconciler.State` nodes with computed `Layout.Box` frames (`#id :type key=... {x, y, w, h}`).
  - `Inspector.inspect_runtime/1` reads live `render_count`, `focused_node`, `memory_bytes`, `process_info`, and `component_count`.
  - `Profiler` maintains a fixed-capacity ring buffer of per-stage timings (`render_us`, `reconcile_us`, `layout_us`, `encode_us`, `driver_us`) and reports `avg_ms`, `p50_ms`, `p95_ms`, `max_ms`, `over_budget_8ms`, and `over_budget_16ms`.
- **Offline-First Storage (`Vitro.Store`):** Public ETS table (`read_concurrency: true`) for lock-free reads, optional DETS disk persistence (`path:`), and optional change broadcasts (`{:store_changed, key, value}`) over `Vitro.PubSub`.
- **Concurrency & Messaging (`Vitro.Async`, `Vitro.PubSub`):**
  - `Vitro.Async` runs tasks under an internal `Task.Supervisor` with strictly monotonic generation tokens per key so cancelled or superseded tasks never emit stale `{:vitro_async, key, token, outcome}` messages.
  - `Vitro.PubSub` wraps Elixir's `:duplicate` `Registry` for automatic subscriber cleanup on process exit.
- **Accessibility (`Vitro.Accessibility`):** Extracts semantic accessibility trees (`:window`, `:heading`, `:text`, `:textbox`, `:button`, `:image`, `:scroll_area`, `:region`), computes exact WCAG 2.1 sRGB contrast ratios (`contrast_ratio/2`, `wcag_aa?/3`), and audits trees for `:missing_label` and `:low_contrast` warnings.
- **Ergonomics, Motion, Navigation & Hot Reload:**
  - `Vitro.UI`, `Vitro.Theme` (`:light` / `:dark` tokens), `Vitro.Widgets` (13 pure-Elixir widgets), `Vitro.VirtualList` (O(1) windowing), `Vitro.Animation` (`Tween` + sub-stepped semi-implicit Euler `Spring`), `Vitro.Router` (navigation stack), `Vitro.Desktop` (menus, dialogs, shortcuts, clipboard), and `Vitro.HotReload` (polling `.ex` recompiler preserving app & component state).
