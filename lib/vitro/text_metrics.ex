defmodule Vitro.TextMetrics do
  @moduledoc """
  Facade for measuring text layout metrics and querying `Vitro.TextMetrics.Cache`.
  """

  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result

  @doc """
  Constructs a normalized `Vitro.TextMetrics.Query`.
  """
  @spec query(Query.t() | Keyword.t() | map()) :: Query.t()
  defdelegate query(attrs \\ []), to: Query, as: :new

  @doc """
  Measures a single `Vitro.TextMetrics.Query` via a `Vitro.TextMetrics.Cache`
  server or a `Vitro.TextMetrics.Measurer` module.
  """
  @spec measure(GenServer.server() | module(), Query.t()) :: Result.t()
  def measure(cache_or_measurer, %Query{} = query) do
    if measurer_module?(cache_or_measurer) do
      [result] = cache_or_measurer.measure_batch([query])
      result
    else
      Cache.measure(cache_or_measurer, query)
    end
  end

  @doc """
  Measures a batch of `Vitro.TextMetrics.Query` structs via a
  `Vitro.TextMetrics.Cache` server or a `Vitro.TextMetrics.Measurer` module,
  preserving input order.
  """
  @spec measure_batch(GenServer.server() | module(), [Query.t()]) :: [Result.t()]
  def measure_batch(cache_or_measurer, queries) when is_list(queries) do
    if measurer_module?(cache_or_measurer) do
      cache_or_measurer.measure_batch(queries)
    else
      Cache.measure_batch(cache_or_measurer, queries)
    end
  end

  defp measurer_module?(target) when is_atom(target) do
    :ets.whereis(target) == :undefined and
      Process.whereis(target) == nil and
      Code.ensure_loaded?(target) and
      function_exported?(target, :measure_batch, 1)
  end

  defp measurer_module?(_target), do: false
end
