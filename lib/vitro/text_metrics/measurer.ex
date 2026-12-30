defmodule Vitro.TextMetrics.Measurer do
  @moduledoc """
  Behaviour for text measurement backends.
  """

  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result

  @doc """
  Measures a batch of queries, returning results in the exact input order.
  """
  @callback measure_batch([Query.t()]) :: [Result.t()]
end
