# Vitro Architecture Guide

Vitro is a pure-Elixir, zero-dependency cross-platform native UI framework built for the BEAM. Rather than embedding a browser engine or WebView, Vitro keeps **90%+ of the framework in pure Elixir** and communicates with a minimal native platform driver over a frozen C ABI (`VITRO_ABI_VERSION 1`) using **7 native UI primitives**.

---

## 1. Design Principles

1. **Pure Elixir Brain:** State management, OTP supervision, declarative UI trees, incremental diffing, Flexbox layout, themes, widgets, virtualization, animation, routing, and accessibility live in Elixir.
2. **Thin, Stateless Native Driver:** Native platform code (`c_src/`) contains zero application logic. It translates 7 primitive opcodes into native OS views and streams raw input/lifecycle events back to Elixir.
3. **120 Hz Frame Budget (`< 8 ms`):** Incremental reconciliation, memoized subtree skipping, dirty-ancestor layout pruning, lock-free ETS/atomics text caching, native CoreText/AppKit font caches, and zero-copy `iodata` over Erlang Ports keep 1,000-node partial updates around `0.5 ms`.
4. **Real OTP Fault Tolerance:** Stateful components run in isolated, supervised `Vitro.Runtime.ComponentServer` processes. If a component crashes, its `DynamicSupervisor` restarts it and `Vitro.Runtime` heals the subtree without closing the window or losing sibling state.
5. **Headless Testability:** `Vitro.Driver.Memory` executes the exact same binary protocol in pure Elixir, letting full application flows, layout, and crash recovery run deterministically in `ExUnit` in milliseconds.

---

## 2. End-to-End Pipeline

```text
┌─────────────────────────────────────────────────────────────────────────┐
│ User App (Vitro.App, Vitro.UI, Vitro.Widgets, Vitro.Component)          │
├─────────────────────────────────────────────────────────────────────────┤
│ Vitro.Runtime (GenServer + DynamicSupervisor of ComponentServers)       │
│   ├─ Resolves component subtrees; O(1) node_owners skip when 0 comps    │
│   ├─ Coalesces updates (frame_interval_ms)                              │
│   ├─ Routes & bubbles input events (on_click, on_change, focus...)      │
│   └─ Heals crashed components via :vitro_component_ready                │
├─────────────────────────────────────────────────────────────────────────┤
│ Vitro.Reconciler                                                        │
│   ├─ O(1) :memo subtree skip                                            │
│   ├─ O(n) keyed/unkeyed matching + O(n log n) LIS minimal moves         │
│   └─ Emits mutation ops + dirty_layout_ids + event_map                  │
├─────────────────────────────────────────────────────────────────────────┤
│ Vitro.Layout (+ lock-free Vitro.TextMetrics.Cache.Handle)               │
│   ├─ Flexbox (:column, :row, flex_grow/shrink, align, justify, gap)     │
│   ├─ O(1) dirty-ancestor skipping, subtree shift, non-text prewarm skip │
│   └─ Emits only changed {:set_frame, id, x, y, w, h} ops                │
├─────────────────────────────────────────────────────────────────────────┤
│ Vitro.Protocol & Vitro.Protocol.Event                                   │
│   └─ Zero-copy Big-Endian v1 iolist frames ("VTR", v1, op_count, ops…)  │
├══════════════════════ C ABI v1 (c_src/vitro_driver.h) ══════════════════┤
│ Vitro.Driver (Memory / MacOS / Linux / Windows / IOS / IOSSim / Android)│
│   ├─ Port ({:packet, 4}) -> Main-Thread Native Host (zero-copy iodata)  │
│   └─ NIF (vitro_nif.c)   -> Batch validation + CoreText LRU Text Metrics│
└─────────────────────────────────────────────────────────────────────────┘
```

---

## 3. Core Subsystems

### 3.1 Virtual UI Tree (`Vitro.Node` & `Vitro.Primitive`)

`Vitro.Primitive` defines the 7 native primitives (`0x01..0x07`):

- `:window` (`0x01`) — Top-level OS window surface (also carries live branding props `app_name` and `app_icon`)
- `:view` (`0x02`) — Generic rectangular layout/paint container
- `:text` (`0x03`) — Styled text leaf
- `:text_input` (`0x04`) — Editable single-line, multi-line, or secure text field
- `:image` (`0x05`) — Raster image surface (`:contain`, `:cover`, `:fill`, `:none`)
- `:scroll_view` (`0x06`) — Clipped scrollable viewport
- `:canvas` (`0x07`) — 2D immediate-mode drawing surface

When `Vitro.Node.new/3` builds a node, it partitions every option at construction time into:

