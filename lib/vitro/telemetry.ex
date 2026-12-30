defmodule Vitro.Telemetry do
  @moduledoc """
  Zero-dependency, ETS-backed telemetry dispatcher for Vitro.

  Handlers are stored in a public `:ets` table (`:vitro_telemetry_handlers`)
  configured with `read_concurrency: true` and owned by a lightweight unlinked
  `GenServer` so the table persists across short-lived caller processes.

  When no handlers are attached (or the table has not been created yet),
  `execute/3` and `has_handlers?/1` short-circuit in O(1) with zero allocations.
  Handler invocations are isolated so a raising, throwing, or exiting handler
  is detached automatically and never crashes `Vitro.Runtime` or other callers.
  """

  use GenServer

  require Logger

  @table :vitro_telemetry_handlers
  @owner Vitro.Telemetry.Owner

  @typedoc "Telemetry event name represented as a non-empty list of atoms."
  @type event_name :: [atom(), ...]

  @typedoc "Event measurements map."
  @type measurements :: map()

  @typedoc "Event metadata map."
  @type metadata :: map()

  @typedoc "Unique handler identifier."
  @type handler_id :: term()

  @typedoc "Handler callback receiving `(event_name, measurements, metadata, config)`."
  @type handler_fun :: (event_name(), measurements(), metadata(), term() -> any())

  @typedoc "Handler entry returned by `list_handlers/1`."
  @type handler_info :: %{
          id: handler_id(),
          event_name: event_name(),
          function: handler_fun(),
          config: term()
        }

  ## Public API

  @doc """
  Ensures the `:vitro_telemetry_handlers` ETS table exists and returns its table
  identifier.
  """
  @spec ensure_table() :: :ets.table()
  def ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        pid = ensure_owner()

        case :ets.whereis(@table) do
          :undefined -> GenServer.call(pid, :ensure_table)
          tid -> tid
        end

      tid ->
        tid
    end
  end

  @doc """
  Returns `true` if at least one handler is currently attached to `event_name`.

  Performs an O(1) ETS lookup and never creates the ETS table as a side effect.
  """
  @spec has_handlers?(event_name()) :: boolean()
  def has_handlers?(event_name) when is_list(event_name) do
    case :ets.whereis(@table) do
      :undefined -> false
      tid -> :ets.member(tid, event_name)
    end
  end

  @doc """
  Attaches `fun` under `handler_id` for a single `event_name` or a list of
  `event_names`.

  Returns `{:error, :already_exists}` if `handler_id` is already attached.
  """
  @spec attach(handler_id(), event_name() | [event_name()], handler_fun(), term()) ::
          :ok | {:error, :already_exists}
  def attach(handler_id, event_name_or_names, fun, config \\ nil) when is_function(fun, 4) do
    event_names = normalize_event_names!(event_name_or_names)
    owner = ensure_owner()
    GenServer.call(owner, {:attach, handler_id, event_names, fun, config})
  end

  @doc """
  Detaches the handler identified by `handler_id` from all events.

  Returns `{:error, :not_found}` if no handler with `handler_id` is registered.
  """
  @spec detach(handler_id()) :: :ok | {:error, :not_found}
  def detach(handler_id) do
    case :ets.whereis(@table) do
      :undefined ->
        {:error, :not_found}

      _tid ->
        case Process.whereis(@owner) do
          pid when is_pid(pid) -> GenServer.call(pid, {:detach, handler_id})
          nil -> {:error, :not_found}
        end
    end
  end

  @doc """
  Dispatches `event_name` with `measurements` and `metadata` to all attached
  handlers.

  Short-circuits immediately in O(1) when the table does not exist or no
  handlers are attached to `event_name`. Any handler that raises, throws, or
  exits is detached cleanly without affecting the caller or remaining handlers.
  """
  @spec execute(event_name(), measurements(), metadata()) :: :ok
  def execute(event_name, measurements, metadata \\ %{})
      when is_list(event_name) and is_map(measurements) and is_map(metadata) do
    case :ets.whereis(@table) do
      :undefined ->
        :ok

      tid ->
        case :ets.lookup(tid, event_name) do
          [] ->
            :ok

          handlers ->
            Enum.each(handlers, fn {^event_name, handler_id, fun, config} ->
              invoke_handler(handler_id, fun, event_name, measurements, metadata, config)
            end)

            :ok
        end
    end
  end

  @doc """
  Lists all attached handlers matching `event_name` (or prefix, including `[]`
  for all handlers).
  """
  @spec list_handlers([atom()]) :: [handler_info()]
  def list_handlers(event_name) when is_list(event_name) do
    validate_event_prefix!(event_name)

    case :ets.whereis(@table) do
      :undefined ->
        []

      tid ->
        tid
        |> :ets.tab2list()
        |> Enum.filter(fn {ev, _id, _fun, _config} ->
          List.starts_with?(ev, event_name)
        end)
        |> Enum.map(fn {ev, id, fun, config} ->
          %{id: id, event_name: ev, function: fun, config: config}
        end)
    end
  end

  ## GenServer Table Owner Callbacks

  @impl GenServer
  def init(:owner) do
    tid =
      case :ets.whereis(@table) do
        :undefined ->
          :ets.new(@table, [:named_table, :public, :bag, read_concurrency: true])

        existing ->
          existing
      end

    {:ok, %{table: tid}}
  end

  @impl GenServer
  def handle_call(:ensure_table, _from, %{table: tid} = state) do
    {:reply, tid, state}
  end

  def handle_call({:attach, handler_id, event_names, fun, config}, _from, %{table: tid} = state) do
    reply =
      case :ets.match_object(tid, {:_, handler_id, :_, :_}) do
        [] ->
          entries = Enum.map(event_names, &{&1, handler_id, fun, config})
          :ets.insert(tid, entries)
          :ok

        _existing ->
          {:error, :already_exists}
      end

    {:reply, reply, state}
  end

  def handle_call({:detach, handler_id}, _from, %{table: tid} = state) do
    reply =
      case :ets.match_object(tid, {:_, handler_id, :_, :_}) do
        [] ->
          {:error, :not_found}

        _matches ->
          :ets.match_delete(tid, {:_, handler_id, :_, :_})
          :ok
      end

    {:reply, reply, state}
  end

  ## Private Helpers

  defp ensure_owner do
    case Process.whereis(@owner) do
      pid when is_pid(pid) ->
        pid

      nil ->
        case GenServer.start(__MODULE__, :owner, name: @owner) do
          {:ok, pid} -> pid
          {:error, {:already_started, pid}} -> pid
        end
    end
  end

  defp invoke_handler(handler_id, fun, event_name, measurements, metadata, config) do
    fun.(event_name, measurements, metadata, config)
  catch
    kind, reason ->
      Logger.warning(
        "Vitro.Telemetry handler #{inspect(handler_id)} failed for #{inspect(event_name)} " <>
          "(#{inspect(kind)}: #{inspect(reason)}) and was detached"
      )

      _ = detach(handler_id)
      :ok
  end

  defp normalize_event_names!([first | _] = event_name) when is_atom(first) do
    validate_event_name!(event_name)
    [event_name]
  end

  defp normalize_event_names!([first | _] = event_names) when is_list(first) do
    Enum.each(event_names, &validate_event_name!/1)
    Enum.uniq(event_names)
  end

  defp normalize_event_names!(other) do
    raise ArgumentError,
          "expected a non-empty event name or list of event names, got: #{inspect(other)}"
  end

  defp validate_event_name!(event_name) when is_list(event_name) and event_name != [] do
    if Enum.all?(event_name, &is_atom/1) do
      :ok
    else
      raise ArgumentError,
            "expected event name to be a list of atoms, got: #{inspect(event_name)}"
    end
  end

  defp validate_event_name!(other) do
    raise ArgumentError,
          "expected event name to be a non-empty list of atoms, got: #{inspect(other)}"
  end

  defp validate_event_prefix!(prefix) when is_list(prefix) do
    if Enum.all?(prefix, &is_atom/1) do
      :ok
    else
      raise ArgumentError,
            "expected event prefix to be a list of atoms, got: #{inspect(prefix)}"
    end
  end
end
