defmodule Vitro.DevTools.Profiler do
  @moduledoc """
  Lightweight fixed-capacity ring-buffer frame profiler for Vitro render pipelines.

  Tracks per-stage frame timings (`render_us`, `reconcile_us`, `layout_us`,
  `encode_us`, `driver_us`, and computed `total_us`) and summarizes latency
  percentiles and frame budget overruns.
  """

  defstruct max_samples: 120, samples: []

  @type sample :: %{
          render_us: non_neg_integer(),
          reconcile_us: non_neg_integer(),
          layout_us: non_neg_integer(),
          encode_us: non_neg_integer(),
          driver_us: non_neg_integer(),
          total_us: non_neg_integer()
        }

  @type t :: %__MODULE__{
          max_samples: pos_integer(),
          samples: [sample()]
        }

  @type summary :: %{
          count: non_neg_integer(),
          avg_ms: float(),
          p50_ms: float(),
          p95_ms: float(),
          max_ms: float(),
          over_budget_8ms: non_neg_integer(),
          over_budget_16ms: non_neg_integer()
        }

  @doc """
  Creates a new `Vitro.DevTools.Profiler` retaining up to `max_samples` frames.
  """
  @spec new(pos_integer()) :: t()
  def new(max_samples \\ 120) when is_integer(max_samples) and max_samples > 0 do
    %__MODULE__{max_samples: max_samples, samples: []}
  end

  @doc """
  Records a frame timing sample into the profiler's ring buffer, computing
  `total_us` as the sum of all pipeline stage durations.
  """
  @spec record_frame(t(), map()) :: t()
  def record_frame(%__MODULE__{max_samples: max_samples, samples: samples} = profiler, timings)
      when is_map(timings) do
    render_us = non_neg(Map.get(timings, :render_us, 0))
    reconcile_us = non_neg(Map.get(timings, :reconcile_us, 0))
    layout_us = non_neg(Map.get(timings, :layout_us, 0))
    encode_us = non_neg(Map.get(timings, :encode_us, 0))
    driver_us = non_neg(Map.get(timings, :driver_us, 0))

    sample = %{
      render_us: render_us,
      reconcile_us: reconcile_us,
      layout_us: layout_us,
      encode_us: encode_us,
      driver_us: driver_us,
      total_us: render_us + reconcile_us + layout_us + encode_us + driver_us
    }

    updated = [sample | Enum.take(samples, max_samples - 1)]
    %{profiler | samples: updated}
  end

  @doc """
  Computes summary statistics (`count`, `avg_ms`, `p50_ms`, `p95_ms`, `max_ms`,
  `over_budget_8ms`, `over_budget_16ms`) across retained samples.
  """
  @spec summary(t()) :: summary()
  def summary(%__MODULE__{samples: []}) do
    %{
      count: 0,
      avg_ms: 0.0,
      p50_ms: 0.0,
      p95_ms: 0.0,
      max_ms: 0.0,
      over_budget_8ms: 0,
      over_budget_16ms: 0
    }
  end

  def summary(%__MODULE__{samples: samples}) do
    totals_us = Enum.map(samples, & &1.total_us)
    sorted_us = Enum.sort(totals_us)
    count = length(sorted_us)
    sum_us = Enum.sum(sorted_us)

    over_8ms = Enum.count(sorted_us, &(&1 > 8_000))
    over_16ms = Enum.count(sorted_us, &(&1 > 16_000))

    %{
      count: count,
      avg_ms: sum_us / count / 1_000.0,
      p50_ms: percentile(sorted_us, count, 0.50) / 1_000.0,
      p95_ms: percentile(sorted_us, count, 0.95) / 1_000.0,
      max_ms: List.last(sorted_us) / 1_000.0,
      over_budget_8ms: over_8ms,
      over_budget_16ms: over_16ms
    }
  end

  @doc """
  Executes `fun` and returns `{duration_us, result}` measured via
  `System.monotonic_time(:microsecond)`.
  """
  @spec measure((-> result)) :: {non_neg_integer(), result} when result: var
  def measure(fun) when is_function(fun, 0) do
    t0 = System.monotonic_time(:microsecond)
    result = fun.()
    t1 = System.monotonic_time(:microsecond)
    {max(0, t1 - t0), result}
  end

  # --- Private Helpers ---

  defp non_neg(val) when is_integer(val) and val >= 0, do: val
  defp non_neg(val) when is_number(val) and val >= 0, do: trunc(val)
  defp non_neg(_), do: 0

  defp percentile(sorted, count, p) do
    idx =
      (p * count)
      |> Float.ceil()
      |> trunc()
      |> Kernel.-(1)
      |> max(0)
      |> min(count - 1)

    Enum.at(sorted, idx)
  end
end
