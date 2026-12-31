defmodule Vitro.Bench.PerfWave do
  @moduledoc false

  import Vitro.UI

  alias Vitro.Driver.MacOS.NIF
  alias Vitro.Driver.Memory
  alias Vitro.Protocol
  alias Vitro.Runtime
  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.MonospaceMeasurer
  alias Vitro.TextMetrics.Query

  defmodule BenchApp1000 do
    use Vitro.App

    @impl true
    def init(_opts), do: %{toggle: false}

    @impl true
    def render(state) do
      # 1 window + 1 root column + 124 rows * 8 nodes + 6 nodes = 1000 nodes
      color =
        if state.toggle do
          {:rgba, 56, 189, 248, 255}
        else
          {:rgba, 249, 115, 22, 255}
        end

      rows =
        for r <- 1..124 do
          children =
            for c <- 1..7 do
              idx = (r - 1) * 7 + c

              if idx == 1 do
                box(
                  key: {:cell, idx},
                  width: 16.0,
                  height: 16.0,
                  background_color: color
                )
              else
                box(
                  key: {:cell, idx},
                  width: 16.0,
                  height: 16.0,
                  background_color: {:rgba, 30, 41, 59, 255}
                )
              end
            end

          row([key: {:row, r}, gap: 4.0], children)
        end

      trailing =
        for t <- 1..6 do
          box(
            key: {:tail, t},
            width: 16.0,
            height: 16.0,
            background_color: {:rgba, 30, 41, 59, 255}
          )
        end

      window([key: :bench_window, title: "PerfWave 1000"], [
        column([key: :bench_root_col, padding: 8.0, gap: 4.0], rows ++ trailing)
      ])
    end

    @impl true
    def handle_info(:toggle, state), do: %{state | toggle: not state.toggle}
    def handle_info(_msg, state), do: state
  end

  def run do
    IO.puts("\n=== Vitro Performance & Branding Wave Benchmark ===")
    IO.puts("Elixir #{System.version()} | OTP #{:erlang.system_info(:otp_release)}\n")

    coretext_results = bench_coretext_cold_vs_warm()
    {encode_1k, encode_partial, runtime_partial} = bench_protocol_and_runtime_1k()

    print_summary(coretext_results, encode_1k, encode_partial, runtime_partial)
  end

  defp bench_coretext_cold_vs_warm do
    if NIF.loaded?() do
      # Use fresh fractional font sizes with unique family specs to measure cold font creation
      # on the first pass vs warm CTFontRef/CTParagraphStyleRef cache hits on subsequent passes.
      tag = System.unique_integer([:positive])
      size_base = 11.0 + rem(tag, 50) * 0.01

      font_specs = [
        {"Helvetica Neue", size_base + 0.13, :regular},
        {"Menlo", size_base + 1.37, :bold},
        {"Avenir", size_base + 2.71, :medium},
        {"Georgia", size_base + 4.19, :semibold}
      ]

      queries =
        for i <- 1..200 do
          {family, size, weight} = Enum.at(font_specs, rem(i, 4))

          Query.new(
            text: "CoreText benchmark line #{i} — Vitro native text layout",
            font_family: family,
            font_size: size,
            font_weight: weight
          )
        end

      # Cold pass (first execution for these 4 font specs)
      t_cold_0 = System.monotonic_time(:microsecond)
      cold_res = NIF.measure_batch(queries)
      cold_ms = (System.monotonic_time(:microsecond) - t_cold_0) / 1_000.0
      200 = length(cold_res)

      # Distinct-font-cold pass (64 unique font sizes to stress cache misses across all 4 families)
      cold_64_queries =
        for i <- 1..200 do
          {family, _size, weight} = Enum.at(font_specs, rem(i, 4))

          Query.new(
            text: "CoreText cold cache miss #{i}",
            font_family: family,
            font_size: 10.0 + rem(i, 64) * 0.25 + rem(tag, 9) * 0.001,
            font_weight: weight
          )
        end

      t_cold64_0 = System.monotonic_time(:microsecond)
      cold64_res = NIF.measure_batch(cold_64_queries)
      cold64_ms = (System.monotonic_time(:microsecond) - t_cold64_0) / 1_000.0
      200 = length(cold64_res)

      # Re-warm the 4 font specs, then measure 30 warm iterations of 200 strings across 4 font specs
      _ = NIF.measure_batch(Enum.take(queries, 4))

      warm_times_us =
        for _ <- 1..30 do
          t0 = System.monotonic_time(:microsecond)
          res = NIF.measure_batch(queries)
          t1 = System.monotonic_time(:microsecond)
          200 = length(res)
          t1 - t0
        end

      warm_stats = compute_stats(warm_times_us)

      %{
        available?: true,
        cold_4spec_ms: cold_ms,
        cold_64spec_ms: cold64_ms,
        warm: warm_stats
      }
    else
      %{available?: false}
    end
  end

  defp bench_protocol_and_runtime_1k do
    # 1) Protocol.encode_batch/1 standalone for a 1,000-node initial batch
    full_1k_ops =
      [{:create_node, 1, :window}] ++
        Enum.flat_map(2..1000, fn id ->
          [
            {:create_node, id, :view},
            {:update_props, id,
             %{background_color: {:rgba, 30, 41, 59, 255}, border_radius: 4.0}},
            {:set_frame, id, 0.0, 0.0, 16.0, 16.0},
            {:insert_child, 1, id, id - 2}
          ]
        end) ++ [{:commit_batch, 1}]

    encode_1k =
      measure_us(10, 50, fn ->
        {:ok, _iodata} = Protocol.encode_batch(full_1k_ops)
      end)

    # 2) Protocol.encode_batch/1 for a partial visual update batch
    partial_ops = [
      {:update_props, 42, %{background_color: {:rgba, 56, 189, 248, 255}}},
      {:commit_batch, 2}
    ]

    encode_partial =
      measure_us(50, 500, fn ->
        {:ok, _iodata} = Protocol.encode_batch(partial_ops)
      end)

    # 3) End-to-end Vitro.Runtime 1,000-node partial visual update (reconcile + layout + encode + driver)
    {:ok, cache} = Cache.start_link(measurer: MonospaceMeasurer, max_entries: 4096)
    {:ok, driver} = Memory.start_link(text_cache: cache)

    {:ok, rt} =
      Runtime.start_link(
        app: BenchApp1000,
        driver: driver,
        text_cache: cache,
        viewport: {1280.0, 800.0}
      )

    try do
      1000 = Memory.node_count(driver)

      runtime_partial =
        measure_us(15, 100, fn ->
          :ok = Runtime.send_app_message(rt, :toggle)
        end)

      {encode_1k, encode_partial, runtime_partial}
    after
      if Process.alive?(rt), do: GenServer.stop(rt)
      if Process.alive?(driver), do: GenServer.stop(driver)
      if Process.alive?(cache), do: GenServer.stop(cache)
    end
  end

  defp measure_us(warmup, iterations, fun) do
    for _ <- 1..warmup, do: fun.()
    :erlang.garbage_collect()

    times =
      for _ <- 1..iterations do
        t0 = System.monotonic_time(:microsecond)
        fun.()
        System.monotonic_time(:microsecond) - t0
      end

    compute_stats(times)
  end

  defp compute_stats(times_us) do
    sorted = Enum.sort(times_us)
    n = length(sorted)
    avg_ms = Enum.sum(sorted) / n / 1_000.0
    p50_ms = percentile(sorted, 0.50) / 1_000.0
    p95_ms = percentile(sorted, 0.95) / 1_000.0
    %{avg_ms: avg_ms, p50_ms: p50_ms, p95_ms: p95_ms}
  end

  defp percentile(sorted, p) do
    idx = min(length(sorted) - 1, max(0, trunc(Float.ceil(p * length(sorted)) - 1)))
    Enum.at(sorted, idx)
  end

  defp print_summary(coretext, encode_1k, encode_partial, runtime_partial) do
    case coretext do
      %{available?: true, cold_4spec_ms: c4, cold_64spec_ms: c64, warm: w} ->
        IO.puts("CoreText NIF Batch (200 strings across 4 font specs):")
        IO.puts("  Cold (4 fresh font specs):  #{fmt(c4)} ms")
        IO.puts("  Cold (64 distinct fonts):   #{fmt(c64)} ms")

        IO.puts(
          "  Warm (cached, 30 runs):     avg=#{fmt(w.avg_ms)} ms | p50=#{fmt(w.p50_ms)} ms | p95=#{fmt(w.p95_ms)} ms"
        )

      %{available?: false} ->
        IO.puts("CoreText NIF Batch: skipped (MacOS NIF not loaded on this platform)")
    end

    IO.puts("\nProtocol.encode_batch/1 + Runtime 1,000-node Partial Visual Update:")

    IO.puts(
      "  encode_batch (1,000 nodes): avg=#{fmt(encode_1k.avg_ms)} ms | p50=#{fmt(encode_1k.p50_ms)} ms | p95=#{fmt(encode_1k.p95_ms)} ms"
    )

    IO.puts(
      "  encode_batch (partial op):  avg=#{fmt(encode_partial.avg_ms)} ms | p50=#{fmt(encode_partial.p50_ms)} ms | p95=#{fmt(encode_partial.p95_ms)} ms"
    )

    IO.puts(
      "  Runtime 1k partial visual:  avg=#{fmt(runtime_partial.avg_ms)} ms | p50=#{fmt(runtime_partial.p50_ms)} ms | p95=#{fmt(runtime_partial.p95_ms)} ms"
    )

    IO.puts("")
  end

  defp fmt(val), do: :erlang.float_to_binary(val, decimals: 3)
end

Vitro.Bench.PerfWave.run()
