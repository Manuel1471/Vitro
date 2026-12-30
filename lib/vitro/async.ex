defmodule Vitro.Async do
  @moduledoc """
  Race-free supervised asynchronous task runner for Vitro apps and components.

  Tracks monotonic generation tokens per key so superseded or cancelled tasks
  never deliver stale `{:vitro_async, key, token, outcome}` messages, and
  isolates task failures under an internal `Task.Supervisor`.
  """

  use GenServer

  defstruct [:task_sup, next_token: 1, active: %{}, tasks_by_ref: %{}]

  @doc """
  Starts a `Vitro.Async` GenServer wrapping an internal `Task.Supervisor`.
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
  Runs `fun` asynchronously in a supervised task for `key`, returning
  `{:ok, token}` where `token` is a strictly monotonic integer.

  When `fun.()` finishes, `{:vitro_async, key, token, {:ok, result}}` or
  `{:vitro_async, key, token, {:error, reason}}` is sent to `target_pid` only
  if `token` is still the latest active token for `key`.
  """
  @spec run(GenServer.server(), term(), pid(), (-> term())) :: {:ok, pos_integer()}
  def run(async, key, target_pid, fun)
      when is_pid(target_pid) and is_function(fun, 0) do
    GenServer.call(async, {:run, key, target_pid, fun})
  end

  @doc """
  Invalidates any active token for `key` and terminates its running task.
  """
  @spec cancel(GenServer.server(), term()) :: :ok
  def cancel(async, key) do
    GenServer.call(async, {:cancel, key})
  end

  ## GenServer Callbacks

  @impl GenServer
  def init(_opts) do
    {:ok, task_sup} = Task.Supervisor.start_link()
    {:ok, %__MODULE__{task_sup: task_sup}}
  end

  @impl GenServer
  def handle_call({:run, key, target_pid, fun}, _from, state) do
    token = state.next_token
    tracker = self()

    {:ok, task_pid} =
      Task.Supervisor.start_child(state.task_sup, fn ->
        outcome = execute_safely(fun)
        send(tracker, {:task_done, key, token, outcome})
      end)

    ref = Process.monitor(task_pid)

    entry = %{
      token: token,
      target_pid: target_pid,
      task_pid: task_pid,
      monitor_ref: ref
    }

    next_state = %{
      state
      | next_token: token + 1,
        active: Map.put(state.active, key, entry),
        tasks_by_ref: Map.put(state.tasks_by_ref, ref, {key, token})
    }

    {:reply, {:ok, token}, next_state}
  end

  def handle_call({:cancel, key}, _from, state) do
    case Map.pop(state.active, key) do
      {nil, _active} ->
        {:reply, :ok, state}

      {%{task_pid: task_pid, monitor_ref: ref}, active} ->
        Process.demonitor(ref, [:flush])
        _ = Task.Supervisor.terminate_child(state.task_sup, task_pid)

        next_state = %{
          state
          | active: active,
            tasks_by_ref: Map.delete(state.tasks_by_ref, ref)
        }

        {:reply, :ok, next_state}
    end
  end

  @impl GenServer
  def handle_info({:task_done, key, token, outcome}, state) do
    case Map.get(state.active, key) do
      %{token: ^token, target_pid: target_pid, monitor_ref: ref} ->
        Process.demonitor(ref, [:flush])
        send(target_pid, {:vitro_async, key, token, outcome})

        next_state = %{
          state
          | active: Map.delete(state.active, key),
            tasks_by_ref: Map.delete(state.tasks_by_ref, ref)
        }

        {:noreply, next_state}

      _stale_or_cancelled ->
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    case Map.pop(state.tasks_by_ref, ref) do
      {nil, _tasks_by_ref} ->
        {:noreply, state}

      {{key, token}, tasks_by_ref} ->
        next_state = %{state | tasks_by_ref: tasks_by_ref}

        case Map.get(next_state.active, key) do
          %{token: ^token, target_pid: target_pid} ->
            if reason != :normal do
              send(target_pid, {:vitro_async, key, token, {:error, reason}})
            end

            {:noreply, %{next_state | active: Map.delete(next_state.active, key)}}

          _stale_or_cancelled ->
            {:noreply, next_state}
        end
    end
  end

  # --- Private Helpers ---

  defp execute_safely(fun) do
    {:ok, fun.()}
  rescue
    exception -> {:error, exception}
  catch
    kind, reason -> {:error, {kind, reason}}
  end
end
