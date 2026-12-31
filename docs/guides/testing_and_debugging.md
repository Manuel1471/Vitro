# Testing, Debugging, and Performance Guide

Vitro is engineered so **every UI tree, layout pass, event handler, dialog flow, OAuth callback, and crash-recovery path can be tested deterministically in pure Elixir** under `ExUnit`—without opening an OS window or needing a GPU. In production and development, Vitro pairs zero-overhead ETS telemetry with a live profiler, inspector, and optional floating overlay.

---

## 1. Deterministic Headless `ExUnit` Testing

### 1.1 `Vitro.Driver.Memory` + `Vitro.Runtime`

`Vitro.Driver.Memory` implements the `Vitro.Driver` behaviour in pure Elixir. It decodes every binary `Vitro.Protocol` v1 batch emitted by `Vitro.Runtime`, enforces atomic tree invariants (`create_node`, `update_props`, `set_frame`, `insert_child`, `remove_node`, `destroy_node`, `commit_batch`), tracks `batch_history`, and broadcasts simulated OS events to subscribed processes.

Key `Vitro.Driver.Memory` inspection and simulation functions:

- `Vitro.Driver.Memory.start_link/1` — Starts the driver (`:name`, `:measurer`, `:text_cache`)
- `Vitro.Driver.Memory.snapshot/1` — Returns `%{nodes: %{node_id => retained_node}, batch_history: [batch_id]}`
- `Vitro.Driver.Memory.get_node/2` — Returns `{:ok, retained_node}` or `:error`
- `Vitro.Driver.Memory.node_count/1` — Returns the current retained node count
- `Vitro.Driver.Memory.batch_history/1` — Returns committed batch IDs in commit order
- `Vitro.Driver.Memory.simulate_event/2` — Dispatches a `%Vitro.Protocol.Event{}` (or encoded event binary) to subscribers
- `Vitro.Driver.Memory.reset/1` — Clears retained nodes and batch history while preserving subscribers

And key `Vitro.Runtime` test helpers:

- `Vitro.Runtime.start_link/1` — Starts a runtime (`:app`, `:app_opts`, `:driver_mod`, `:driver`, `:viewport`, `:text_cache`, `:frame_interval_ms`)
- `Vitro.Runtime.app_state/1` — Reads current root `Vitro.App` state
- `Vitro.Runtime.render_count/1` — Returns completed render/reconcile/layout cycle count
- `Vitro.Runtime.focused_node/1`, `focus_next/1`, `focus_prev/1` — Queries and cycles keyboard focus across `:text_input` nodes
- `Vitro.Runtime.component_pid/2` — Fetches `{:ok, pid}` for a mounted `Vitro.Component`
- `Vitro.Runtime.send_app_message/2` — Synchronously delivers a message to `app.handle_info/2`
- `Vitro.Runtime.flush/1` / `Vitro.Runtime.force_render/1` — Flushes coalesced frames or forces an immediate re-render

#### Complete Working `ExUnit` Example (Clicking, Typing, Node Tree & Frame Assertions)

When `frame_interval_ms` is `0` (the default in `Vitro.Runtime.start_link/1`), every simulated event renders, reconciles, lays out, and commits synchronously before `simulate_event/2` finishes processing—or you can call `Vitro.Runtime.flush(rt)` if using a non-zero `:frame_interval_ms`.

