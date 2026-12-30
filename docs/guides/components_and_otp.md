# Stateful Components, OTP Supervision, and Concurrency

Vitro treats UI components as real OTP processes, giving desktop and mobile interfaces process-level crash isolation, race-free async work, offline-first ETS/DETS storage, PubSub messaging, and O(1) list virtualization.

---

## 1. Supervised Stateful Components (`Vitro.Component`)

While a root `Vitro.App` manages application-level state, subtrees with independent state and lifecycle can implement `Vitro.Component`:

```elixir
defmodule CounterWidget do
  use Vitro.Component

  import Vitro.UI
  alias Vitro.Widgets

  @impl true
  def init(props) do
    %{count: Map.get(props, :initial, 0)}
  end

  @impl true
  def render(state, props) do
    label = Map.get(props, :label, "Count")

    row([key: :widget_row, gap: 8.0, align: :center], [
      text("#{label}: #{state.count}", key: :widget_text),
      Widgets.button("+1", key: :widget_btn, on_click: :inc)
    ])
  end

  @impl true
  def handle_event(:inc, _event, state) do
    %{state | count: state.count + 1}
  end
end
```

Mount it anywhere inside a `Vitro.App` or another component using `Vitro.UI.component/3` (or `Vitro.Node.component/3`):

```elixir
Vitro.UI.component(CounterWidget, :sidebar_counter, %{initial: 10, label: "Items"})
```

### Crash Isolation & Automatic Subtree Healing

1. Each mounted `{module, id}` runs inside a dedicated `Vitro.Runtime.ComponentServer` (`GenServer` with `restart: :permanent`) supervised by `Vitro.Runtime`'s `DynamicSupervisor`.
2. `Vitro.Runtime` maintains a `node_owners` mapping so events bubbling up from nodes rendered by `CounterWidget` are dispatched directly to that component's `ComponentServer`.
3. If `CounterWidget` raises or exits:
   - The root `Vitro.App` window and all sibling components stay alive and responsive.
   - `Vitro.Runtime` temporarily uses the last cached node subtree if needed while `DynamicSupervisor` restarts `ComponentServer`.
   - On restart, `ComponentServer.init/1` re-initializes from `props` and sends `{:vitro_component_ready, comp_id, new_pid}` to `Vitro.Runtime`.
   - `Vitro.Runtime` rebinds the PID, re-renders `comp_id`, diffs only the affected subtree, and commits the recovery batch to the driver.

You can inspect a running component's PID via `Vitro.Runtime.component_pid/2` or its internal state via `Vitro.Runtime.ComponentServer.get_state/1`.

---

## 2. Race-Free Async Tasks (`Vitro.Async`)

UI apps frequently trigger overlapping searches, network requests, or background computations where an older request finishing late must never overwrite newer UI state.

`Vitro.Async` solves this with strictly monotonic generation tokens per key under an internal `Task.Supervisor`:

```elixir
{:ok, async} = Vitro.Async.start_link(name: MyApp.Async)

# Inside handle_event/3 of a Vitro.App or Vitro.Component:
{:ok, token} =
  Vitro.Async.run(MyApp.Async, :search, self(), fn ->
    perform_expensive_search(query)
  end)

# Store `token` in state so you can match or cancel:
%{state | search_token: token, loading: true}
```

Handle the result in `handle_info/2`:

```elixir
@impl true
def handle_info({:vitro_async, :search, token, {:ok, results}}, %{search_token: token} = state) do
  %{state | results: results, loading: false}
end

def handle_info({:vitro_async, :search, token, {:error, reason}}, %{search_token: token} = state) do
  %{state | error: inspect(reason), loading: false}
end

def handle_info({:vitro_async, :search, _stale_token, _outcome}, state) do
  state
end
```

- Calling `Vitro.Async.run/4` again with the same `key` (`:search`) supersedes the previous token; if the older task finishes afterward, `Vitro.Async` drops its message automatically.
- Calling `Vitro.Async.cancel(async, :search)` invalidates the active token and terminates the running child task via `Task.Supervisor.terminate_child/2`.
- Crashes or exceptions inside `fun.()` are caught or reported via `:DOWN` monitoring as `{:vitro_async, key, token, {:error, reason}}` without crashing `Vitro.Async` or the UI process.

