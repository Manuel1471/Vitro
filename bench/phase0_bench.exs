defmodule Vitro.Bench.Phase0 do
  @moduledoc false

  alias Vitro.Driver.Memory
  alias Vitro.Protocol
  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.Query

  @budget_ms 2.0

  def run do
    IO.puts("\n=== Vitro Phase 0 Benchmark Suite ===")
    IO.puts("Elixir #{System.version()} | OTP #{:erlang.system_info(:otp_release)}")
    IO.puts("Phase 0 / Phase 1 1,000-node budget: < #{@budget_ms} ms\n")

    results =
      [
        bench_protocol_encode_decode(100, 20, 100),
        bench_protocol_encode_decode(1_000, 10, 50),
        bench_protocol_encode_decode(10_000, 3, 15),
        bench_memory_apply_batch(100, 20, 100),
        bench_memory_apply_batch(1_000, 10, 50),
        bench_text_cache_cold(1_000, 5, 25),
        bench_text_cache_warm(1_000, 20, 100)
      ]

    print_table(results)
    print_budget_summary(results)
  end

  defp build_tree_ops(node_count) do
    root_ops = [
      {:create_node, 1, :window},
      {:update_props, 1, %{title: "Benchmark Window", width: 1280, height: 800}},
      {:set_frame, 1, 0.0, 0.0, 1280.0, 800.0}
    ]

    child_ops =
      if node_count >= 2 do
        branching = 8
        max_parent_id = div(node_count - 2, branching) + 1

        Enum.flat_map(2..node_count, fn id ->
          parent_id = div(id - 2, branching) + 1
          child_index = rem(id - 2, branching)

          primitive =
            if id <= max_parent_id or rem(id, 2) == 0 do
              :view
            else
              :text
            end

          props =
            case primitive do
              :text ->
                %{content: "Label #{id}", font_size: 14.0, color: {:rgba, 20, 20, 20, 255}}

              :view ->
                %{background_color: {:rgba, 240, 240, 245, 255}, border_radius: 4.0}
            end

          [
            {:create_node, id, primitive},
            {:update_props, id, props},
            {:set_frame, id, child_index * 12.0, div(id, branching) * 24.0, 120.0, 22.0},
            {:insert_child, parent_id, id, child_index}
          ]
        end)
      else
        []
      end

    root_ops ++ child_ops ++ [{:commit_batch, 1}]
  end

  defp build_text_queries(count) do
    Enum.map(1..count, fn i ->
      Query.new(
        text: "Benchmark string ##{i} with realistic UI label content",
        font_family: "system",
        font_size: 14.0,
        max_width: 240.0
      )
    end)
  end

  defp bench_protocol_encode_decode(node_count, warmup, iterations) do
    ops = build_tree_ops(node_count)

    measure(
      "Protocol encode+decode (#{node_count} nodes)",
      warmup,
      iterations,
      [node_count: node_count, unit: "batches/s"],
      fn ->
        {:ok, iodata} = Protocol.encode_batch(ops)
        binary = IO.iodata_to_binary(iodata)
        {:ok, decoded} = Protocol.decode_batch(binary)
        length(decoded)
      end
    )
  end

  defp bench_memory_apply_batch(node_count, warmup, iterations) do
    ops = build_tree_ops(node_count)
    binary = Protocol.encode_batch!(ops)
    {:ok, driver} = Memory.start_link()

    try do
      measure_with_setup(
        "Memory.apply_batch (#{node_count} nodes)",
        warmup,
        iterations,
        [node_count: node_count, unit: "batches/s"],
        fn -> :ok = Memory.reset(driver) end,
        fn -> :ok = Memory.apply_batch(driver, binary) end
      )
    after
      GenServer.stop(driver)
    end
  end

  defp bench_text_cache_cold(query_count, warmup, iterations) do
    queries = build_text_queries(query_count)
    {:ok, cache} = Cache.start_link(max_entries: query_count * 2)

    try do
      measure_with_setup(
        "TextMetrics.Cache cold (#{query_count} queries)",
        warmup,
        iterations,
        [node_count: query_count, unit: "batches/s"],
        fn -> :ok = Cache.clear(cache) end,
        fn -> Cache.measure_batch(cache, queries) end
      )
    after
      GenServer.stop(cache)
    end
  end

  defp bench_text_cache_warm(query_count, warmup, iterations) do
    queries = build_text_queries(query_count)
    {:ok, cache} = Cache.start_link(max_entries: query_count * 2)

    try do
      _ = Cache.measure_batch(cache, queries)

      measure(
        "TextMetrics.Cache warm (#{query_count} queries)",
        warmup,
        iterations,
        [node_count: query_count, unit: "batches/s"],
        fn -> Cache.measure_batch(cache, queries) end
      )
    after
      GenServer.stop(cache)
    end
  end

  defp measure(name, warmup, iterations, meta, fun) do
    measure_with_setup(name, warmup, iterations, meta, fn -> :ok end, fun)
  end

  defp measure_with_setup(name, warmup, iterations, meta, setup_fun, fun) do
    for _ <- 1..warmup do
      setup_fun.()
      _ = fun.()
    end

    :erlang.garbage_collect()
    mem_before = :erlang.memory(:total)

    timings_us =
      for _ <- 1..iterations do
        setup_fun.()
        t0 = System.monotonic_time(:microsecond)
        _ = fun.()
        t1 = System.monotonic_time(:microsecond)
        t1 - t0
      end

    mem_after = :erlang.memory(:total)
    mem_delta_kb = Float.round((mem_after - mem_before) / 1024.0, 1)

    sorted = Enum.sort(timings_us)
    count = length(sorted)
    avg_us = Enum.sum(sorted) / count
    min_us = List.first(sorted)
    p95_idx = min(count - 1, max(0, ceil(count * 0.95) - 1))
    p95_us = Enum.at(sorted, p95_idx)

    avg_ms = avg_us / 1000.0
    min_ms = min_us / 1000.0
    p95_ms = p95_us / 1000.0
    ops_sec = if avg_us > 0, do: 1_000_000.0 / avg_us, else: 0.0

    %{
      name: name,
      iterations: iterations,
      avg_ms: avg_ms,
      min_ms: min_ms,
      p95_ms: p95_ms,
      ops_sec: ops_sec,
      mem_delta_kb: mem_delta_kb,
      node_count: Keyword.get(meta, :node_count)
    }
  end

  defp print_table(results) do
    header =
      String.pad_trailing("Benchmark", 40) <>
        " | " <>
        String.pad_leading("Iters", 5) <>
        " | " <>
        String.pad_leading("Avg (ms)", 9) <>
        " | " <>
        String.pad_leading("Min (ms)", 9) <>
        " | " <>
        String.pad_leading("P95 (ms)", 9) <>
        " | " <>
        String.pad_leading("Ops/sec", 10) <>
        " | " <>
        String.pad_leading("Mem Delta", 11)

    divider = String.duplicate("-", String.length(header))

    IO.puts(divider)
    IO.puts(header)
    IO.puts(divider)

    Enum.each(results, fn r ->
      mem_str = :io_lib.format("~.1f KB", [r.mem_delta_kb]) |> IO.iodata_to_binary()

      row =
        String.pad_trailing(r.name, 40) <>
          " | " <>
          String.pad_leading(Integer.to_string(r.iterations), 5) <>
          " | " <>
          String.pad_leading(format_ms(r.avg_ms), 9) <>
          " | " <>
          String.pad_leading(format_ms(r.min_ms), 9) <>
          " | " <>
          String.pad_leading(format_ms(r.p95_ms), 9) <>
          " | " <>
          String.pad_leading(format_ops(r.ops_sec), 10) <>
          " | " <>
          String.pad_leading(mem_str, 11)

      IO.puts(row)
    end)

    IO.puts(divider)
    IO.puts("")
  end

  defp print_budget_summary(results) do
    IO.puts("1,000-Node / 1,000-Query Budget Check (< #{@budget_ms} ms avg):")

    results
    |> Enum.filter(&(&1.node_count == 1_000))
    |> Enum.each(fn r ->
      status = if r.avg_ms < @budget_ms, do: "PASS", else: "FAIL"

      IO.puts(
        "  [#{status}] #{r.name}: avg=#{format_ms(r.avg_ms)} ms (p95=#{format_ms(r.p95_ms)} ms)"
      )
    end)

    IO.puts("")
  end

  defp format_ms(ms), do: :io_lib.format("~.3f", [ms]) |> IO.iodata_to_binary()
  defp format_ops(ops), do: :io_lib.format("~.1f", [ops]) |> IO.iodata_to_binary()
end

Vitro.Bench.Phase0.run()
