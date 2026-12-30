defmodule Vitro.Driver.Android do
  @moduledoc """
  Android JNI / `ALooper` / Android Views driver implementing `Vitro.Driver`.

  Targets in-process JNI integration against `libvitro_android.so`
  (`c_src/android/android_driver.c`) on Android devices/emulators, and supports
  full headless/simulator execution on any BEAM host for protocol validation,
  text measurement, subscriber dispatch, lifecycle tracking, and gesture handling.
  """

  use GenServer

  @behaviour Vitro.Driver

  alias Vitro.Mobile.Gesture
  alias Vitro.Mobile.Lifecycle
  alias Vitro.Protocol
  alias Vitro.Protocol.Event
  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.MonospaceMeasurer

  @type mode :: :headless | :simulator | :native

  @type state :: %__MODULE__{
          mode: mode(),
          lifecycle: Lifecycle.t(),
          gesture: Gesture.t(),
          viewport: {float(), float()},
          nodes: %{optional(non_neg_integer()) => map()},
          batch_history: [non_neg_integer()],
          subscribers: %{optional(pid()) => reference()},
          measurer: module(),
          text_cache: GenServer.server() | nil
        }

  defstruct mode: :headless,
            lifecycle: %Lifecycle{},
            gesture: %Gesture{},
            viewport: {412.0, 915.0},
            nodes: %{},
            batch_history: [],
            subscribers: %{},
            measurer: MonospaceMeasurer,
            text_cache: nil

  ## Client API

  @doc """
  Starts a `Vitro.Driver.Android` GenServer.

  ## Options

    * `:name` - Optional GenServer registration name.
    * `:mode` - `:headless` (default), `:simulator`, or `:native`.
    * `:lifecycle` - Initial `%Vitro.Mobile.Lifecycle{}` or keyword options.
    * `:gesture` - Initial `%Vitro.Mobile.Gesture{}` or keyword options.
    * `:viewport` - `{width, height}` tuple (defaults to `{412.0, 915.0}`).
    * `:measurer` - Module implementing `Vitro.TextMetrics.Measurer`
      (defaults to `Vitro.TextMetrics.MonospaceMeasurer`).
    * `:text_cache` - Optional `Vitro.TextMetrics.Cache` server.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) when is_list(opts) do
    {gen_opts, init_opts} =
      case Keyword.pop(opts, :name) do
        {nil, rest} -> {[], rest}
        {name, rest} -> {[name: name], rest}
      end

    GenServer.start_link(__MODULE__, init_opts, gen_opts)
  end

  @impl Vitro.Driver
  @spec apply_batch(GenServer.server(), iodata()) :: :ok | {:error, term()}
  def apply_batch(driver, batch_iodata) do
    with {:ok, binary} <- to_binary(batch_iodata) do
      GenServer.call(driver, {:apply_batch, binary})
    end
  end

  @impl Vitro.Driver
  @spec measure_text(GenServer.server(), [Vitro.TextMetrics.Query.t()]) ::
          {:ok, [Vitro.TextMetrics.Result.t()]} | {:error, term()}
  def measure_text(driver, queries) when is_list(queries) do
    GenServer.call(driver, {:measure_text, queries})
  end

  @impl Vitro.Driver
  @spec subscribe(GenServer.server(), pid()) :: :ok
  def subscribe(driver, pid) when is_pid(pid) do
    GenServer.call(driver, {:subscribe, pid})
  end

  @doc """
  Unsubscribes `pid` from receiving `{:vitro_event, event}` messages.
  """
  @spec unsubscribe(GenServer.server(), pid()) :: :ok
  def unsubscribe(driver, pid) when is_pid(pid) do
    GenServer.call(driver, {:unsubscribe, pid})
  end

  @doc """
  Returns the driver's current `%Vitro.Mobile.Lifecycle{}` state.
  """
  @spec lifecycle(GenServer.server()) :: Lifecycle.t()
  def lifecycle(driver) do
    GenServer.call(driver, :lifecycle)
  end

  @doc """
  Applies a lifecycle transition (`:active | :inactive | :background | :suspended | :memory_warning`).
  """
  @spec transition(GenServer.server(), Lifecycle.lifecycle_event()) :: Lifecycle.t()
  def transition(driver, event) do
    GenServer.call(driver, {:transition, event})
  end

  @doc """
  Updates the device orientation (`:portrait` or `:landscape`).
  """
  @spec set_orientation(GenServer.server(), Lifecycle.orientation()) :: Lifecycle.t()
  def set_orientation(driver, orientation) do
    GenServer.call(driver, {:set_orientation, orientation})
  end

  @doc """
  Updates the Android window insets `{top, right, bottom, left}`.
  """
  @spec set_safe_area(GenServer.server(), {number(), number(), number(), number()}) ::
          Lifecycle.t()
  def set_safe_area(driver, safe_area) do
    GenServer.call(driver, {:set_safe_area, safe_area})
  end

  @doc """
  Updates the IME software keyboard height in dp.
  """
  @spec set_keyboard_height(GenServer.server(), number()) :: Lifecycle.t()
  def set_keyboard_height(driver, height) do
    GenServer.call(driver, {:set_keyboard_height, height})
  end

  @doc """
  Returns the current usable `{width, height}` viewport after safe-area and
  IME keyboard-height subtraction.
  """
  @spec usable_viewport(GenServer.server()) :: {float(), float()}
  def usable_viewport(driver) do
    GenServer.call(driver, :usable_viewport)
  end

  @doc """
  Routes a touch event through the driver's `Vitro.Mobile.Gesture` recognizer.
  """
  @spec handle_touch(GenServer.server(), Gesture.touch_event()) ::
          [Gesture.recognized_gesture()]
  def handle_touch(driver, touch_event) do
    GenServer.call(driver, {:handle_touch, touch_event})
  end

  @doc """
  Simulates an incoming Android View event and broadcasts `{:vitro_event, event}`
  to subscribed processes.
  """
  @spec simulate_event(GenServer.server(), Event.t() | binary()) :: :ok | {:error, term()}
  def simulate_event(driver, %Event{} = event) do
    GenServer.call(driver, {:simulate_event, event})
  end

  def simulate_event(driver, binary) when is_binary(binary) do
    case Event.decode(binary) do
      {:ok, %Event{} = event} -> GenServer.call(driver, {:simulate_event, event})
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Returns a snapshot of the driver's retained headless tree, commit history,
  and lifecycle state.
  """
  @spec snapshot(GenServer.server()) :: map()
  def snapshot(driver) do
    GenServer.call(driver, :snapshot)
  end

  @doc """
  Returns driver metadata (`platform: :android`, `abi_version: 1`, `native_lib`).
  """
  @spec info(GenServer.server()) :: map()
  def info(driver) do
    GenServer.call(driver, :info)
  end

  ## Server Callbacks

  @impl GenServer
  def init(opts) do
    mode = Keyword.get(opts, :mode, :headless)

    lifecycle =
      case Keyword.get(opts, :lifecycle) do
        %Lifecycle{} = lc -> lc
        nil -> Lifecycle.new()
        lc_opts -> Lifecycle.new(lc_opts)
      end

    gesture =
      case Keyword.get(opts, :gesture) do
        %Gesture{} = g -> g
        nil -> Gesture.new()
        g_opts -> Gesture.new(g_opts)
      end

    {vw, vh} = Keyword.get(opts, :viewport, {412.0, 915.0})

    {:ok,
     %__MODULE__{
       mode: mode,
       lifecycle: lifecycle,
       gesture: gesture,
       viewport: {vw * 1.0, vh * 1.0},
       measurer: Keyword.get(opts, :measurer, MonospaceMeasurer),
       text_cache: Keyword.get(opts, :text_cache, nil)
     }}
  end

  @impl GenServer
  def handle_call({:apply_batch, _binary}, _from, %{mode: :native} = state) do
    {:reply, {:error, :native_driver_not_loaded}, state}
  end

  def handle_call({:apply_batch, binary}, _from, state) do
    with {:ok, ops} <- Protocol.decode_batch(binary),
         {:ok, new_nodes, commits_rev} <- apply_ops(ops, state.nodes) do
      new_history =
        case commits_rev do
          [] -> state.batch_history
          _ -> state.batch_history ++ Enum.reverse(commits_rev)
        end

      {:reply, :ok, %{state | nodes: new_nodes, batch_history: new_history}}
    else
      {:error, _reason} = error ->
        {:reply, error, state}
    end
  end

  def handle_call({:measure_text, queries}, _from, state) do
    results =
      case state.text_cache do
        nil -> state.measurer.measure_batch(queries)
        cache -> Cache.measure_batch(cache, queries)
      end

    {:reply, {:ok, results}, state}
  end

  def handle_call({:subscribe, pid}, _from, state) do
    if Map.has_key?(state.subscribers, pid) do
      {:reply, :ok, state}
    else
      ref = Process.monitor(pid)
      {:reply, :ok, %{state | subscribers: Map.put(state.subscribers, pid, ref)}}
    end
  end

  def handle_call({:unsubscribe, pid}, _from, state) do
    case Map.pop(state.subscribers, pid) do
      {nil, _subscribers} ->
        {:reply, :ok, state}

      {ref, subscribers} ->
        Process.demonitor(ref, [:flush])
        {:reply, :ok, %{state | subscribers: subscribers}}
    end
  end

  def handle_call(:lifecycle, _from, state) do
    {:reply, state.lifecycle, state}
  end

  def handle_call({:transition, event}, _from, state) do
    next_lc = Lifecycle.transition(state.lifecycle, event)
    {:reply, next_lc, %{state | lifecycle: next_lc}}
  end

  def handle_call({:set_orientation, orientation}, _from, state) do
    next_lc = Lifecycle.set_orientation(state.lifecycle, orientation)
    {:reply, next_lc, %{state | lifecycle: next_lc}}
  end

  def handle_call({:set_safe_area, safe_area}, _from, state) do
    next_lc = Lifecycle.set_safe_area(state.lifecycle, safe_area)
    {:reply, next_lc, %{state | lifecycle: next_lc}}
  end

  def handle_call({:set_keyboard_height, height}, _from, state) do
    next_lc = Lifecycle.set_keyboard_height(state.lifecycle, height)
    {:reply, next_lc, %{state | lifecycle: next_lc}}
  end

  def handle_call(:usable_viewport, _from, state) do
    {:reply, Lifecycle.usable_viewport(state.lifecycle, state.viewport), state}
  end

  def handle_call({:handle_touch, touch_event}, _from, state) do
    {next_gesture, recognized} = Gesture.handle_touch(state.gesture, touch_event)
    {:reply, recognized, %{state | gesture: next_gesture}}
  end

  def handle_call({:simulate_event, event}, _from, state) do
    broadcast(state.subscribers, {:vitro_event, event})
    {:reply, :ok, state}
  end

  def handle_call(:snapshot, _from, state) do
    {:reply,
     %{
       platform: :android,
       mode: state.mode,
       nodes: state.nodes,
       batch_history: state.batch_history,
       lifecycle: state.lifecycle
     }, state}
  end

  def handle_call(:info, _from, state) do
    {:reply,
     %{
       platform: :android,
       backend: :android_views,
       abi_version: 1,
       native_lib: "libvitro_android.so",
       mode: state.mode
     }, state}
  end

  @impl GenServer
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    case Map.get(state.subscribers, pid) do
      ^ref -> {:noreply, %{state | subscribers: Map.delete(state.subscribers, pid)}}
      _other -> {:noreply, state}
    end
  end

  def handle_info(_msg, state), do: {:noreply, state}

  ## Private Helpers

  defp broadcast(subscribers, msg) do
    Enum.each(subscribers, fn {pid, _ref} -> send(pid, msg) end)
  end

  defp to_binary(binary) when is_binary(binary), do: {:ok, binary}

  defp to_binary(iodata) when is_list(iodata) do
    {:ok, IO.iodata_to_binary(iodata)}
  rescue
    ArgumentError -> {:error, :invalid_iodata}
  end

  defp to_binary(_other), do: {:error, :invalid_iodata}

  defp apply_ops(ops, nodes), do: apply_ops_loop(ops, nodes, [])

  defp apply_ops_loop([], nodes, commits_rev), do: {:ok, nodes, commits_rev}

  defp apply_ops_loop([op | rest], nodes, commits_rev) do
    case apply_op(op, nodes, commits_rev) do
      {:ok, next_nodes, next_commits_rev} ->
        apply_ops_loop(rest, next_nodes, next_commits_rev)

      {:error, _reason} = error ->
        error
    end
  end

  defp apply_op({:create_node, id, primitive}, nodes, commits_rev) do
    if Map.has_key?(nodes, id) do
      {:error, {:duplicate_node, id}}
    else
      node = %{
        id: id,
        primitive: primitive,
        props: %{},
        frame: {0.0, 0.0, 0.0, 0.0},
        parent: nil,
        children: []
      }

      {:ok, Map.put(nodes, id, node), commits_rev}
    end
  end

  defp apply_op({:update_props, id, props}, nodes, commits_rev) do
    case Map.fetch(nodes, id) do
      {:ok, node} ->
        merged = Map.merge(node.props, Map.new(props))
        {:ok, Map.put(nodes, id, %{node | props: merged}), commits_rev}

      :error ->
        {:error, {:unknown_node, id}}
    end
  end

  defp apply_op({:set_frame, id, x, y, w, h}, nodes, commits_rev) do
    case Map.fetch(nodes, id) do
      {:ok, node} ->
        {:ok, Map.put(nodes, id, %{node | frame: {x * 1.0, y * 1.0, w * 1.0, h * 1.0}}),
         commits_rev}

      :error ->
        {:error, {:unknown_node, id}}
    end
  end

  defp apply_op({:insert_child, parent_id, child_id, index}, nodes, commits_rev) do
    with {:ok, parent} <- fetch_node(nodes, parent_id),
         {:ok, child} <- fetch_node(nodes, child_id) do
      new_children = List.insert_at(List.delete(parent.children, child_id), index, child_id)

      nodes =
        nodes
        |> Map.put(parent_id, %{parent | children: new_children})
        |> Map.put(child_id, %{child | parent: parent_id})

      {:ok, nodes, commits_rev}
    end
  end

  defp apply_op({:remove_node, parent_id, child_id}, nodes, commits_rev) do
    with {:ok, parent} <- fetch_node(nodes, parent_id),
         {:ok, child} <- fetch_node(nodes, child_id) do
      nodes =
        nodes
        |> Map.put(parent_id, %{parent | children: List.delete(parent.children, child_id)})
        |> Map.put(child_id, %{child | parent: nil})

      {:ok, nodes, commits_rev}
    end
  end

  defp apply_op({:destroy_node, id}, nodes, commits_rev) do
    case Map.fetch(nodes, id) do
      {:ok, _node} -> {:ok, destroy_subtree(nodes, id), commits_rev}
      :error -> {:error, {:unknown_node, id}}
    end
  end

  defp apply_op({:commit_batch, batch_id}, nodes, commits_rev) do
    {:ok, nodes, [batch_id | commits_rev]}
  end

  defp fetch_node(nodes, id) do
    case Map.fetch(nodes, id) do
      {:ok, _node} = ok -> ok
      :error -> {:error, {:unknown_node, id}}
    end
  end

  defp destroy_subtree(nodes, id) do
    case Map.pop(nodes, id) do
      {nil, nodes} ->
        nodes

      {node, nodes} ->
        nodes =
          case node.parent && Map.fetch(nodes, node.parent) do
            {:ok, parent} ->
              Map.put(nodes, node.parent, %{parent | children: List.delete(parent.children, id)})

            _ ->
              nodes
          end

        Enum.reduce(node.children, nodes, &destroy_subtree(&2, &1))
    end
  end
end
