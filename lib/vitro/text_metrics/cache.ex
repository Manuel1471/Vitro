defmodule Vitro.TextMetrics.Cache do
  @moduledoc """
  Lock-free ETS-backed cache for text measurement results.

  Cache hits read directly from a public `:ets` table with `read_concurrency: true`
  and update `:atomics` counters without sending messages to the owning `GenServer`.
  """

  use GenServer

  alias Vitro.TextMetrics.MonospaceMeasurer
  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result

  @default_max_entries 4096
  @hit_slot 1
  @miss_slot 2

  defmodule Handle do
    @moduledoc """
    Lock-free handle to a `Vitro.TextMetrics.Cache` ETS table and `:atomics` counters.

    Passed directly to callers (such as `Vitro.Layout`) so cache hits and metric
    increments execute in the caller process without GenServer messaging.
    """

    defstruct [:table, :atomics, :measurer, :max_entries, :server_pid]

    @type t :: %__MODULE__{
            table: :ets.table(),
            atomics: :atomics.atomics_ref(),
            measurer: module(),
            max_entries: non_neg_integer(),
            server_pid: pid()
          }
  end

  @type cache_ref :: GenServer.server() | Handle.t()
  @type stats :: %{
          size: non_neg_integer(),
          hits: non_neg_integer(),
          misses: non_neg_integer()
        }

  @doc """
  Starts a `Vitro.TextMetrics.Cache` process.

  ## Options

    * `:name` - Optional registered name. When given an atom, the underlying ETS
      table is also named with that atom so caller lookups bypass `GenServer` calls.
    * `:measurer` - Module implementing `Vitro.TextMetrics.Measurer`
      (defaults to `Vitro.TextMetrics.MonospaceMeasurer`).
    * `:max_entries` - Maximum cached entries before lightweight eviction runs
      (defaults to `#{@default_max_entries}`).
  """
  @spec start_link(Keyword.t()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    gen_opts =
      case Keyword.fetch(opts, :name) do
        {:ok, nil} -> []
        {:ok, name} -> [name: name]
        :error -> []
      end

    GenServer.start_link(__MODULE__, opts, gen_opts)
  end

  @doc """
  Resolves a `%Vitro.TextMetrics.Cache.Handle{}` for lock-free ETS reads without
  subsequent `GenServer` calls, even when the cache process is unnamed.
  """
  @spec handle(cache_ref()) :: Handle.t()
  def handle(cache), do: get_handle(cache)

  @doc """
  Measures a single `query`, serving cached results directly from ETS on hits.
  """
  @spec measure(cache_ref(), Query.t()) :: Result.t()
  def measure(cache, %Query{} = query) do
    %Handle{
      table: table,
      atomics: atomics,
      measurer: measurer,
      max_entries: max_entries,
      server_pid: server_pid
    } = get_handle(cache)

    key = Query.cache_key(query)

    case :ets.lookup(table, key) do
      [{^key, result}] ->
        :atomics.add(atomics, @hit_slot, 1)
        result

      [] ->
        :atomics.add(atomics, @miss_slot, 1)
        [result] = measurer.measure_batch([query])

        if max_entries > 0 do
          :ets.insert(table, {key, result})
          maybe_evict(table, max_entries, server_pid, [key])
        end

        result
    end
  end

  @doc """
  Measures a list of `queries` in a single batch, returning results in the exact
  original order.

  Duplicate cache misses within the same batch are deduplicated before calling
  the configured `measurer`.
  """
  @spec measure_batch(cache_ref(), [Query.t()]) :: [Result.t()]
  def measure_batch(_cache, []), do: []

  def measure_batch(cache, queries) when is_list(queries) do
    %Handle{
      table: table,
      atomics: atomics,
      measurer: measurer,
      max_entries: max_entries,
      server_pid: server_pid
    } = get_handle(cache)

    {entries_rev, _seen, miss_keys_rev, miss_queries_rev, hits, misses} =
      scan_queries(queries, table, [], %{}, [], [], 0, 0)

    if hits > 0, do: :atomics.add(atomics, @hit_slot, hits)
    if misses > 0, do: :atomics.add(atomics, @miss_slot, misses)

    if miss_queries_rev == [] do
      unwrap_hits(entries_rev, [])
    else
      unique_queries = :lists.reverse(miss_queries_rev)
      unique_keys = :lists.reverse(miss_keys_rev)
      measured_results = measurer.measure_batch(unique_queries)

      {miss_map, kv_pairs} = build_miss_map(unique_keys, measured_results, %{}, [])

      if max_entries > 0 do
        :ets.insert(table, kv_pairs)
        maybe_evict(table, max_entries, server_pid, unique_keys)
      end

      assemble_results(entries_rev, miss_map, [])
    end
  end

  @doc """
  Returns current cache size, hit count, and miss count.
  """
  @spec stats(cache_ref()) :: stats()
  def stats(cache) do
    %Handle{table: table, atomics: atomics} = get_handle(cache)

    # Subtract 1 to exclude the internal :__meta__ row stored in the same ETS table.
    %{
      size: max(0, :ets.info(table, :size) - 1),
      hits: :atomics.get(atomics, @hit_slot),
      misses: :atomics.get(atomics, @miss_slot)
    }
  end

  @doc """
  Removes all cached entries and resets hit and miss counters to `0`.
  """
  @spec clear(cache_ref()) :: :ok
  def clear(%Handle{server_pid: server_pid}) do
    GenServer.call(server_pid, :clear)
  end

  def clear(cache) do
    GenServer.call(cache, :clear)
  end

  ## GenServer callbacks

  @impl true
  def init(opts) do
    name = Keyword.get(opts, :name)
    measurer = Keyword.get(opts, :measurer, MonospaceMeasurer)
    max_entries = Keyword.get(opts, :max_entries, @default_max_entries)

    if not is_integer(max_entries) or max_entries < 0 do
      raise ArgumentError,
            "expected :max_entries to be a non-negative integer, got: #{inspect(max_entries)}"
    end

    table =
      if is_atom(name) and not is_nil(name) do
        :ets.new(name, [:set, :public, :named_table, read_concurrency: true])
      else
        :ets.new(:vitro_text_metrics_cache, [:set, :public, read_concurrency: true])
      end

    atomics = :atomics.new(2, signed: false)
    # Publish handle metadata inside ETS so named caches resolve Handles lock-free.
    :ets.insert(table, {:__meta__, atomics, measurer, max_entries, self()})

    handle = %Handle{
      table: table,
      atomics: atomics,
      measurer: measurer,
      max_entries: max_entries,
      server_pid: self()
    }

    {:ok,
     %{
       table: table,
       atomics: atomics,
       measurer: measurer,
       max_entries: max_entries,
       handle: handle
     }}
  end

  @impl true
  def handle_call(:get_handle, _from, state) do
    {:reply, state.handle, state}
  end

  def handle_call(:clear, _from, state) do
    :ets.select_delete(state.table, [{{:_, :_}, [], [true]}])
    :atomics.put(state.atomics, @hit_slot, 0)
    :atomics.put(state.atomics, @miss_slot, 0)
    {:reply, :ok, state}
  end

  def handle_call({:evict_overflow, keep_set}, _from, state) do
    evict_overflow(state.table, state.max_entries, keep_set)
    {:reply, :ok, state}
  end

  ## Private helpers

  defp get_handle(%Handle{} = handle), do: handle

  defp get_handle(cache) when is_atom(cache) do
    case :ets.lookup(cache, :__meta__) do
      [{:__meta__, atomics, measurer, max_entries, server_pid}] ->
        %Handle{
          table: cache,
          atomics: atomics,
          measurer: measurer,
          max_entries: max_entries,
          server_pid: server_pid
        }

      [] ->
        GenServer.call(cache, :get_handle)
    end
  rescue
    ArgumentError ->
      GenServer.call(cache, :get_handle)
  end

  defp get_handle(cache) do
    GenServer.call(cache, :get_handle)
  end

  defp scan_queries([], _table, entries_rev, seen, miss_keys_rev, miss_queries_rev, hits, misses) do
    {entries_rev, seen, miss_keys_rev, miss_queries_rev, hits, misses}
  end

  defp scan_queries(
         [query | rest],
         table,
         entries_rev,
         seen,
         miss_keys_rev,
         miss_queries_rev,
         hits,
         misses
       ) do
    key = Query.cache_key(query)

    case :ets.lookup(table, key) do
      [{^key, result}] ->
        scan_queries(
          rest,
          table,
          [{:hit, result} | entries_rev],
          seen,
          miss_keys_rev,
          miss_queries_rev,
          hits + 1,
          misses
        )

      [] ->
        {seen, miss_keys_rev, miss_queries_rev} =
          if Map.has_key?(seen, key) do
            {seen, miss_keys_rev, miss_queries_rev}
          else
            {Map.put(seen, key, true), [key | miss_keys_rev], [query | miss_queries_rev]}
          end

        scan_queries(
          rest,
          table,
          [{:miss, key} | entries_rev],
          seen,
          miss_keys_rev,
          miss_queries_rev,
          hits,
          misses + 1
        )
    end
  end

  defp unwrap_hits([], acc), do: acc

  defp unwrap_hits([{:hit, result} | rest], acc) do
    unwrap_hits(rest, [result | acc])
  end

  defp build_miss_map([], [], map, kv_pairs), do: {map, kv_pairs}

  defp build_miss_map([key | rest_keys], [result | rest_results], map, kv_pairs) do
    build_miss_map(
      rest_keys,
      rest_results,
      Map.put(map, key, result),
      [{key, result} | kv_pairs]
    )
  end

  defp assemble_results([], _miss_map, acc), do: acc

  defp assemble_results([{:hit, result} | rest], miss_map, acc) do
    assemble_results(rest, miss_map, [result | acc])
  end

  defp assemble_results([{:miss, key} | rest], miss_map, acc) do
    assemble_results(rest, miss_map, [Map.fetch!(miss_map, key) | acc])
  end

  # Eviction runs serialized in the owning GenServer under safe_fixtable/2 and
  # protects the just-inserted batch (keep_keys) unless all other entries are gone.
  defp maybe_evict(table, max_entries, server_pid, keep_keys) do
    if :ets.info(table, :size) - 1 > max_entries do
      keep_set =
        if keep_keys != [] and length(keep_keys) <= max_entries do
          MapSet.new(keep_keys)
        else
          MapSet.new()
        end

      GenServer.call(server_pid, {:evict_overflow, keep_set})
    end
  end

  defp evict_overflow(table, 0, _keep_set) do
    :ets.select_delete(table, [{{:_, :_}, [], [true]}])
    :ok
  end

  defp evict_overflow(table, max_entries, keep_set) do
    current_size = max(0, :ets.info(table, :size) - 1)
    overflow = current_size - max_entries

    if overflow > 0 do
      remaining = evict_pass(table, overflow, keep_set)

      if remaining > 0 do
        evict_pass(table, remaining, MapSet.new())
      end
    end

    :ok
  end

  defp evict_pass(table, to_delete, keep_set) do
    :ets.safe_fixtable(table, true)

    try do
      batch_size = min(max(to_delete * 2, 64), 1024)
      match_spec = [{{:"$1", :_}, [], [:"$1"]}]

      table
      |> :ets.select(match_spec, batch_size)
      |> do_evict_select(table, to_delete, keep_set)
    after
      :ets.safe_fixtable(table, false)
    end
  end

  defp do_evict_select(:"$end_of_table", _table, remaining, _keep_set), do: remaining

  defp do_evict_select({keys, cont}, table, remaining, keep_set) do
    remaining = delete_keys(keys, table, remaining, keep_set)

    if remaining <= 0 do
      0
    else
      do_evict_select(:ets.select(cont), table, remaining, keep_set)
    end
  end

  defp delete_keys([], _table, remaining, _keep_set), do: remaining
  defp delete_keys(_keys, _table, 0, _keep_set), do: 0

  defp delete_keys([key | rest], table, remaining, keep_set) do
    if MapSet.member?(keep_set, key) do
      delete_keys(rest, table, remaining, keep_set)
    else
      :ets.delete(table, key)
      delete_keys(rest, table, remaining - 1, keep_set)
    end
  end
end