```elixir
defmodule MyApp.TaskListTest do
  use ExUnit.Case, async: true

  import Vitro.UI

  alias Vitro.Driver.Memory
  alias Vitro.Protocol.Event
  alias Vitro.Runtime

  defmodule TaskApp do
    use Vitro.App
    import Vitro.UI

    @impl true
    def init(_opts), do: %{draft: "", tasks: []}

    @impl true
    def render(state) do
      window([key: :root, title: "Tasks"], [
        column([key: :main_col, padding: 16.0, gap: 12.0], [
          row([key: :input_row, gap: 8.0], [
            text_input(
              key: :draft_input,
              value: state.draft,
              placeholder: "New task...",
              width: 220.0,
              height: 36.0,
              on_change: :draft_changed
            ),
            box(
              [
                key: :add_btn,
                width: 80.0,
                height: 36.0,
                on_click: :add_task
              ],
              [text("Add", key: :add_label, font_size: 14.0)]
            )
          ]),
          column(
            [key: :task_list, gap: 6.0],
            Enum.with_index(state.tasks, fn task, idx ->
              text(task, key: {:task_item, idx}, font_size: 14.0)
            end)
          )
        ])
      ])
    end

    @impl true
    def handle_event(:draft_changed, %Event{data: %{text: text}}, state) do
      %{state | draft: text}
    end

    def handle_event(:add_task, _event, %{draft: ""} = state), do: state

    def handle_event(:add_task, _event, state) do
      %{state | draft: "", tasks: state.tasks ++ [state.draft]}
    end
  end

  test "typing a task and clicking Add updates the retained tree and layout frames" do
    {:ok, driver} = start_supervised(Memory)

    {:ok, rt} =
      start_supervised(
        {Runtime, app: TaskApp, driver: driver, viewport: {480.0, 320.0}}
      )

    # 1. Inspect initial node tree & verify batch commit
    assert Runtime.render_count(rt) == 1
    assert Memory.batch_history(driver) == [1]

    snap = Memory.snapshot(driver)

    input_id =
      Enum.find_value(snap.nodes, fn {id, node} ->
        if node.primitive == :text_input, do: id
      end)

    add_btn_id =
      Enum.find_value(snap.nodes, fn {id, node} ->
        if node.primitive == :view and match?({_, _, 80.0, 36.0}, node.frame), do: id
      end)

    assert is_integer(input_id)
    assert is_integer(add_btn_id)

    # Verify Flexbox frame coordinates on the input and button
    {:ok, input_node} = Memory.get_node(driver, input_id)
    {:ok, btn_node} = Memory.get_node(driver, add_btn_id)
    {ix, iy, iw, ih} = input_node.frame
    {bx, by, bw, bh} = btn_node.frame

    assert {ix, iy, iw, ih} == {16.0, 16.0, 220.0, 36.0}
    assert {bx, by, bw, bh} == {244.0, 16.0, 80.0, 36.0}

    # 2. Simulate typing into the text_input
    :ok =
      Memory.simulate_event(driver, %Event{
        type: :text_changed,
        node_id: input_id,
        data: %{text: "Ship Vitro 1.0"}
      })

    assert Runtime.app_state(rt).draft == "Ship Vitro 1.0"
    assert {:ok, %{props: %{value: "Ship Vitro 1.0"}}} = Memory.get_node(driver, input_id)

    # 3. Simulate clicking the Add button
    :ok =
      Memory.simulate_event(driver, %Event{
        type: :pointer_down,
        node_id: add_btn_id,
        data: %{x: 250.0, y: 24.0, button: 1, modifiers: 0}
      })

    assert Runtime.app_state(rt) == %{draft: "", tasks: ["Ship Vitro 1.0"]}

    # Verify the new task :text node is mounted with its computed frame
    updated_nodes = Memory.snapshot(driver).nodes

    task_node =
      updated_nodes
      |> Map.values()
      |> Enum.find(&(&1.primitive == :text and &1.props[:content] == "Ship Vitro 1.0"))

    assert task_node != nil
    {_tx, ty, tw, th} = task_node.frame
    assert ty > iy + ih
    assert tw > 0.0 and th > 0.0
  end
end
```

---

## 2. Testing Platform & Distribution Subsystems Headlessly

### 2.1 OAuth2 & Browser Launches (`Vitro.Auth.Browser.Memory`)

`Vitro.Auth.Browser.Memory` is a `GenServer` implementing `Vitro.Auth.Browser` that validates URL safety (rejecting non-`http`/`https` schemes, NUL bytes, and whitespace) and records opened URLs in chronological order:

```elixir
alias Vitro.Auth
alias Vitro.Auth.Browser

{:ok, browser} = start_supervised(Browser.Memory)

state_token = Auth.generate_state()
url = Auth.build_authorize_url("https://auth.example.com/authorize",
  client_id: "vitro_app",
  redirect_uri: "myapp://callback",
  state: state_token
)

assert :ok = Browser.Memory.open_url(browser, url)
assert [^url] = Browser.Memory.opened_urls(browser)

# Validate deep-link callback & CSRF state
assert {:ok, %{code: "abc123", state: ^state_token}} =
         Auth.parse_callback_url("myapp://callback?code=abc123&state=#{state_token}", state_token)

assert {:error, :state_mismatch} =
         Auth.parse_callback_url("myapp://callback?code=abc123&state=wrong", state_token)
```

