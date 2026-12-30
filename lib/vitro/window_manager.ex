defmodule Vitro.WindowManager do
  @moduledoc """
  Multi-window OTP supervisor and registry hosting independent `Vitro.Runtime`
  window processes under a dedicated `DynamicSupervisor`.

  Tracks opened windows by `window_id`, monitors each runtime process for
  automatic `:DOWN` cleanup, and supports broadcasting messages to all active
  windows.
  """

  use GenServer

  defstruct [
    :window_sup,
    windows: %{},
    monitors: %{},
    order: []
  ]

  ## Client API

  @doc """
  Starts a `Vitro.WindowManager` GenServer and its internal `DynamicSupervisor`.

  Accepts `:name` for optional GenServer registration.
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

  @doc """
  Opens and supervises a new `Vitro.Runtime` window identified by `window_id`.
  """
  @spec open_window(GenServer.server(), term(), keyword()) :: {:ok, pid()} | {:error, term()}
  def open_window(wm, window_id, runtime_opts) when is_list(runtime_opts) do
    GenServer.call(wm, {:open_window, window_id, runtime_opts})
  end

  @doc """
  Closes and terminates the window identified by `window_id`.
  """
  @spec close_window(GenServer.server(), term()) :: :ok | {:error, :not_found}
  def close_window(wm, window_id) do
    GenServer.call(wm, {:close_window, window_id})
  end

  @doc """
  Looks up the active runtime `pid` for `window_id`.
  """
  @spec get_window(GenServer.server(), term()) :: {:ok, pid()} | :error
  def get_window(wm, window_id) do
    GenServer.call(wm, {:get_window, window_id})
  end

  @doc """
  Returns the list of currently active window IDs in open order.
  """
  @spec list_windows(GenServer.server()) :: [term()]
  def list_windows(wm) do
    GenServer.call(wm, :list_windows)
  end

  @doc """
  Broadcasts `msg` asynchronously to every active window runtime process.
  """
  @spec broadcast(GenServer.server(), term()) :: :ok
  def broadcast(wm, msg) do
    GenServer.call(wm, {:broadcast, msg})
  end

  ## Server Callbacks

  @impl GenServer
  def init(opts) do
    {:ok, window_sup} =
      DynamicSupervisor.start_link(
        strategy: :one_for_one,
        max_restarts: Keyword.get(opts, :max_restarts, 100),
        max_seconds: Keyword.get(opts, :max_seconds, 5)
      )

    {:ok, %__MODULE__{window_sup: window_sup}}
  end

  @impl GenServer
  def handle_call({:open_window, window_id, runtime_opts}, _from, state) do
    case Map.get(state.windows, window_id) do
      {existing_pid, _ref} when is_pid(existing_pid) ->
        if Process.alive?(existing_pid) do
          {:reply, {:error, :already_open}, state}
        else
          state = drop_window(state, window_id)
          start_and_register_window(state, window_id, runtime_opts)
        end

      nil ->
        start_and_register_window(state, window_id, runtime_opts)
    end
  end

  def handle_call({:close_window, window_id}, _from, state) do
    case Map.get(state.windows, window_id) do
      {pid, ref} ->
        Process.demonitor(ref, [:flush])
        _ = DynamicSupervisor.terminate_child(state.window_sup, pid)
        {:reply, :ok, drop_window(state, window_id)}

      nil ->
        {:reply, {:error, :not_found}, state}
    end
  end

  def handle_call({:get_window, window_id}, _from, state) do
    case Map.get(state.windows, window_id) do
      {pid, _ref} ->
        if Process.alive?(pid) do
          {:reply, {:ok, pid}, state}
        else
          {:reply, :error, drop_window(state, window_id)}
        end

      nil ->
        {:reply, :error, state}
    end
  end

  def handle_call(:list_windows, _from, state) do
    {alive_ids, next_state} =
      Enum.reduce(state.order, {[], state}, fn window_id, {acc, st} ->
        case Map.get(st.windows, window_id) do
          {pid, _ref} ->
            if Process.alive?(pid) do
              {[window_id | acc], st}
            else
              {acc, drop_window(st, window_id)}
            end

          nil ->
            {acc, st}
        end
      end)

    {:reply, Enum.reverse(alive_ids), next_state}
  end

  def handle_call({:broadcast, msg}, _from, state) do
    next_state =
      Enum.reduce(state.order, state, fn window_id, st ->
        case Map.get(st.windows, window_id) do
          {pid, _ref} ->
            if Process.alive?(pid) do
              send(pid, msg)
              st
            else
              drop_window(st, window_id)
            end

          nil ->
            st
        end
      end)

    {:reply, :ok, next_state}
  end

  @impl GenServer
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.pop(state.monitors, ref) do
      {nil, _monitors} ->
        {:noreply, state}

      {window_id, monitors} ->
        state = %{state | monitors: monitors}
        {:noreply, drop_window(state, window_id)}
    end
  end

  def handle_info(_msg, state), do: {:noreply, state}

  ## Private Helpers

  defp start_and_register_window(state, window_id, runtime_opts) do
    child_spec = %{
      id: {Vitro.Runtime, window_id},
      start: {Vitro.Runtime, :start_link, [runtime_opts]},
      restart: :temporary
    }

    case DynamicSupervisor.start_child(state.window_sup, child_spec) do
      {:ok, pid} ->
        ref = Process.monitor(pid)

        next_state = %{
          state
          | windows: Map.put(state.windows, window_id, {pid, ref}),
            monitors: Map.put(state.monitors, ref, window_id),
            order: state.order ++ [window_id]
        }

        {:reply, {:ok, pid}, next_state}

      {:error, _reason} = err ->
        {:reply, err, state}
    end
  end

  defp drop_window(state, window_id) do
    {entry, windows} = Map.pop(state.windows, window_id)

    monitors =
      case entry do
        {_pid, ref} ->
          Process.demonitor(ref, [:flush])
          Map.delete(state.monitors, ref)

        nil ->
          state.monitors
      end

    %{
      state
      | windows: windows,
        monitors: monitors,
        order: List.delete(state.order, window_id)
    }
  end
end