- **`layout`** (`width`, `height`, `min_*`, `max_*`, `padding`, `margin`, `gap`, `flex_grow`, `flex_shrink`, `justify`, `direction`, `position`, `top/left/right/bottom`, and `:align` on non-text nodes)
- **`visual`** (colors, borders, gradients, typography, `visible`, `opacity`, `z_index`, `value`, `commands`, `app_name`, `app_icon`, etc.)
- **`events`** (`on_click`, `on_change`, `on_focus`, `on_blur`, `on_key_down`, `on_key_up`, `on_scroll`, `on_close`, `on_resize`)

Because properties are partitioned upfront, changing a visual property or event handler never triggers a layout recalculation.

### 3.2 Incremental Reconciler (`Vitro.Reconciler`)

`Vitro.Reconciler.reconcile/2` diffs the new `%Vitro.Node{}` tree against retained `%Vitro.Reconciler.State{}`:

1. **Memoization Skip:** If `old_entry.memo != nil` and `old_entry.memo == new_node.memo` and types match, the entire subtree is skipped in O(1).
2. **Visual Diffing:** Only changed keys (or removed keys reset to `nil`) emit `{:update_props, id, changed_visual}`.
3. **Child Matching & Minimal Moves:** Keyed children match by `{type, key}` and unkeyed children match by index + type. Reordered surviving children compute the Longest Increasing Subsequence (LIS) in `O(n log n)` so stationary nodes emit zero move ops.
4. **Dirty Layout Set:** Only nodes whose `layout` map, child list, or intrinsic text properties (`content`, `font_family`, `font_size`, `font_weight`, `line_height`, `max_lines`) changed are added to `dirty_layout_ids`.
5. **Recursive Cleanup:** Unmounted subtrees emit `remove_node` + `destroy_node` and are pruned from `nodes` and `event_map`.

### 3.3 Flexbox Layout Engine & Lock-Free Text Cache (`Vitro.Layout`, `Vitro.TextMetrics.Cache`)

`Vitro.Layout.compute/4` computes bounding boxes (`%Vitro.Layout.Box{x, y, width, height}`):

- **Flexbox Model:** Supports `:column` and `:row`, `{:percent, pct}` dimensions, `min_*`/`max_*` clamping, `padding`/`margin` shorthands, `gap`, multi-pass `flex_grow`/`flex_shrink` with clamping freeze, `justify` (`:start`, `:center`, `:end`, `:space_between`, `:space_around`, `:space_evenly`), `align` (`:stretch`, `:start`, `:center`, `:end`), and `position: :absolute` (`top`, `left`, `right`, `bottom`).
- **Dirty-Ancestor Pruning & Subtree Shifting:** `build_dirty_ancestors/2` marks only dirty nodes and their ancestor paths. Clean subtrees with unchanged constraints and origin are skipped in O(1); clean subtrees whose origin shifted by `(dx, dy)` are shifted recursively via `shift_subtree/5` without re-measuring children.
- **Non-Text `prewarm_text_metrics` Skip:** Before walking dirty subtrees to gather text queries, `skip_prewarm?/5` checks whether root viewport constraints are unchanged (`Map.get(state.constraints, root_id) == {vw, vh}`) and whether any dirty node ID has `type == :text`. Purely non-text layout mutations (such as resizing a `:view` box) skip text pre-warming entirely in O(1).
- **Lock-Free ETS + `:atomics` `Cache.Handle`:** `Vitro.TextMetrics.Cache.handle/1` returns a `%Vitro.TextMetrics.Cache.Handle{table, atomics, measurer, max_entries, server_pid}` struct—even when the cache process is an unnamed PID. `Cache.measure/2` and `Cache.measure_batch/2` read directly from the public `:ets` table (`read_concurrency: true`) and increment `:atomics` hit/miss counters without sending `GenServer` messages. Batch misses are deduplicated before calling the configured `Vitro.TextMetrics.Measurer`, and the owning `GenServer` is only contacted when bounded eviction (`max_entries`) or `clear/1` is triggered. `Vitro.Runtime` acquires `Cache.handle/1` once in `init/1` and passes it into every layout pass.

### 3.4 OTP Runtime & Self-Healing Components (`Vitro.Runtime`)

`Vitro.Runtime` is a `GenServer` that owns:

- The root `Vitro.App` state (`init/1`, `render/1`, `handle_event/3`, `handle_info/2`).
- A `DynamicSupervisor` managing `Vitro.Runtime.ComponentServer` processes (`restart: :permanent`).
- A `node_owners` map associating component-owned `node_id`s with their `comp_id`.

**O(1) `build_node_owners` Skip:** When `map_size(state.components) == 0` (no `Vitro.Component` instances are mounted), `Vitro.Runtime.do_render/1` skips `build_node_owners/3` completely in O(1) and keeps `node_owners: %{}`, eliminating an extra full-tree traversal on every frame.