You can also simulate browser launch failures via `start_supervised({Browser.Memory, result: {:error, :unavailable}})`, and clear history with `Browser.Memory.clear/1`.

### 2.2 Native Dialogs & Clipboard (`Vitro.Desktop.Dialogs.Memory` & `Clipboard.Memory`)

`Vitro.Desktop.Dialogs.Memory` supports static responses, FIFO response queues (`push_response/3` or passing a list in `start_link/1`), 1-arity callbacks receiving normalized option maps, and invocation `history/1`:

```elixir
alias Vitro.Desktop.Clipboard
alias Vitro.Desktop.Dialogs

{:ok, dialogs} =
  start_supervised({
    Dialogs.Memory,
    open_file: {:ok, "/tmp/notes.md"},
    save_file: [{:ok, "/tmp/export_1.md"}, :cancel],
    alert: fn opts -> {:ok, List.last(opts[:buttons] || ["OK"])} end
  })

assert {:ok, "/tmp/notes.md"} = Dialogs.Memory.open_file(dialogs, title: "Open Note")
assert {:ok, "/tmp/export_1.md"} = Dialogs.Memory.save_file(dialogs, default_name: "export.md")
assert :cancel = Dialogs.Memory.save_file(dialogs, default_name: "export.md")
assert {:ok, "Delete"} = Dialogs.Memory.alert(dialogs, "Delete?", buttons: ["Cancel", "Delete"])

assert [
         {:open_file, %{title: "Open Note"}},
         {:save_file, %{default_name: "export.md"}},
         {:save_file, %{default_name: "export.md"}},
         {:alert, %{title: "Delete?", buttons: ["Cancel", "Delete"]}}
       ] = Dialogs.Memory.history(dialogs)

{:ok, clipboard} = start_supervised({Clipboard.Memory, initial: "hello"})
assert {:ok, "hello"} = Clipboard.Memory.read(clipboard)
assert :ok = Clipboard.Memory.write(clipboard, "updated")
assert {:ok, "updated"} = Clipboard.Memory.read(clipboard)
```

### 2.3 Precompiled Artifact Resolution (`Vitro.Precompiled`)

`Vitro.Precompiled.ensure_installed/1` accepts a custom `:downloader` function (`(url, dest_path) -> :ok` or `(url) -> {:ok, binary}`), `:priv_dir`, `:triple`, `:version`, and `:expected_sha256` so release downloads, tar extraction, and checksum verification can be tested offline without network access:

```elixir
alias Vitro.Precompiled

triple = Precompiled.target_triple()
artifacts = Precompiled.required_artifacts(triple)

# Build a synthetic .tar.gz in tmp_dir and compute its SHA-256
tar_entries =
  Enum.map(artifacts, fn name ->
    src = Path.join(tmp_src_dir, name)
    File.write!(src, "stub-#{name}")
    {String.to_charlist(name), String.to_charlist(src)}
  end)

tar_path = Path.join(tmp_root, Precompiled.artifact_filename("0.1.0", triple))
:ok = :erl_tar.create(String.to_charlist(tar_path), tar_entries, [:compressed])
{:ok, valid_sha} = Precompiled.sha256_file(tar_path)

# Mock downloader succeeds and verifies checksum
assert {:ok, %{status: :installed}} =
         Precompiled.ensure_installed(
           priv_dir: tmp_priv_dir,
           triple: triple,
           version: "0.1.0",
           expected_sha256: valid_sha,
           downloader: fn _url, dest -> File.cp(tar_path, dest) end
         )

# Subsequent call short-circuits as :already_installed
assert {:ok, %{status: :already_installed}} =
         Precompiled.ensure_installed(
           priv_dir: tmp_priv_dir,
           triple: triple,
           downloader: fn _url, _dest -> flunk("must not re-download") end
         )

# Mismatched digest fails safely before extraction
assert {:error, :checksum_mismatch} =
         Precompiled.ensure_installed(
           priv_dir: Path.join(tmp_root, "priv_bad"),
           triple: triple,
           expected_sha256: String.duplicate("0", 64),
           downloader: fn _url, dest -> File.cp(tar_path, dest) end
         )
```

---

## 3. Live Debugging & Telemetry

### 3.1 `Vitro.Telemetry` & Frame Measurements

