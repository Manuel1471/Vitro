defmodule Vitro.Store do
  @moduledoc """
  Offline-first reactive key-value store backed by ETS and optional DETS.

  Provides fast concurrent ETS reads, serialized writes with optional DETS
  disk persistence across restarts, and optional change notifications via
  `Vitro.PubSub`.
  """

  use GenServer

  alias Vitro.PubSub

  defstruct [:ets, :dets, :path, :pubsub, :pubsub_topic]

  @doc """
  Starts a `Vitro.Store` GenServer.

  ## Options

    * `:name` - Optional GenServer registration name. When an atom, the backing
      ETS table is also registered under this name for direct concurrent reads.
    * `:path` - Optional DETS file path. When provided, existing entries are
      automatically reloaded into ETS on startup and mutations persist to DETS.
    * `:pubsub` - Optional `Vitro.PubSub` server name to broadcast
      `{:store_changed, key, value}` on `put/3` and `delete/2`.
    * `:pubsub_topic` - Topic used when broadcasting via `:pubsub`
      (default `:store`).
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) when is_list(opts) do
    {gen_opts, init_opts} =
      case Keyword.get(opts, :name) do
        nil -> {[], opts}
        name -> {[name: name], opts}
      end

    GenServer.start_link(__MODULE__, init_opts, gen_opts)
  end

  @doc """
  Inserts or updates `key` with `value` in the store.
  """
  @spec put(GenServer.server(), term(), term()) :: :ok
  def put(store, key, value) do
    GenServer.call(store, {:put, key, value})
  end

  @doc """
  Retrieves the value for `key`, or `default` if not present.

  Reads directly from ETS when `store` is a named table atom.
  """
  @spec get(GenServer.server(), term(), term()) :: term()
  def get(store, key, default \\ nil) do
    if is_atom(store) and :ets.whereis(store) != :undefined do
      case :ets.lookup(store, key) do
        [{^key, value}] -> value
        [] -> default
      end
    else
      GenServer.call(store, {:get, key, default})
    end
  end

  @doc """
  Deletes `key` from the store.
  """
  @spec delete(GenServer.server(), term()) :: :ok
  def delete(store, key) do
    GenServer.call(store, {:delete, key})
  end

  @doc """
  Returns a map of all stored key-value pairs.
  """
  @spec all(GenServer.server()) :: map()
  def all(store) do
    if is_atom(store) and :ets.whereis(store) != :undefined do
      store |> :ets.tab2list() |> Map.new()
    else
      GenServer.call(store, :all)
    end
  end

  @doc """
  Flushes pending DETS writes safely to disk. No-op for memory-only stores.
  """
  @spec sync(GenServer.server()) :: :ok
  def sync(store) do
    GenServer.call(store, :sync)
  end

  ## GenServer Callbacks

  @impl GenServer
  def init(opts) do
    name = Keyword.get(opts, :name)
    path = Keyword.get(opts, :path)
    pubsub = Keyword.get(opts, :pubsub)
    pubsub_topic = Keyword.get(opts, :pubsub_topic, :store)

    ets = create_ets_table(name)

    case open_dets(path) do
      {:ok, dets} ->
        if dets != nil do
          :dets.foldl(
            fn {k, v}, acc ->
              :ets.insert(ets, {k, v})
              acc
            end,
            :ok,
            dets
          )
        end

        {:ok,
         %__MODULE__{
           ets: ets,
           dets: dets,
           path: path,
           pubsub: pubsub,
           pubsub_topic: pubsub_topic
         }}

      {:error, reason} ->
        :ets.delete(ets)
        {:stop, reason}
    end
  end

  @impl GenServer
  def handle_call({:put, key, value}, _from, state) do
    :ets.insert(state.ets, {key, value})

    if state.dets != nil do
      :ok = :dets.insert(state.dets, {key, value})
    end

    maybe_broadcast(state, key, value)
    {:reply, :ok, state}
  end

  def handle_call({:get, key, default}, _from, state) do
    reply =
      case :ets.lookup(state.ets, key) do
        [{^key, value}] -> value
        [] -> default
      end

    {:reply, reply, state}
  end

  def handle_call({:delete, key}, _from, state) do
    existed? = :ets.member(state.ets, key)
    :ets.delete(state.ets, key)

    if state.dets != nil do
      :ok = :dets.delete(state.dets, key)
    end

    if existed? do
      maybe_broadcast(state, key, nil)
    end

    {:reply, :ok, state}
  end

  def handle_call(:all, _from, state) do
    {:reply, state.ets |> :ets.tab2list() |> Map.new(), state}
  end

  def handle_call(:sync, _from, state) do
    if state.dets != nil do
      :ok = :dets.sync(state.dets)
    end

    {:reply, :ok, state}
  end

  @impl GenServer
  def terminate(_reason, state) do
    if state.dets != nil do
      _ = :dets.sync(state.dets)
      _ = :dets.close(state.dets)
    end

    :ok
  end

  # --- Private Helpers ---

  defp create_ets_table(name)
       when is_atom(name) and name != nil do
    if :ets.whereis(name) == :undefined do
      :ets.new(name, [:set, :protected, :named_table, read_concurrency: true])
    else
      :ets.new(__MODULE__, [:set, :protected, read_concurrency: true])
    end
  end

  defp create_ets_table(_other) do
    :ets.new(__MODULE__, [:set, :protected, read_concurrency: true])
  end

  defp open_dets(nil), do: {:ok, nil}

  defp open_dets(path) when is_binary(path) do
    expanded = Path.expand(path)
    File.mkdir_p!(Path.dirname(expanded))
    dets_name = :"vitro_store_dets_#{:erlang.phash2(expanded)}"

    case :dets.open_file(dets_name, file: String.to_charlist(expanded), type: :set) do
      {:ok, table} -> {:ok, table}
      {:error, _reason} = err -> err
    end
  end

  defp maybe_broadcast(%{pubsub: nil}, _key, _value), do: :ok

  defp maybe_broadcast(%{pubsub: pubsub, pubsub_topic: topic}, key, value) do
    PubSub.broadcast(pubsub, topic, {:store_changed, key, value})
  end
end