**Crash Isolation & Healing Flow:**
1. If a `ComponentServer` crashes, `Vitro.Runtime` receives `:DOWN` and marks that `comp_id` as restarting while keeping the rest of the UI tree and cached fallback intact.
2. `DynamicSupervisor` restarts the `ComponentServer`, which runs `mod.init(props)` and sends `{:vitro_component_ready, comp_id, new_pid}` to `Vitro.Runtime`.
3. `Vitro.Runtime` rebinds `new_pid`, marks `comp_id` dirty, re-renders, reconciles only the changed subtree, and commits the patch to the driver.

**Event Routing & Frame Coalescing:**
- Incoming `{:vitro_event, %Vitro.Protocol.Event{}}` messages update runtime state (`window_resize` triggers `layout_dirty_all: true`; `focus_changed` updates `focused_node_id`; `Tab`/`Shift+Tab` cycles focus across enabled `:text_input` nodes).
- `bubble_event/3` walks `parent_id` pointers in `reconciler.nodes` until a node's `event_map` contains the matching handler key (`:on_click`, `:on_change`, `:on_key_down`, `:on_key_up`, `:on_focus`, `:on_blur`, `:on_scroll`, `:on_close`, `:on_resize`), then dispatches to the owning `Vitro.App` or `ComponentServer`.
- `frame_interval_ms == 0` flushes synchronously; `frame_interval_ms > 0` coalesces updates into a single `do_render/1` pass.

---

## 4. Binary Protocol, Zero-Copy Port IPC, and Native Hot-Path Optimizations

### 4.1 Zero-Copy `iodata` over Erlang Ports

`Vitro.Protocol.encode_batch/1` produces Big-Endian protocol v1 `iodata()` frames starting with `<<"VTR", 1::8, op_count::32>>` followed by opcodes `0x01..0x07`. For `:update_props` binary values larger than 64 bytes (`@inline_binary_threshold`), the encoder emits `[header, val]` as separate iolist elements rather than copying large strings/canvas command buffers into a new binary.

All desktop native drivers (`Vitro.Driver.MacOS`, `Vitro.Driver.Linux`, and `Vitro.Driver.Windows`) pass this `iodata` directly to `Port.command(port, batch_iodata)` over `{:packet, 4}` ports without flattening via `IO.iodata_to_binary/1`. On the receiving side, `Vitro.Protocol.Event.decode/1` decodes incoming OS events (`0x81..0x8A`) with strict length checks and `String.to_existing_atom/1` atom-table protection. See [Binary Protocol v1](spec/protocol.md) and [C ABI v1](spec/c_abi_v1.md).

### 4.2 Single-Syscall Event IPC (`c_src/macos/vitro_macos_host.m`)

Because GUI event loops (`[NSApp run]`) must run on process thread 0:

- `Vitro.Driver.MacOS` spawns `priv/vitro_macos_host` over an Erlang `Port` with `{:packet, 4}`.
- `c_src/macos/vitro_macos_host.m` reads length-prefixed mutation batches on a high-QoS GCD queue and synchronously dispatches `vitro_appkit_apply_batch` to the main queue.
- When native UI callbacks emit events back to Elixir, `host_event_callback` writes the 4-byte Big-Endian length header and encoded event payload into a contiguous `516`-byte stack buffer (`4 + VITRO_HOST_EVENT_STACK_BUF`, falling back to `malloc` only for larger payloads) and flushes the entire framed packet to `STDOUT_FILENO` in a **single `write_exact` syscall** under `stdout_lock`.

### 4.3 CoreText NIF & `CTFontRef` / `CTParagraphStyleRef` LRU Caches (`c_src/vitro_nif.c`, `c_src/macos/coretext_measurer.m`)

- `c_src/vitro_nif.c` (`Vitro.Driver.MacOS.NIF`) exposes `abi_version/0`, `validate_batch/1` (zero-copy `enif_inspect_binary`), and `measure_text_batch/1`. Batches of up to 16 queries (`VITRO_NIF_STACK_QUERIES`) use stack-allocated arrays to avoid `enif_alloc` heap overhead.
- `c_src/macos/coretext_measurer.m` maintains two `os_unfair_lock`-protected LRU caches:
  - **`g_ct_font_cache` (64 slots):** Caches `CTFontRef` instances keyed by FNV-1a hashed `family`, `size`, and `weight` (with fast-path normalization for `"system"`).
  - **`g_ct_para_cache` (16 slots):** Caches `CTParagraphStyleRef` instances keyed by `min_line_h`.

### 4.4 AppKit `CATransaction`, `@autoreleasepool`, and `NSFont` Cache (`c_src/macos/appkit_driver.m`)