`Vitro.Telemetry` is a zero-dependency ETS dispatcher (`:vitro_telemetry_handlers`, `read_concurrency: true`). When no handlers are attached, `has_handlers?/1` and `execute/3` short-circuit in O(1) with zero allocations. Any handler that raises, throws, or exits is automatically detached without affecting `Vitro.Runtime`.

`Vitro.Runtime` emits three events:

| Event | Measurements | Metadata |
|---|---|---|
| `[:vitro, :frame, :stop]` | `%{total_us, render_us, reconcile_us, layout_us, encode_us, driver_us, changed_frames}` | `%{app, render_count}` |
| `[:vitro, :component, :restart]` | `%{count: 1}` | `%{component_id}` |
| `[:vitro, :hot_reload, :done]` | `%{module_count}` | `%{app, modules}` |

Attach a handler to stream live frame timings into a `Vitro.DevTools.Profiler` or logger:

```elixir
Vitro.Telemetry.attach(
  :my_frame_monitor,
  [:vitro, :frame, :stop],
  fn [:vitro, :frame, :stop], measurements, metadata, target_pid ->
    send(target_pid, {:frame_sample, measurements, metadata})
  end,
  self()
)
```

Always detach handlers on app shutdown or test `on_exit`:

```elixir
Vitro.Telemetry.detach(:my_frame_monitor)
```

### 3.2 `Vitro.DevTools.Inspector`

`Vitro.DevTools.Inspector` inspects live `Vitro.Runtime` processes and formats combined reconciler + layout snapshots:

- `Inspector.inspect_runtime(runtime_pid)` — Uses `:sys.get_state/1` and `Process.info/2` to return:
  ```elixir
  %{
    render_count: 12,
    focused_node: 7,
    memory_bytes: 98_432,
    process_info: %{memory: ..., message_queue_len: 0, reductions: ..., ...},
    component_count: 2
  }
  ```
- `Inspector.inspect_tree(reconciler_state, layout_state)` — Returns nested `%{id, type, key, frame, visual, layout, children}` maps.
- `Inspector.format_tree(reconciler_state, layout_state)` — Renders a compact ASCII tree for logs or overlays:
  ```text
  #1 :window key=:root {0.0, 0.0, 800.0, 600.0}
  └── #2 :view key=:col {16.0, 16.0, 768.0, 568.0}
      ├── #3 :text key=:title {16.0, 16.0, 120.0, 22.0}
      └── #4 :text_input key=:search {16.0, 46.0, 240.0, 36.0}
  ```

### 3.3 `Vitro.DevTools.Profiler`

`Vitro.DevTools.Profiler` is a fixed-capacity ring buffer (default `120` samples) tracking per-stage frame latencies and 120 Hz (`8 ms`) / 60 Hz (`16 ms`) budget overruns:

```elixir
alias Vitro.DevTools.Profiler

profiler =
  Profiler.new(120)
  |> Profiler.record_frame(measurements)

%{
  count: count,
  avg_ms: avg_ms,
  p50_ms: p50_ms,
  p95_ms: p95_ms,
  max_ms: max_ms,
  over_budget_8ms: over_8,
  over_budget_16ms: over_16
} = Profiler.summary(profiler)
```

For micro-benchmarking any expression in microseconds, use `Profiler.measure(fn -> ... end)` which returns `{duration_us, result}`.

### 3.4 `Vitro.DevTools.Overlay`

`Vitro.DevTools.Overlay.render/1` renders a ready-made DevTools panel displaying the frame profiler badge, `avg / p50`, `p95 / max`, `> 8ms budget` count, live BEAM telemetry (`:erlang.memory(:total)` in MB, process count, ETS table count), and an optional truncated ASCII node tree from `Inspector.format_tree/2`.

Include it conditionally in your root `render/1` (`mode: :floating` uses `:position => :absolute, top: 12.0, right: 12.0, z_index: 2000`; `mode: :docked` places it inline):

```elixir
overlay =
  if state.show_devtools do
    [
      Vitro.DevTools.Overlay.render(
        profiler: state.profiler,
        reconciler_state: state.reconciler_snapshot,
        layout_state: state.layout_snapshot,
        on_close: :toggle_devtools,
        mode: :floating,
        width: 340.0,
        max_tree_lines: 12
      )
    ]
  else
    []
  end

window([key: :root, title: "My App"], [main_content | overlay])
```

---

## 4. Performance & Memory Best Practices

