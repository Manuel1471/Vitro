defmodule Vitro.Bench.Phase1 do
  @moduledoc false

  alias Vitro.Driver.Memory
  alias Vitro.Layout
  alias Vitro.Node
  alias Vitro.Protocol
  alias Vitro.Reconciler
  alias Vitro.TextMetrics.Cache

  @budget_ms 2.0

  def run do
    IO.puts("\n=== Vitro Phase 1 Benchmark Suite ===")
    IO.puts("Elixir #{System.version()} | OTP #{:erlang.system_info(:otp_release)}")
    IO.puts("Phase 1 1,000-node partial update budget: < #{@budget_ms} ms\n")

    results = [
      bench_full_mount(100, 10, 50),
      bench_full_mount(1_000, 5, 25),
      bench_partial_leaf_visual(1_000, 10, 50),
      bench_partial_leaf_layout(1_000, 10, 50),
      bench_memoized_subtree_skip(1_000, 10, 50)
    ]

    print_table(results)
    print_budget_summary(results)
  end

  defp bench_full_mount(node_count, warmup, iterations) do
    tree = build_tree(node_count, %{variant: :a, memoize: false})
    {:ok, cache} = Cache.start_link(max_entries: node_count * 2)
    {:ok, driver} = Memory.start_link(text_cache: cache)

    try do
      measure_with_setup(
        "Full mount (#{node_count} nodes)",
        warmup,
        iterations,
        [node_count: node_count, budget_check: false],
        fn -> :ok = Memory.reset(driver) end,
        fn ->
          reconciler = Reconciler.new()
          layout = Layout.new()

          {reconciler, ops, dirty_ids, _events} = Reconciler.reconcile(reconciler, tree)

          {_layout, frames} =
            Layout.compute(layout, reconciler.nodes, reconciler.root_id,
              viewport: {1280.0, 800.0},
              dirty_ids: dirty_ids,
              text_cache: cache
            )

          {batch_id, _reconciler} = Reconciler.next_batch_id(reconciler)
          all_ops = ops ++ Layout.to_frame_ops(frames) ++ [{:commit_batch, batch_id}]
          {:ok, iodata} = Protocol.encode_batch(all_ops)
          :ok = Memory.apply_batch(driver, iodata)
        end
      )
    after
      GenServer.stop(driver)
      GenServer.stop(cache)
    end
  end

  defp bench_partial_leaf_visual(node_count, warmup, iterations) do
    run_partial_update_bench(
      "Partial leaf visual (#{node_count} nodes)",
      node_count,
      warmup,
      iterations,
      fn step -> %{variant: :a, color_toggle: rem(step, 2) == 0, memoize: false} end
    )
  end

  defp bench_partial_leaf_layout(node_count, warmup, iterations) do
    run_partial_update_bench(
      "Partial leaf layout (#{node_count} nodes)",
      node_count,
      warmup,
      iterations,
      fn step -> %{variant: if(rem(step, 2) == 0, do: :a, else: :b), memoize: false} end
    )
  end

  defp bench_memoized_subtree_skip(node_count, warmup, iterations) do
    run_partial_update_bench(
      "Memoized subtree skip (#{node_count} nodes)",
      node_count,
      warmup,
      iterations,
      fn step ->
        %{
          variant: if(rem(step, 2) == 0, do: :a, else: :b),
          memoize: true,
          target_memo_ver: step
        }
      end
    )
  end

  defp run_partial_update_bench(label, node_count, warmup, iterations, opts_fn) do
    {:ok, cache} = Cache.start_link(max_entries: node_count * 4)
    {:ok, driver} = Memory.start_link(text_cache: cache)

    try do
      initial_tree = build_tree(node_count, opts_fn.(0))
      reconciler0 = Reconciler.new()
      layout0 = Layout.new()

      {reconciler0, ops0, dirty0, _} = Reconciler.reconcile(reconciler0, initial_tree)

      {layout0, frames0} =
        Layout.compute(layout0, reconciler0.nodes, reconciler0.root_id,
          viewport: {1280.0, 800.0},
          dirty_ids: dirty0,
          text_cache: cache
        )

      {batch_id, reconciler0} = Reconciler.next_batch_id(reconciler0)
      init_ops = ops0 ++ Layout.to_frame_ops(frames0) ++ [{:commit_batch, batch_id}]
      {:ok, init_iodata} = Protocol.encode_batch(init_ops)
      :ok = Memory.apply_batch(driver, init_iodata)

      # Pre-build alternating trees outside the timed window to isolate engine cost.
      trees =
        for step <- 1..(warmup + iterations) do
          build_tree(node_count, opts_fn.(step))
        end

      initial_acc = {reconciler0, layout0}

      # Warmup
      acc =
        Enum.reduce(Enum.take(trees, warmup), initial_acc, fn tree, {rec, lay} ->
          step_pipeline(tree, rec, lay, cache, driver)
        end)

      :erlang.garbage_collect()
      mem_before = :erlang.memory(:total)

      timed_trees = Enum.drop(trees, warmup)

      {_final_acc, timings_rev} =
        Enum.reduce(timed_trees, {acc, []}, fn tree, {{rec, lay}, times} ->
          t0 = System.monotonic_time(:microsecond)
          next_acc = step_pipeline(tree, rec, lay, cache, driver)
          t1 = System.monotonic_time(:microsecond)
          {next_acc, [t1 - t0 | times]}
        end)

      mem_after = :erlang.memory(:total)
      build_result(label, Enum.reverse(timings_rev), mem_before, mem_after, node_count, true)
    after
      GenServer.stop(driver)
      GenServer.stop(cache)
    end
  end

  defp step_pipeline(tree, reconciler, layout, cache, driver) do
    {reconciler, ops, dirty_ids, _events} = Reconciler.reconcile(reconciler, tree)

    {layout, frames} =
      Layout.compute(layout, reconciler.nodes, reconciler.root_id,
        viewport: {1280.0, 800.0},
        dirty_ids: dirty_ids,
        text_cache: cache
      )

    frame_ops = Layout.to_frame_ops(frames)
    all_ops = ops ++ frame_ops

    reconciler =
      if all_ops != [] do
        {batch_id, next_reconciler} = Reconciler.next_batch_id(reconciler)
        batch_ops = all_ops ++ [{:commit_batch, batch_id}]
        {:ok, iodata} = Protocol.encode_batch(batch_ops)
        :ok = Memory.apply_batch(driver, iodata)
        next_reconciler
      else
        reconciler
      end

    {reconciler, layout}
  end

  # Builds an exact 100-node or 1,000-node balanced UI tree:
  # root (:window) -> sections (:view) -> groups (:view) -> leaf (:text)
  defp build_tree(100, opts), do: build_balanced_tree(5, 3, 100, opts)
  defp build_tree(1_000, opts), do: build_balanced_tree(10, 9, 1_000, opts)

  defp build_balanced_tree(section_count, groups_per_section, total_nodes, opts) do
    memoize = Map.get(opts, :memoize, false)
    variant = Map.get(opts, :variant, :a)
    color_toggle = Map.get(opts, :color_toggle, false)
    target_memo_ver = Map.get(opts, :target_memo_ver, 0)

    total_groups = section_count * groups_per_section
    total_leaves = total_nodes - 1 - section_count - total_groups
    base_leaves = div(total_leaves, total_groups)
    extra_leaves = rem(total_leaves, total_groups)

    sections =
      for s <- 0..(section_count - 1) do
        groups =
          for g <- 0..(groups_per_section - 1) do
            group_idx = s * groups_per_section + g
            leaf_count = base_leaves + if(group_idx < extra_leaves, do: 1, else: 0)

            leaves =
              for l <- 0..(leaf_count - 1) do
                is_target = s == 0 and g == 0 and l == 0

                {content, color, width} =
                  if is_target do
                    c =
                      if color_toggle,
                        do: {:rgba, 220, 40, 40, 255},
                        else: {:rgba, 20, 20, 20, 255}

                    case variant do
                      :a -> {"Item 0-0-0", c, 120}
                      :b -> {"Updated Item 0-0-0 (long)", c, 180}
                    end
                  else
                    {"Item #{s}-#{g}-#{l}", {:rgba, 20, 20, 20, 255}, 120}
                  end

                Node.text(content,
                  key: {:leaf, s, g, l},
                  font_size: 14.0,
                  width: width,
                  height: 20,
                  color: color
                )
              end

            Node.view(
              [
                key: {:group, s, g},
                direction: :row,
                gap: 4,
                padding: 2
              ],
              leaves
            )
          end

        section_opts =
          [
            key: {:section, s},
            direction: :column,
            gap: 2,
            padding: 4
          ]
          |> maybe_put_memo(memoize, s, target_memo_ver)

        Node.view(section_opts, groups)
      end

    Node.window(
      [
        key: :root,
        title: "Phase 1 Bench",
        width: 1280,
        height: 800,
        direction: :column,
        padding: 8,
        gap: 4
      ],
      sections
    )
  end

  defp maybe_put_memo(opts, false, _s, _ver), do: opts
  defp maybe_put_memo(opts, true, 0, ver), do: Keyword.put(opts, :memo, {:sec, 0, ver})
  defp maybe_put_memo(opts, true, s, _ver), do: Keyword.put(opts, :memo, {:sec, s, :static})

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

    build_result(
      name,
      timings_us,
      mem_before,
      mem_after,
      Keyword.get(meta, :node_count),
      Keyword.get(meta, :budget_check, false)
    )
  end

  defp build_result(name, timings_us, mem_before, mem_after, node_count, budget_check) do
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
      iterations: count,
      avg_ms: avg_ms,
      min_ms: min_ms,
      p95_ms: p95_ms,
      ops_sec: ops_sec,
      mem_delta_kb: mem_delta_kb,
      node_count: node_count,
      budget_check: budget_check
    }
  end

  defp print_table(results) do
    header =
      String.pad_trailing("Benchmark", 42) <>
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
        String.pad_trailing(r.name, 42) <>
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
    IO.puts("1,000-Node Partial Update Budget Check (< #{@budget_ms} ms avg):")

    results
    |> Enum.filter(& &1.budget_check)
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

Vitro.Bench.Phase1.run()