- **Atomic `CATransaction` + `@autoreleasepool` Batching:** `applyBatchBytes:length:` wraps every decoded mutation batch in `@autoreleasepool` and `[CATransaction begin]` / `[CATransaction setDisableActions:YES]` ... `[CATransaction commit]`. This suppresses implicit CoreAnimation frame animations during layout/visual updates (unless explicit `animate_ms` transitions are configured) and immediately drains Objective-C autoreleased temporaries at the end of every batch.
- **`NSFont` Cache (`vitro_make_ns_font`):** Resolved `NSFont` objects (system, named, bold/semibold, and `tabularNums` monospaced-digit fonts) are cached in a static `NSMutableDictionary` (capped at 256 entries) keyed by `family|size|weight|tabularNums`.

### 4.5 Native Cocoa Dialogs (`priv/vitro_macos_dialogs`)

`c_src/macos/vitro_macos_dialogs.m` compiles into `priv/vitro_macos_dialogs`, a standalone native Cocoa CLI helper (`--version`, `open`, `save`, `alert`) backed by `NSOpenPanel`, `NSSavePanel`, and `NSAlert`. `Vitro.Desktop.Dialogs.MacOS` invokes `priv/vitro_macos_dialogs` directly when present and automatically falls back to `osascript` if the binary has not been compiled.

### 4.6 Dynamic `app_name` and `app_icon` Branding

Applications can brand the OS application identity declaratively via `:window` props (`app_name`, `app_icon`) or CLI flags (`mix vitro.run --name ... --icon ...`, forwarded as `--name` / `--icon` to `vitro_macos_host`, `vitro_linux_host`, and `vitro_windows_host.exe`):

- **`app_name`:** Dynamically updates the macOS main menu bar title, App menu title, and `Quit <Name>` menu item (`vitro_apply_app_name`).
- **`app_icon`:** Dynamically updates the macOS Dock icon (`vitro_apply_app_icon` -> `NSApp.applicationIconImage`), supporting `"default"` (a procedurally rendered 512×512 crystal-`"V"` squircle), `"sf:<symbol>[:#RRGGBB]"` (SF Symbols tinted onto the dark squircle), or a local `.png` / `.icns` file path.

---

## 5. BEAM Ecosystem, Packaging & Tooling

- **DevTools & Telemetry (`Vitro.DevTools.*`, `Vitro.Telemetry`):**
  - `Vitro.Telemetry` provides an O(1) short-circuiting ETS dispatcher emitting `[:vitro, :frame, :stop]`, `[:vitro, :component, :restart]`, and `[:vitro, :hot_reload, :done]`.
  - `Vitro.DevTools.Inspector` (`inspect_tree/2`, `format_tree/2`, `inspect_runtime/1`), `Vitro.DevTools.Profiler` (ring-buffer percentile/budget stats), and `Vitro.DevTools.Overlay` (live floating/docked HUD).
- **Offline-First Storage & Concurrency (`Vitro.Store`, `Vitro.Async`, `Vitro.PubSub`):**
  - `Vitro.Store`: Lock-free ETS reads (`read_concurrency: true`), optional DETS persistence, and `Vitro.PubSub` change broadcasts.
  - `Vitro.Async`: Supervised tasks under `Task.Supervisor` with monotonic generation tokens to discard stale results.
  - `Vitro.PubSub`: Zero-dependency `:duplicate` `Registry` wrapper with automatic subscriber cleanup.
- **Accessibility (`Vitro.Accessibility`):** Semantic accessibility tree extraction (`:window`, `:heading`, `:text`, `:textbox`, `:button`, `:image`, `:scroll_area`, `:region`), WCAG 2.1 sRGB contrast ratios (`contrast_ratio/2`, `wcag_aa?/3`), and automated audits (`:missing_label`, `:low_contrast`).
- **Desktop, Auth & Multi-Window (`Vitro.Desktop`, `Vitro.Tray`, `Vitro.WindowManager`, `Vitro.Auth`):** Native menus, shortcuts, clipboard, Cocoa dialogs, system tray menus, multi-window management, and system-browser OAuth 2.0 helpers.
- **Packaging & Distribution (`Vitro.Packager`, `Vitro.Precompiled`, `Vitro.Mobile.Packager`):** Self-contained macOS/Linux/Windows desktop bundles with tuned ERTS VM flags (`desktop_vm_args/0`), SHA-256 verified precompiled native downloads (`mix vitro.setup`), live iOS Simulator TCP bridge (`Vitro.Driver.IOSSimulator` / `mix vitro.ios`), and offline iOS/Android bundles (`c_src/ios/embed_erts_ios.sh` with `--disable-jit` W^X and `c_src/android/embed_erts_android.sh`).
- **Ergonomics, Motion, Navigation & Hot Reload:** `Vitro.UI`, `Vitro.Theme`, `Vitro.Widgets`, `Vitro.Widgets.Advanced`, `Vitro.VirtualList`, `Vitro.Form`, `Vitro.Canvas`, `Vitro.Animation` (`Tween` + `Spring`), `Vitro.Router`, and `Vitro.HotReload`.
