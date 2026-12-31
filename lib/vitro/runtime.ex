defmodule Vitro.Runtime do
  @moduledoc """
  OTP runtime orchestrating a live Vitro application.

  `Vitro.Runtime` manages:

    * Application state (`Vitro.App`) and supervised stateful child components
      (`Vitro.Runtime.ComponentServer` under a `DynamicSupervisor`).
    * Component subtree resolution, ownership tracking, and automatic crash
      recovery without terminating the application window.
    * Incremental tree diffing (`Vitro.Reconciler`), incremental Flexbox layout
      (`Vitro.Layout`), binary protocol batching (`Vitro.Protocol`), and driver
      submission (`Vitro.Driver`).
    * Frame coalescing when `:frame_interval_ms > 0` and immediate synchronous
      flushing when `:frame_interval_ms == 0`.
    * Input event routing with focus tracking, viewport resize handling, and
      parent-chain bubbling.
  """

  use GenServer

  alias Vitro.Driver.Memory
  alias Vitro.Layout
  alias Vitro.Node
  alias Vitro.Protocol
  alias Vitro.Protocol.Event
  alias Vitro.Reconciler
  alias Vitro.Runtime.ComponentServer
  alias Vitro.Telemetry
  alias Vitro.TextMetrics.Cache

  defstruct [
    :app,
    :app_state,
    :driver_mod,
    :driver,
    :viewport,
    :text_cache,
    :text_cache_handle,
    :frame_interval_ms,
    :component_sup,
    :reconciler,
    :layout,
    :last_app_tree,
    :focused_node_id,
    :flush_timer,
    render_count: 0,
    dirty: false,
    app_dirty: true,
    layout_dirty_all: true,
    dirty_components: MapSet.new(),
    components: %{},
    component_meta: %{},
    component_monitors: %{},
    component_cache: %{},
    suppressed_dirty: %{},
    node_owners: %{}
  ]

  ## Client API

  @doc """
  Starts a `Vitro.Runtime` GenServer for a `Vitro.App` module.

  ## Options

    * `:app` - Module implementing `Vitro.App` (required).
    * `:app_opts` - Keyword options passed to `app.init/1` (default `[]`).
    * `:driver_mod` - Driver module implementing `Vitro.Driver`
      (default `Vitro.Driver.Memory`).
    * `:driver` - Running driver server (required).
    * `:viewport` - Initial `{width, height}` tuple (default `{800.0, 600.0}`).
    * `:text_cache` - Optional `Vitro.TextMetrics.Cache` server.
    * `:frame_interval_ms` - Coalescing window in ms; `0` flushes immediately
      (default `0`).
    * `:name` - Optional GenServer registration name.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) when is_list(opts) do
    {gen_opts, init_opts} =
      case Keyword.pop(opts, :name) do
        {nil, rest} -> {[], rest}
        {name, rest} -> {[name: name], rest}
      end

    GenServer.start_link(__MODULE__, init_opts, gen_opts)
  end

  @doc """
  Forces any pending coalesced render/layout/commit cycle immediately.
  """
  @spec flush(GenServer.server()) :: :ok
  def flush(runtime) do
    GenServer.call(runtime, :flush)
  end

  @doc """
  Forces an immediate re-render of the application and all mounted components
  while preserving `app_state` and component state.
  """
  @spec force_render(GenServer.server()) :: :ok
  def force_render(runtime) do
    GenServer.call(runtime, :force_render)
  end

  @doc """
  Synchronously delivers `msg` to the application's `handle_info/2` callback.
  """
  @spec send_app_message(GenServer.server(), term()) :: :ok
  def send_app_message(runtime, msg) do
    GenServer.call(runtime, {:app_message, msg})
  end

  @doc """
  Returns the currently focused node ID, or `nil` if no node is focused.
  """
  @spec focused_node(GenServer.server()) :: pos_integer() | nil
  def focused_node(runtime) do
    GenServer.call(runtime, :focused_node)
  end

  @doc """
  Advances keyboard focus to the next focusable `:text_input` node in
  pre-order tree traversal, wrapping around at the end.

  Returns the newly focused node ID, or `nil` if no focusable node exists.
  """
  @spec focus_next(GenServer.server()) :: pos_integer() | nil
  def focus_next(runtime) do
    GenServer.call(runtime, :focus_next)
  end

  @doc """
  Moves keyboard focus backward to the previous focusable `:text_input` node
  in pre-order tree traversal, wrapping around at the start.

  Returns the newly focused node ID, or `nil` if no focusable node exists.
  """
  @spec focus_prev(GenServer.server()) :: pos_integer() | nil
  def focus_prev(runtime) do
    GenServer.call(runtime, :focus_prev)
  end

  @doc """
  Returns `{:ok, pid}` for a mounted component `comp_id`, or `:error`.
  """
  @spec component_pid(GenServer.server(), term()) :: {:ok, pid()} | :error
  def component_pid(runtime, comp_id) do
    GenServer.call(runtime, {:component_pid, comp_id})
  end

  @doc """
  Returns the total number of completed render/reconcile/layout cycles.
  """
  @spec render_count(GenServer.server()) :: non_neg_integer()
  def render_count(runtime) do
    GenServer.call(runtime, :render_count)
  end

  @doc """
  Returns the current root `Vitro.App` state.
  """
  @spec app_state(GenServer.server()) :: term()
  def app_state(runtime) do
    GenServer.call(runtime, :app_state)
  end

  ## Server Callbacks

  @impl GenServer
  def init(opts) do
    app = Keyword.fetch!(opts, :app)
    app_opts = Keyword.get(opts, :app_opts, [])
    driver_mod = Keyword.get(opts, :driver_mod, Memory)
    driver = Keyword.fetch!(opts, :driver)
    {vw, vh} = Keyword.get(opts, :viewport, {800.0, 600.0})
    text_cache = Keyword.get(opts, :text_cache, nil)
    text_cache_handle = if text_cache != nil, do: Cache.handle(text_cache), else: nil
    frame_interval_ms = Keyword.get(opts, :frame_interval_ms, 0)

    # Each component lives in its own supervised GenServer so a component crash
    # restarts only that subtree without terminating siblings or the main window.
    {:ok, component_sup} =
      DynamicSupervisor.start_link(
        strategy: :one_for_one,
        max_restarts: Keyword.get(opts, :component_max_restarts, 1_000),
        max_seconds: Keyword.get(opts, :component_max_seconds, 5)
      )

    :ok = driver_mod.subscribe(driver, self())
    app_state = app.init(app_opts)

    state = %__MODULE__{
      app: app,
      app_state: app_state,
      driver_mod: driver_mod,
      driver: driver,
      viewport: {vw * 1.0, vh * 1.0},
      text_cache: text_cache,
      text_cache_handle: text_cache_handle,
      frame_interval_ms: frame_interval_ms,
      component_sup: component_sup,
      reconciler: Reconciler.new(),
      layout: Layout.new()
    }

    {:ok, do_render(state)}
  end

  @impl GenServer
  def handle_call(:flush, _from, state) do
    state = cancel_flush_timer(state)

    state =
      if state.dirty do
        do_render(state)
      else
        state
      end

    {:reply, :ok, state}
  end

  def handle_call(:force_render, _from, state) do
    {:reply, :ok, perform_force_render(state)}
  end

  def handle_call({:app_message, msg}, _from, state) do
    state = apply_app_info(state, msg)
    {:reply, :ok, maybe_schedule_flush(state)}
  end

  def handle_call(:focused_node, _from, state) do
    {:reply, state.focused_node_id, state}
  end

  def handle_call(:focus_next, _from, state) do
    next_state = cycle_focus(state, :next)
    {:reply, next_state.focused_node_id, next_state}
  end

  def handle_call(:focus_prev, _from, state) do
    next_state = cycle_focus(state, :prev)
    {:reply, next_state.focused_node_id, next_state}
  end

  def handle_call({:component_pid, comp_id}, _from, state) do
    reply =
      case Map.fetch(state.components, comp_id) do
        {:ok, pid} when is_pid(pid) -> {:ok, pid}
        _ -> :error
      end

    {:reply, reply, state}
  end

  def handle_call(:render_count, _from, state) do
    {:reply, state.render_count, state}
  end

  def handle_call(:app_state, _from, state) do
    {:reply, state.app_state, state}
  end

  @impl GenServer
  def handle_info({:vitro_event, %Event{} = event}, state) do
    state = handle_ui_event(state, event)
    {:noreply, maybe_schedule_flush(state)}
  end

  def handle_info({:vitro_component_ready, comp_id, new_pid}, state) do
    case Map.fetch(state.components, comp_id) do
      {:ok, ^new_pid} ->
        # Already registered when started synchronously during render.
        {:noreply, state}

      {:ok, _old_pid_or_nil} ->
        state = rebind_component_pid(state, comp_id, new_pid)
        Telemetry.execute([:vitro, :component, :restart], %{count: 1}, %{component_id: comp_id})
        {:noreply, maybe_schedule_flush(state)}

      :error ->
        # Unmounted before ready message arrived; ignore.
        {:noreply, state}
    end
  end

  def handle_info({:vitro_component_dirty, comp_id}, state) do
    # Synchronous dispatch_event/3 already dirtied this component for the current
    # cycle; consume its matching async notification to prevent a duplicate render.
    case Map.get(state.suppressed_dirty, comp_id, 0) do
      n when n > 0 ->
        suppressed =
          if n == 1 do
            Map.delete(state.suppressed_dirty, comp_id)
          else
            Map.put(state.suppressed_dirty, comp_id, n - 1)
          end

        {:noreply, %{state | suppressed_dirty: suppressed}}

      _ ->
        if Map.has_key?(state.components, comp_id) do
          state = %{
            state
            | dirty: true,
              dirty_components: MapSet.put(state.dirty_components, comp_id)
          }

          {:noreply, maybe_schedule_flush(state)}
        else
          {:noreply, state}
        end
    end
  end

  def handle_info({:flush_frame, token}, %{flush_timer: {token, _timer_ref}} = state) do
    state = %{state | flush_timer: nil}

    state =
      if state.dirty do
        do_render(state)
      else
        state
      end

    {:noreply, state}
  end

  def handle_info({:flush_frame, _stale_token}, state) do
    {:noreply, state}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case find_monitored_component(state.component_monitors, ref) do
      {:ok, comp_id} ->
        state = %{
          state
          | components: Map.put(state.components, comp_id, nil),
            component_monitors: Map.delete(state.component_monitors, comp_id)
        }

        {:noreply, state}

      :error ->
        {:noreply, state}
    end
  end

  def handle_info({:vitro_hot_reload, modules}, state) do
    state = perform_force_render(state)
    reloaded = List.wrap(modules)

    Telemetry.execute(
      [:vitro, :hot_reload, :done],
      %{module_count: length(reloaded)},
      %{app: state.app, modules: reloaded}
    )

    {:noreply, state}
  end

  def handle_info(msg, state) do
    state = apply_app_info(state, msg)
    {:noreply, maybe_schedule_flush(state)}
  end

  ## Event Handling

  defp handle_ui_event(state, %Event{} = event) do
    state = apply_event_side_effects(state, event)

    with {handler_key, dispatched_event} when handler_key != nil <- prepare_event_dispatch(event),
         target_id when is_integer(target_id) <- resolve_target_node(state, dispatched_event),
         {:ok, owner_node_id, event_tag} <-
           bubble_event(state.reconciler, target_id, handler_key) do
      dispatch_to_owner(state, owner_node_id, event_tag, dispatched_event)
    else
      _ -> state
    end
  end

  defp apply_event_side_effects(state, %Event{type: :window_resize, data: data}) do
    w = Map.get(data, :width, elem(state.viewport, 0)) * 1.0
    h = Map.get(data, :height, elem(state.viewport, 1)) * 1.0
    %{state | viewport: {w, h}, layout_dirty_all: true, dirty: true}
  end

  defp apply_event_side_effects(state, %Event{type: :focus_changed, node_id: node_id, data: data}) do
    focused_id =
      if Map.get(data, :focused, false) and is_integer(node_id) and node_id > 0 do
        node_id
      else
        nil
      end

    %{state | focused_node_id: focused_id}
  end

  defp apply_event_side_effects(state, %Event{type: :key_down, data: data}) do
    case Map.get(data, :key_code) do
      # macOS NSEvent reports Tab as virtual keyCode 48; other drivers report ASCII 9.
      code when code in [48, 9] ->
        modifiers = Map.get(data, :modifiers) || 0
        direction = if Bitwise.band(modifiers, 1) != 0, do: :prev, else: :next
        cycle_focus(state, direction)

      _ ->
        state
    end
  end

  defp apply_event_side_effects(state, _event), do: state

  defp cycle_focus(state, direction) do
    next_focused =
      case focusable_node_ids(state.reconciler) do
        [] ->
          nil

        ids ->
          count = length(ids)

          case Enum.find_index(ids, &(&1 == state.focused_node_id)) do
            nil ->
              if direction == :prev, do: List.last(ids), else: hd(ids)

            idx ->
              offset = if direction == :prev, do: -1, else: 1
              Enum.at(ids, rem(idx + offset + count, count))
          end
      end

    %{state | focused_node_id: next_focused}
  end

  defp focusable_node_ids(%Reconciler.State{root_id: nil}), do: []

  defp focusable_node_ids(%Reconciler.State{nodes: nodes, root_id: root_id}) do
    collect_focusable(root_id, nodes, []) |> Enum.reverse()
  end

  defp collect_focusable(node_id, nodes, acc) do
    case Map.get(nodes, node_id) do
      nil ->
        acc

      entry ->
        acc = if focusable_entry?(entry), do: [node_id | acc], else: acc

        Enum.reduce(entry.children_ids, acc, fn child_id, inner_acc ->
          collect_focusable(child_id, nodes, inner_acc)
        end)
    end
  end

  defp focusable_entry?(%{type: :text_input, visual: visual}) do
    Map.get(visual, :disabled) != true
  end

  defp focusable_entry?(_entry), do: false

  # Native hosts encode right-click context menu selections and file drops over
  # VITRO_EVENT_TEXT_CHANGED using an ASCII Unit Separator (\x1F) prefix so the
  # C ABI v1 wire format stays unchanged while Runtime routes them semantically.
  defp prepare_event_dispatch(
         %Event{type: :text_changed, data: %{text: "\x1Fvitro_ctx:" <> item}} = event
       ) do
    {:on_context_menu, %{event | data: Map.put(event.data, :item, item)}}
  end

  defp prepare_event_dispatch(
         %Event{type: :text_changed, data: %{text: "\x1Fvitro_drop:" <> rest}} = event
       ) do
    paths = String.split(rest, "\n", trim: true)
    {:on_file_drop, %{event | data: Map.put(event.data, :paths, paths)}}
  end

  defp prepare_event_dispatch(%Event{} = event) do
    {event_handler_key(event), event}
  end

  defp event_handler_key(%Event{type: :pointer_down}), do: :on_click
  defp event_handler_key(%Event{type: :text_changed}), do: :on_change
  defp event_handler_key(%Event{type: :key_down}), do: :on_key_down
  defp event_handler_key(%Event{type: :key_up}), do: :on_key_up

  defp event_handler_key(%Event{type: :focus_changed, data: data}) do
    if Map.get(data, :focused, false), do: :on_focus, else: :on_blur
  end

  defp event_handler_key(%Event{type: :scroll}), do: :on_scroll
  defp event_handler_key(%Event{type: :window_close}), do: :on_close
  defp event_handler_key(%Event{type: :window_resize}), do: :on_resize
  defp event_handler_key(_event), do: nil

  defp resolve_target_node(state, %Event{type: type, node_id: 0})
       when type in [:key_down, :key_up] do
    state.focused_node_id
  end

  defp resolve_target_node(state, %Event{type: type, node_id: 0})
       when type in [:window_resize, :window_close] do
    state.reconciler.root_id
  end

  defp resolve_target_node(_state, %Event{node_id: 0}), do: nil
  defp resolve_target_node(_state, %Event{node_id: node_id}), do: node_id

  defp bubble_event(_reconciler, nil, _handler_key), do: :error

  defp bubble_event(reconciler, node_id, handler_key) do
    case Map.fetch(reconciler.nodes, node_id) do
      {:ok, entry} ->
        events = Map.get(reconciler.event_map, node_id, %{})

        case Map.fetch(events, handler_key) do
          {:ok, tag} when tag != nil ->
            {:ok, node_id, tag}

          _ ->
            bubble_event(reconciler, entry.parent_id, handler_key)
        end

      :error ->
        :error
    end
  end

  defp dispatch_to_owner(state, owner_node_id, event_tag, event) do
    case Map.get(state.node_owners, owner_node_id) do
      nil ->
        new_app_state = state.app.handle_event(event_tag, event, state.app_state)
        %{state | app_state: new_app_state, dirty: true, app_dirty: true}

      comp_id ->
        dispatch_to_component(state, comp_id, event_tag, event)
    end
  end

  defp dispatch_to_component(state, comp_id, event_tag, event) do
    case Map.get(state.components, comp_id) do
      pid when is_pid(pid) ->
        case safe_dispatch_component_event(pid, event_tag, event) do
          :ok ->
            suppressed = Map.update(state.suppressed_dirty, comp_id, 1, &(&1 + 1))

            %{
              state
              | dirty: true,
                dirty_components: MapSet.put(state.dirty_components, comp_id),
                suppressed_dirty: suppressed
            }

          :error ->
            # Component crashed; supervisor will restart it and send :vitro_component_ready.
            state
        end

      _ ->
        state
    end
  end

  defp safe_dispatch_component_event(pid, event_tag, event) do
    ComponentServer.dispatch_event(pid, event_tag, event)
  catch
    :exit, _reason -> :error
  end

  defp apply_app_info(state, msg) do
    new_app_state = state.app.handle_info(msg, state.app_state)
    %{state | app_state: new_app_state, dirty: true, app_dirty: true}
  end

  ## Rendering & Reconciliation Pipeline

  defp maybe_schedule_flush(%{dirty: false} = state), do: state

  defp maybe_schedule_flush(%{frame_interval_ms: 0} = state) do
    state = cancel_flush_timer(state)
    do_render(state)
  end

  defp maybe_schedule_flush(%{flush_timer: nil, frame_interval_ms: ms} = state) when ms > 0 do
    # Tag the timer with a unique ref so a message already queued before cancel_timer/1
    # cannot trigger a stale flush later.
    token = make_ref()
    timer_ref = Process.send_after(self(), {:flush_frame, token}, ms)
    %{state | flush_timer: {token, timer_ref}}
  end

  defp maybe_schedule_flush(state), do: state

  defp cancel_flush_timer(%{flush_timer: nil} = state), do: state

  defp cancel_flush_timer(%{flush_timer: {_token, timer_ref}} = state) do
    Process.cancel_timer(timer_ref)
    %{state | flush_timer: nil}
  end

  defp perform_force_render(state) do
    state = cancel_flush_timer(state)
    all_comp_ids = state.components |> Map.keys() |> MapSet.new()

    state = %{
      state
      | dirty: true,
        app_dirty: true,
        dirty_components: MapSet.union(state.dirty_components, all_comp_ids)
    }

    do_render(state)
  end

  defp do_render(state) do
    instrument? = Telemetry.has_handlers?([:vitro, :frame, :stop])
    t0 = if instrument?, do: System.monotonic_time(:microsecond), else: 0

    raw_tree =
      if state.app_dirty or is_nil(state.last_app_tree) do
        state.app.render(state.app_state)
      else
        state.last_app_tree
      end

    {resolved_tree, shape_tree, state, active_comp_ids} = resolve_tree(raw_tree, state)
    state = unmount_removed_components(state, active_comp_ids)
    t1 = if instrument?, do: System.monotonic_time(:microsecond), else: 0

    {reconciler, ops, dirty_layout_ids, _event_map} =
      Reconciler.reconcile(state.reconciler, resolved_tree)

    # O(1) skip for pure Vitro.App trees: with no mounted ComponentServers, every
    # node belongs to the root app so there is no per-node ownership map to build.
    node_owners =
      if map_size(state.components) == 0 do
        %{}
      else
        build_node_owners(reconciler.nodes, reconciler.root_id, shape_tree)
      end

    t2 = if instrument?, do: System.monotonic_time(:microsecond), else: 0

    dirty_ids =
      if state.layout_dirty_all do
        :all
      else
        dirty_layout_ids
      end

    layout_opts =
      [viewport: state.viewport, dirty_ids: dirty_ids]
      |> maybe_put_text_cache(state.text_cache_handle)

    {layout, changed_frames} =
      Layout.compute(state.layout, reconciler.nodes, reconciler.root_id, layout_opts)

    frame_ops = Layout.to_frame_ops(changed_frames)
    t3 = if instrument?, do: System.monotonic_time(:microsecond), else: 0

    {reconciler, encode_us, driver_us, t_end} =
      if ops != [] or frame_ops != [] do
        {batch_id, next_reconciler} = Reconciler.next_batch_id(reconciler)
        batch_ops = assemble_batch_ops(ops, frame_ops, {:commit_batch, batch_id})
        t4 = if instrument?, do: System.monotonic_time(:microsecond), else: 0
        {:ok, iodata} = Protocol.encode_batch(batch_ops)
        t5 = if instrument?, do: System.monotonic_time(:microsecond), else: 0
        :ok = state.driver_mod.apply_batch(state.driver, iodata)
        t6 = if instrument?, do: System.monotonic_time(:microsecond), else: 0
        {next_reconciler, max(0, t5 - t4), max(0, t6 - t5), t6}
      else
        {reconciler, 0, 0, t3}
      end

    new_render_count = state.render_count + 1

    if instrument? do
      Telemetry.execute(
        [:vitro, :frame, :stop],
        %{
          total_us: max(0, t_end - t0),
          render_us: max(0, t1 - t0),
          reconcile_us: max(0, t2 - t1),
          layout_us: max(0, t3 - t2),
          encode_us: encode_us,
          driver_us: driver_us,
          changed_frames: length(changed_frames)
        },
        %{app: state.app, render_count: new_render_count}
      )
    end

    %{
      state
      | reconciler: reconciler,
        layout: layout,
        last_app_tree: raw_tree,
        node_owners: node_owners,
        render_count: new_render_count,
        dirty: false,
        app_dirty: false,
        layout_dirty_all: false,
        dirty_components: MapSet.new()
    }
  end

  defp maybe_put_text_cache(opts, nil), do: opts
  defp maybe_put_text_cache(opts, cache), do: Keyword.put(opts, :text_cache, cache)

  defp assemble_batch_ops([], frame_ops, commit_op), do: frame_ops ++ [commit_op]
  defp assemble_batch_ops(ops, [], commit_op), do: ops ++ [commit_op]
  defp assemble_batch_ops(ops, frame_ops, commit_op), do: ops ++ frame_ops ++ [commit_op]

  ## Component Resolution & Lifecycle

  defp resolve_tree(node, state) do
    {resolved, shape, next_state, active_comps} =
      resolve_node(node, state, MapSet.new())

    {resolved, shape, next_state, active_comps}
  end

  defp resolve_node(%Node{type: :component} = node, state, active_comps) do
    mod = Map.fetch!(node.visual, :module)
    comp_id = Map.get(node.visual, :id, node.key || mod)
    props = node.visual |> Map.get(:props, %{}) |> normalize_props()

    active_comps = MapSet.put(active_comps, comp_id)
    {pid, state} = ensure_component_server(state, comp_id, mod, props)

    {rendered_raw, state} = render_component_subtree(state, comp_id, pid, props)

    {resolved_child, child_shape, state, active_comps} =
      resolve_node(rendered_raw, state, active_comps)

    shape =
      case child_shape do
        {:override, _inner_cid, _} -> child_shape
        {:inherit, sub_shapes} -> {:override, comp_id, sub_shapes}
      end

    {resolved_child, shape, state, active_comps}
  end

  defp resolve_node(%Node{children: children} = node, state, active_comps) do
    {rev_children, rev_shapes, next_state, next_active} =
      Enum.reduce(children, {[], [], state, active_comps}, fn child,
                                                              {acc_c, acc_s, acc_st, acc_act} ->
        {rc, rs, next_st, next_act} = resolve_node(child, acc_st, acc_act)
        {[rc | acc_c], [rs | acc_s], next_st, next_act}
      end)

    resolved_node = %{node | children: Enum.reverse(rev_children)}
    {resolved_node, {:inherit, Enum.reverse(rev_shapes)}, next_state, next_active}
  end

  defp ensure_component_server(state, comp_id, mod, props) do
    case {Map.fetch(state.components, comp_id), Map.get(state.component_meta, comp_id)} do
      {{:ok, pid}, %{module: ^mod}} when is_pid(pid) ->
        {pid, state}

      {{:ok, nil}, %{module: ^mod}} ->
        # Currently restarting under DynamicSupervisor; wait for :vitro_component_ready.
        {nil, state}

      {{:ok, old_pid}, _other_meta} ->
        state = terminate_component_pid(state, comp_id, old_pid)
        start_component_server(state, comp_id, mod, props)

      {:error, _} ->
        start_component_server(state, comp_id, mod, props)
    end
  end

  defp start_component_server(state, comp_id, mod, props) do
    child_spec =
      {ComponentServer, [module: mod, id: comp_id, props: props, runtime: self()]}

    {:ok, pid} = DynamicSupervisor.start_child(state.component_sup, child_spec)
    ref = Process.monitor(pid)

    state = %{
      state
      | components: Map.put(state.components, comp_id, pid),
        component_meta: Map.put(state.component_meta, comp_id, %{module: mod, props: props}),
        component_monitors: Map.put(state.component_monitors, comp_id, ref)
    }

    {pid, state}
  end

  defp rebind_component_pid(state, comp_id, new_pid) do
    state =
      case Map.get(state.component_monitors, comp_id) do
        nil ->
          state

        old_ref ->
          Process.demonitor(old_ref, [:flush])
          state
      end

    new_ref = Process.monitor(new_pid)

    %{
      state
      | components: Map.put(state.components, comp_id, new_pid),
        component_monitors: Map.put(state.component_monitors, comp_id, new_ref),
        component_cache: Map.delete(state.component_cache, comp_id),
        dirty: true,
        dirty_components: MapSet.put(state.dirty_components, comp_id)
    }
  end

  defp render_component_subtree(state, comp_id, nil, _props) do
    # While DynamicSupervisor is restarting a crashed component, keep showing its
    # last rendered subtree (or an empty view) until :vitro_component_ready arrives.
    fallback =
      case Map.get(state.component_cache, comp_id) do
        %{node: cached_node} -> cached_node
        nil -> %Node{type: :view}
      end

    {fallback, state}
  end

  defp render_component_subtree(state, comp_id, pid, props) do
    cached = Map.get(state.component_cache, comp_id)

    needs_render? =
      MapSet.member?(state.dirty_components, comp_id) or is_nil(cached) or cached.props != props

    if needs_render? do
      case safe_render_component(pid, props) do
        {:ok, %Node{} = rendered_node} ->
          meta = Map.update(state.component_meta, comp_id, %{props: props}, &%{&1 | props: props})

          cache =
            Map.put(state.component_cache, comp_id, %{props: props, node: rendered_node})

          {rendered_node, %{state | component_meta: meta, component_cache: cache}}

        :error ->
          fallback = if cached, do: cached.node, else: %Node{type: :view}
          {fallback, state}
      end
    else
      {cached.node, state}
    end
  end

  defp safe_render_component(pid, props) do
    {:ok, ComponentServer.render(pid, props)}
  catch
    :exit, _reason -> :error
  end

  defp unmount_removed_components(state, active_comp_ids) do
    removed =
      state.components
      |> Map.keys()
      |> Enum.reject(&MapSet.member?(active_comp_ids, &1))

    Enum.reduce(removed, state, fn comp_id, acc ->
      pid = Map.get(acc.components, comp_id)
      acc = terminate_component_pid(acc, comp_id, pid)

      %{
        acc
        | components: Map.delete(acc.components, comp_id),
          component_meta: Map.delete(acc.component_meta, comp_id),
          component_cache: Map.delete(acc.component_cache, comp_id),
          suppressed_dirty: Map.delete(acc.suppressed_dirty, comp_id)
      }
    end)
  end

  defp terminate_component_pid(state, comp_id, pid) do
    state =
      case Map.pop(state.component_monitors, comp_id) do
        {nil, _monitors} ->
          state

        {ref, monitors} ->
          Process.demonitor(ref, [:flush])
          %{state | component_monitors: monitors}
      end

    if is_pid(pid) do
      _ = DynamicSupervisor.terminate_child(state.component_sup, pid)
    end

    state
  end

  defp find_monitored_component(monitors, ref) do
    Enum.find_value(monitors, :error, fn
      {comp_id, ^ref} -> {:ok, comp_id}
      _ -> nil
    end)
  end

  ## Ownership Mapping

  defp build_node_owners(_nodes, nil, _shape_tree), do: %{}

  defp build_node_owners(nodes, root_id, shape_tree) do
    map_owners(nodes, root_id, shape_tree, nil, %{})
  end

  defp map_owners(nodes, node_id, shape, current_owner, acc) do
    {owner, child_shapes} =
      case shape do
        {:override, cid, sub_shapes} -> {cid, sub_shapes}
        {:inherit, sub_shapes} -> {current_owner, sub_shapes}
      end

    acc = if owner != nil, do: Map.put(acc, node_id, owner), else: acc
    children_ids = nodes |> Map.fetch!(node_id) |> Map.fetch!(:children_ids)

    cond do
      children_ids == [] ->
        acc

      length(child_shapes) == length(children_ids) ->
        Enum.zip(children_ids, child_shapes)
        |> Enum.reduce(acc, fn {child_id, child_shape}, inner_acc ->
          map_owners(nodes, child_id, child_shape, owner, inner_acc)
        end)

      true ->
        # Memoized subtree stub: propagate current owner across preserved children.
        Enum.reduce(children_ids, acc, fn child_id, inner_acc ->
          propagate_owner(nodes, child_id, owner, inner_acc)
        end)
    end
  end

  defp propagate_owner(_nodes, _node_id, nil, acc), do: acc

  defp propagate_owner(nodes, node_id, owner, acc) do
    acc = Map.put(acc, node_id, owner)
    children_ids = nodes |> Map.fetch!(node_id) |> Map.fetch!(:children_ids)

    Enum.reduce(children_ids, acc, fn child_id, inner_acc ->
      propagate_owner(nodes, child_id, owner, inner_acc)
    end)
  end

  defp normalize_props(props) when is_map(props), do: props
  defp normalize_props(props) when is_list(props), do: Map.new(props)
  defp normalize_props(nil), do: %{}
end
