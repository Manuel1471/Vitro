defmodule Vitro.HotReload do
  @moduledoc """
  Zero-dependency pure-Elixir live code reloader for Vitro development.

  Polls configured `.ex` files or directories for modifications, recompiles
  changed files with module redefinition warnings temporarily suppressed,
  notifies `Vitro.Runtime` with `{:vitro_hot_reload, reloaded_modules}` so the
  UI re-renders immediately while preserving application and component state,
  and invokes an optional `:on_reload` callback.
  """

  use GenServer

  require Logger

  @default_poll_interval_ms 250

  @type snapshot :: {integer(), non_neg_integer(), binary() | nil}

  @type state :: %__MODULE__{
          paths: [String.t()],
          runtime: GenServer.server() | nil,
          on_reload: ([module()] -> any()) | nil,
          poll_interval_ms: pos_integer(),
          snapshots: %{optional(String.t()) => snapshot()},
          timer_ref: reference() | nil
        }

  defstruct paths: [],
            runtime: nil,
            on_reload: nil,
            poll_interval_ms: @default_poll_interval_ms,
            snapshots: %{},
            timer_ref: nil

  ## Client API

  @doc """
  Starts a `Vitro.HotReload` GenServer.

  ## Options

    * `:paths` - List of `.ex` file or directory paths to watch (required).
    * `:runtime` - PID or registered name of `Vitro.Runtime` to notify on reload.
    * `:on_reload` - Optional 1-arity callback receiving `[module()]`.
    * `:poll_interval_ms` - Polling interval in milliseconds (default `250`).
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
  Synchronously checks watched paths for modified `.ex` files and compiles any
  changes immediately.
  """
  @spec check_now(GenServer.server()) :: :ok
  def check_now(server) do
    GenServer.call(server, :check_now)
  end

  ## Server Callbacks

  @impl GenServer
  def init(opts) do
    paths = opts |> Keyword.fetch!(:paths) |> Enum.map(&Path.expand/1)
    runtime = Keyword.get(opts, :runtime)
    on_reload = Keyword.get(opts, :on_reload)
    poll_interval_ms = Keyword.get(opts, :poll_interval_ms, @default_poll_interval_ms)

    snapshots = snapshot_paths(paths)

    state = %__MODULE__{
      paths: paths,
      runtime: runtime,
      on_reload: on_reload,
      poll_interval_ms: poll_interval_ms,
      snapshots: snapshots
    }

    {:ok, schedule_poll(state)}
  end

  @impl GenServer
  def handle_call(:check_now, _from, state) do
    {_reloaded, next_state} = run_check(state)
    {:reply, :ok, next_state}
  end

  @impl GenServer
  def handle_info(:poll, state) do
    {_reloaded, next_state} = run_check(%{state | timer_ref: nil})
    {:noreply, schedule_poll(next_state)}
  end

  def handle_info(_msg, state) do
    {:noreply, state}
  end

  @impl GenServer
  def terminate(_reason, %{timer_ref: ref}) when is_reference(ref) do
    Process.cancel_timer(ref)
    :ok
  end

  def terminate(_reason, _state), do: :ok

  ## Private Helpers

  defp schedule_poll(%{poll_interval_ms: ms} = state) when is_integer(ms) and ms > 0 do
    timer_ref = Process.send_after(self(), :poll, ms)
    %{state | timer_ref: timer_ref}
  end

  defp schedule_poll(state), do: state

  defp run_check(state) do
    files = expand_watch_files(state.paths)
    now_sec = System.os_time(:second)

    {changed_rev, next_snapshots} =
      Enum.reduce(files, {[], %{}}, fn path, {changed_acc, snap_acc} ->
        case stat_file(path, Map.get(state.snapshots, path), now_sec) do
          {:changed, snap} ->
            {[path | changed_acc], Map.put(snap_acc, path, snap)}

          {:unchanged, snap} ->
            {changed_acc, Map.put(snap_acc, path, snap)}

          :missing ->
            {changed_acc, snap_acc}
        end
      end)

    reloaded =
      case Enum.reverse(changed_rev) do
        [] ->
          []

        changed_files ->
          mods = compile_files(changed_files)
          notify_listeners(mods, state)
          mods
      end

    {reloaded, %{state | snapshots: next_snapshots}}
  end

  defp snapshot_paths(paths) do
    paths
    |> expand_watch_files()
    |> Enum.reduce(%{}, fn path, acc ->
      case read_snapshot(path) do
        {:ok, snap} -> Map.put(acc, path, snap)
        :error -> acc
      end
    end)
  end

  defp expand_watch_files(paths) do
    paths
    |> Enum.flat_map(fn path ->
      cond do
        File.regular?(path) and String.ends_with?(path, ".ex") ->
          [path]

        File.dir?(path) ->
          path
          |> Path.join("**/*.ex")
          |> Path.wildcard()

        true ->
          []
      end
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp read_snapshot(path) do
    with {:ok, %File.Stat{mtime: mtime, size: size}} <- File.stat(path, time: :posix),
         {:ok, content} <- File.read(path) do
      {:ok, {mtime, size, :erlang.md5(content)}}
    else
      _ -> :error
    end
  end

  defp stat_file(path, nil, _now_sec) do
    case read_snapshot(path) do
      {:ok, snap} -> {:changed, snap}
      :error -> :missing
    end
  end

  defp stat_file(path, {prev_mtime, prev_size, prev_hash} = prev_snap, now_sec) do
    case File.stat(path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime, size: size}} ->
        cond do
          mtime != prev_mtime or size != prev_size ->
            case File.read(path) do
              {:ok, content} -> {:changed, {mtime, size, :erlang.md5(content)}}
              {:error, _} -> :missing
            end

          abs(now_sec - mtime) <= 2 ->
            # Also hash recently touched files to catch same-second edits of equal byte length.
            case File.read(path) do
              {:ok, content} ->
                hash = :erlang.md5(content)

                if hash != prev_hash,
                  do: {:changed, {mtime, size, hash}},
                  else: {:unchanged, prev_snap}

              {:error, _} ->
                :missing
            end

          true ->
            {:unchanged, prev_snap}
        end

      {:error, _} ->
        :missing
    end
  end

  defp compile_files(changed_files) do
    prev_ignore = Code.get_compiler_option(:ignore_module_conflict)
    Code.put_compiler_option(:ignore_module_conflict, true)

    try do
      changed_files
      |> Enum.flat_map(fn path ->
        try do
          path
          |> Code.compile_file()
          |> Enum.map(fn {mod, _bytecode} -> mod end)
        rescue
          err ->
            Logger.warning("Vitro.HotReload compile error in #{path}: #{Exception.message(err)}")
            []
        end
      end)
      |> Enum.uniq()
    after
      Code.put_compiler_option(:ignore_module_conflict, prev_ignore)
    end
  end

  defp notify_listeners([], _state), do: :ok

  defp notify_listeners(reloaded_modules, state) do
    if state.runtime != nil do
      case GenServer.whereis(state.runtime) do
        pid when is_pid(pid) -> send(pid, {:vitro_hot_reload, reloaded_modules})
        nil -> :ok
      end
    end

    if is_function(state.on_reload, 1) do
      state.on_reload.(reloaded_modules)
    end

    :ok
  end
end