Vitro targets a **120 Hz (`< 8 ms`) frame budget** and low desktop RAM (~52 MB RSS). Follow these practices to stay on the framework's fastest paths:

1. **Use `:memo` Keys on Expensive Subtrees:**
   When a node's `:memo` value is non-`nil`, unchanged (`old.memo == new.memo`), and its `:type` matches, `Vitro.Reconciler` skips diffing the node, its props, and its entire descendant subtree in **O(1)**.
   ```elixir
   column([key: :sidebar, memo: {state.active_route, state.theme_name}], [
     render_sidebar_items(state)
   ])
   ```
   Remember that `:memo` must include *every* piece of state or callback data the subtree depends on.

2. **Always Key Dynamic Child Lists:**
   Assign unique `:key` values (e.g., `key: {:row, item.id}`) on items produced by loops or conditional lists. `Vitro.Reconciler` matches keyed children by `{type, key}` in **O(n)** and computes the Longest Increasing Subsequence (LIS) in **O(n log n)** so stationary siblings emit zero `insert_child` ops and unchanged nodes keep their native OS views.

3. **Virtualize Large Collections with `Vitro.VirtualList`:**
   Never mount thousands of rows into a plain `scroll_view`. `Vitro.VirtualList.render/3` computes the visible slice in **O(1)** time and mounts only the visible viewport rows plus `:overscan`. For 100k+ datasets, pass `{total_count, fn idx -> fetch(idx) end}` or `{total_count, fn start, count -> slice(start, count) end}` rather than materializing a huge list every render.

4. **Reuse `Vitro.TextMetrics.Cache.handle/1` for Lock-Free Text Sizing:**
   When calling `Vitro.TextMetrics.Cache` or passing `:text_cache` into `Vitro.Layout.compute/4`, resolve a `%Vitro.TextMetrics.Cache.Handle{}` via `Cache.handle(cache_pid_or_name)`. `Vitro.Runtime` does this automatically at startup so every layout pass reads cached text dimensions directly from `:ets` (`read_concurrency: true`) and updates `:atomics` counters without sending `GenServer` messages. Furthermore, `Vitro.Layout` skips text pre-warming whenever the viewport is unchanged and none of the dirty nodes are `:text` nodes.

5. **Preserve Zero-Copy `iodata` End-to-End:**
   `Vitro.Protocol.encode_batch/1` returns `iodata()` (iolists) and leaves binaries larger than 64 bytes as separate elements instead of copying them. Native drivers (`Vitro.Driver.MacOS`, `Linux`, `Windows`) forward `iodata` directly to `Port.command/2` without calling `IO.iodata_to_binary/1`. In custom drivers or benchmarks, avoid unnecessary `IO.iodata_to_binary/1` flattening.

6. **Use `Vitro.Packager.desktop_vm_args/0` for Packaged Desktop Apps:**
   Default server BEAM settings spawn a scheduler per CPU core with busy-wait spinning (`+sbwt`), which inflates idle wakeups and memory overhead for GUI apps. `Vitro.Packager.desktop_vm_args/0` sets:
   ```text
   +S 2:2 +SDcpu 1:1 +SDio 1 +sbwt none +sbwtdcpu none +sbwtdio none +MMscs 16 +MHlmbcs 256 +MBlmbcs 256 +MBas aobf +MEas aobf
   ```
   This caps schedulers (`2:2`), disables busy-waiting, and enables compact allocator carrier sizing—keeping desktop ERTS memory compact and battery-friendly. For mobile targets, `Vitro.Mobile.Packager.mobile_vm_args(:ios)` additionally includes `--disable-jit` for Apple W^X compliance and tighter `8` MB supercarrier sizing (`+MMscs 8 +MHlmbcs 128 +MBlmbcs 128`).

7. **Keep Heavy I/O Off the UI Loop:**
   Run network calls, disk indexing, or heavy CPU work through `Vitro.Async` (which provides monotonic generation tokens to discard stale results automatically) and read cached data lock-free from a named `Vitro.Store` backed by ETS/DETS. See [Stateful Components, OTP Supervision, and Concurrency](components_and_otp.md).

---

## Next Steps

- Review [Desktop Packaging and Mobile Builds](packaging_and_mobile.md) to ship tuned desktop and mobile bundles.
- Explore the [Architecture Guide](../architecture.md) for a deep dive into the hot-path optimizations behind Vitro's `< 1 ms` updates.