---

## 3. Offline-First Persistence (`Vitro.Store`)

`Vitro.Store` pairs a `read_concurrency: true` ETS table with optional DETS disk persistence and automatic `Vitro.PubSub` change broadcasts:

```elixir
{:ok, _pubsub} = Vitro.PubSub.start_link(name: MyApp.PubSub)

{:ok, _store} =
  Vitro.Store.start_link(
    name: MyApp.Store,
    path: Path.join(System.user_home!(), ".my_app/store.dets"),
    pubsub: MyApp.PubSub,
    pubsub_topic: :notes
  )
```

Operations:

- `Vitro.Store.put(MyApp.Store, key, value)` — Writes to ETS (and DETS if `:path` was set) and broadcasts `{:store_changed, key, value}` if `:pubsub` is configured.
- `Vitro.Store.get(MyApp.Store, key, default \\ nil)` — Reads **directly from ETS** without GenServer message overhead when `name` is an atom.
- `Vitro.Store.delete(MyApp.Store, key)` — Deletes from ETS/DETS and broadcasts `{:store_changed, key, nil}` if the key existed.
- `Vitro.Store.all(MyApp.Store)` — Returns all entries as a map.
- `Vitro.Store.sync(MyApp.Store)` — Flushes pending DETS writes to disk (no-op for in-memory stores).

---

## 4. PubSub Messaging (`Vitro.PubSub`)

`Vitro.PubSub` is a zero-dependency wrapper over Elixir's `:duplicate` `Registry`:

```elixir
{:ok, _} = Vitro.PubSub.start_link(name: MyApp.PubSub, partitions: 1)

# Inside a component or app process:
:ok = Vitro.PubSub.subscribe(MyApp.PubSub, :notes)

# Broadcast from anywhere:
:ok = Vitro.PubSub.broadcast(MyApp.PubSub, :notes, {:note_saved, note_id})

# Unsubscribe when no longer interested (automatic on process exit):
:ok = Vitro.PubSub.unsubscribe(MyApp.PubSub, :notes)
```

`Vitro.PubSub.subscribe/2` is idempotent for the calling process, and `Registry` automatically cleans up subscriptions if the subscriber exits.

---

## 5. Virtualized Lists (`Vitro.VirtualList`)

For datasets with thousands or hundreds of thousands of rows, mounting every row as a native node would waste memory and layout time. `Vitro.VirtualList` computes the visible slice in **O(1)** time and mounts only the visible items plus an `:overscan` buffer inside a `:scroll_view`:

```elixir
Vitro.VirtualList.render(
  {total_count, fn idx -> fetch_item(idx) end},
  [
    key: :items_list,
    item_height: 44.0,
    scroll_y: state.scroll_y,
    viewport_height: 500.0,
    flex_grow: 1.0,
    overscan: 4,
    on_scroll: :list_scrolled
  ],
  fn item, idx ->
    Vitro.UI.row([key: {:row, idx}, height: 40.0], [
      Vitro.UI.text(item.title, key: {:title, idx})
    ])
  end
)
```

Supported data sources for `Vitro.VirtualList.render/3`:
- `{total_count, fn idx -> item end}` or `{total_count, fn start_idx, count -> items end}` (recommended for 100k+ items)
- A `tuple` of items (`O(1)` `elem/2` indexing)
- A `list` of items
- A non-negative integer `count` (passes the `0`-based index as the item)

Handle `:on_scroll` in `handle_event/3` to keep `scroll_y` synchronized:

```elixir
def handle_event(:list_scrolled, %{data: %{scroll_y: sy}}, state) do
  %{state | scroll_y: sy}
end
```

You can also invoke `Vitro.VirtualList.visible_range/5` directly to inspect `%{start_index, end_index, offset_y, total_height, visible_count}`.
