defmodule Vitro.Bench.RamAndStress do
  @moduledoc false

  alias Vitro.Async
  alias Vitro.Driver.Memory
  alias Vitro.Node
  alias Vitro.Protocol.Event
  alias Vitro.PubSub
  alias Vitro.Runtime
  alias Vitro.TextMetrics.Cache
  alias Vitro.VirtualList

  @mb 1_048_576.0
  @kb 1_024.0

  # --- Benchmark Apps & Components ---

  defmodule VirtualListStressApp do
    use Vitro.App

    @impl true
    def init(_opts) do
      fetch_fn = fn idx ->
        %{
          id: idx,
          title: "Virtual Item ##{idx}",
          detail: "Row payload bucket=#{rem(idx, 97)} hash=#{:erlang.phash2(idx, 10_000)}"
        }
      end

      %{
        items: {100_000, fetch_fn},
        scroll_y: 0.0
      }
    end

    @impl true
    def render(state) do
      list_node =
        VirtualList.render(
          state.items,
          [
            key: :massive_list,
            item_height: 40.0,
            scroll_y: state.scroll_y,
            viewport_height: 600.0,
            overscan: 4,
            flex_grow: 1.0,
            width: {:percent, 100.0},
            on_scroll: :scrolled
          ],
          fn item, _idx ->
            Node.view(
              [
                key: {:row, item.id},
                direction: :row,
                height: 36.0,
                padding: {0.0, 12.0},
                gap: 12.0,
                align: :center,
                background_color: {:rgba, 24, 32, 48, 255}
              ],
              [
                Node.text(item.title,
                  key: {:row_title, item.id},
                  font_size: 13.0,
                  width: 200.0,
                  color: {:rgba, 240, 244, 248, 255}
                ),
                Node.text(item.detail,
                  key: {:row_detail, item.id},
                  font_size: 12.0,
                  flex_grow: 1.0,
                  color: {:rgba, 148, 163, 184, 255}
                )
              ]
            )
          end
        )

      Node.window(
        [
          key: :vl_root,
          title: "100k VirtualList Stress",
          width: 960.0,
          height: 600.0,
          direction: :column
        ],
        [list_node]
      )
    end

    @impl true
    def handle_event(:scrolled, %{data: %{scroll_y: sy}}, state) when is_number(sy) do
      %{state | scroll_y: sy * 1.0}
    end

    def handle_event(_tag, _ev, state), do: state
  end

  defmodule WorkerComponent do
    use Vitro.Component

    @impl true
    def init(props) do
      if pubsub = props[:pubsub] do
        PubSub.subscribe(pubsub, {:group, rem(props[:idx], 10)})
        PubSub.subscribe(pubsub, :global_tick)
      end

      if notify_pid = props[:notify_pid] do
        send(notify_pid, {:comp_started, props[:id], self()})
      end

      %{
        id: props[:id],
        idx: props[:idx],
        msg_count: 0,
        last_seq: 0
      }
    end

    @impl true
    def render(state, props) do
      Node.view([key: {:worker_box, props[:id]}, height: 24.0, direction: :row], [
        Node.text("Worker #{props[:idx]}: msgs=#{state.msg_count} seq=#{state.last_seq}",
          key: {:worker_text, props[:id]},
          font_size: 12.0
        )
      ])
    end

    @impl true
    def handle_info({:pubsub_msg, seq}, state) do
      %{state | msg_count: state.msg_count + 1, last_seq: seq}
    end

    def handle_info(_msg, state), do: state
  end

  defmodule HeavyOtpApp do
    use Vitro.App

    @impl true
    def init(opts) do
      %{
        notify_pid: Keyword.fetch!(opts, :notify_pid),
        pubsub: Keyword.fetch!(opts, :pubsub),
        component_count: Keyword.get(opts, :component_count, 50),
        ui_ticks: 0,
        async_ok: 0,
        async_err: 0,
        latest_tokens: %{},
        stale_violations: 0
      }
    end

    @impl true
    def render(state) do
      children =
        for idx <- 1..state.component_count do
          Node.component(WorkerComponent, {:worker, idx}, %{
            id: {:worker, idx},
            idx: idx,
            pubsub: state.pubsub,
            notify_pid: state.notify_pid
          })
        end

      header =
        Node.view([key: :otp_header, height: 36.0, on_click: :ui_tick], [
          Node.text("UI Ticks: #{state.ui_ticks} | Async OK: #{state.async_ok}",
            key: :otp_status,
            font_size: 14.0
          )
        ])

      Node.window(
        [
          key: :otp_win,
          title: "Heavy OTP Stress",
          width: 960.0,
          height: 640.0,
          direction: :column
        ],
        [header | children]
      )
    end

    @impl true
    def handle_event(:ui_tick, _ev, state) do
      %{state | ui_ticks: state.ui_ticks + 1}
    end

    def handle_event(_tag, _ev, state), do: state

    @impl true
    def handle_info({:vitro_async, key, token, {:ok, outcome}}, state) do
      prev = Map.get(state.latest_tokens, key, 0)

      stale? = token <= prev or outcome == :stale

      %{
        state
        | async_ok: state.async_ok + 1,
          latest_tokens: Map.put(state.latest_tokens, key, max(prev, token)),
          stale_violations: state.stale_violations + if(stale?, do: 1, else: 0)
      }
    end

    def handle_info({:vitro_async, _key, _token, {:error, _reason}}, state) do
      %{state | async_err: state.async_err + 1}
    end

    def handle_info(_msg, state), do: state
  end

  # --- Entrypoint ---

  def run do
    IO.puts("\n=== Vitro Comprehensive RAM & Stress Benchmark ===")
    IO.puts("Elixir #{System.version()} | OTP #{:erlang.system_info(:otp_release)}")
    IO.puts("PID: #{System.pid()} | Schedulers: #{:erlang.system_info(:schedulers_online)}\n")

    s1 = bench_native_binary_footprint()
    s2 = bench_baseline_memory()
    s3 = bench_virtual_list_100k()
    s4 = bench_heavy_concurrent_otp()
    s5 = bench_vitro_showcase_heavy()

    print_markdown_summary(s1, s2, s3, s4, s5)
  end

  # --- Scenario 1: Native Binary Footprint ---

  defp bench_native_binary_footprint do
    root = Path.expand("..", __DIR__)

    candidates = [
      {"priv/vitro_macos_nif.so", Path.join(root, "priv/vitro_macos_nif.so")},
      {"priv/vitro_macos_host", Path.join(root, "priv/vitro_macos_host")},
      {"c_src/ios/build/libvitro_ios.a", Path.join(root, "c_src/ios/build/libvitro_ios.a")},
      {"priv/libvitro_ios.a", Path.join(root, "priv/libvitro_ios.a")}
    ]

    files =
      Enum.map(candidates, fn {label, path} ->
        case File.stat(path) do
          {:ok, %File.Stat{size: bytes}} ->
            %{label: label, exists: true, bytes: bytes, kb: bytes / @kb}

          {:error, _} ->
            %{label: label, exists: false, bytes: 0, kb: nil}
        end
      end)

    %{files: files}
  end

  # --- Scenario 2: Baseline BEAM + Vitro Memory ---

  defp bench_baseline_memory do
    full_gc()
    mem = :erlang.memory()

    %{
      os_rss_mb: os_rss_mb(),
      total_mb: Keyword.fetch!(mem, :total) / @mb,
      processes_mb: Keyword.fetch!(mem, :processes) / @mb,
      binary_mb: Keyword.fetch!(mem, :binary) / @mb,
      ets_mb: Keyword.fetch!(mem, :ets) / @mb,
      process_count: length(Process.list()),
      ets_count: length(:ets.all())
    }
  end

  # --- Scenario 3: Massive 100,000-Item VirtualList Scroll Stress ---

  defp bench_virtual_list_100k do
    full_gc()
    procs_before = length(Process.list())
    ets_before = length(:ets.all())
    ram_before_mb = erlang_total_mb()

    {:ok, cache} = Cache.start_link(max_entries: 2_048)
    {:ok, driver} = Memory.start_link(text_cache: cache)

    {:ok, runtime} =
      Runtime.start_link(
        app: VirtualListStressApp,
        driver: driver,
        text_cache: cache,
        viewport: {960.0, 600.0},
        frame_interval_ms: 0
      )

    try do
      scroll_view_id = find_node_id_by_primitive(driver, :scroll_view)
      true = is_integer(scroll_view_id)

      max_scroll = 100_000 * 40.0 - 600.0

      # Warmup 5 scrolls
      for i <- 1..5 do
        sy = rem(i * 791_917, trunc(max_scroll)) * 1.0
        dispatch_scroll(driver, runtime, scroll_view_id, sy)
      end

      initial_nodes = Memory.node_count(driver)
      initial_peak = :erlang.memory(:total)

      # 100 rapid scroll events spanning the full 0..100,000 item range
      scroll_targets =
        for i <- 0..99 do
          case rem(i, 4) do
            0 -> i / 99.0 * max_scroll
            1 -> max_scroll - i / 99.0 * max_scroll
            2 -> rem(i * 131_071, trunc(max_scroll)) * 1.0
            3 -> min(max_scroll, i * 40_000.0)
          end
        end

      {timings_rev, max_nodes, peak_bytes} =
        Enum.reduce(scroll_targets, {[], initial_nodes, initial_peak}, fn sy,
                                                                          {times, max_n, peak_b} ->
          t0 = System.monotonic_time(:microsecond)
          dispatch_scroll(driver, runtime, scroll_view_id, sy)
          t1 = System.monotonic_time(:microsecond)

          n_count = Memory.node_count(driver)
          cur_mem = :erlang.memory(:total)
          {[t1 - t0 | times], max(max_n, n_count), max(peak_b, cur_mem)}
        end)

      stats = latency_stats(Enum.reverse(timings_rev))

      stop_and_wait([runtime, driver, cache])
      full_gc()

      ram_post_gc_mb = erlang_total_mb()
      procs_after = length(Process.list())
      ets_after = length(:ets.all())

      %{
        avg_ms: stats.avg_ms,
        p95_ms: stats.p95_ms,
        max_mounted_nodes: max_nodes,
        ram_before_mb: ram_before_mb,
        ram_peak_mb: peak_bytes / @mb,
        ram_post_gc_mb: ram_post_gc_mb,
        procs_delta: procs_after - procs_before,
        ets_delta: ets_after - ets_before
      }
    after
      safe_stop([runtime, driver, cache])
    end
  end

  # --- Scenario 4: Heavy Concurrent OTP Workload ---

  defp bench_heavy_concurrent_otp do
    full_gc()
    procs_before = length(Process.list())
    ets_before = length(:ets.all())
    ram_before_mb = erlang_total_mb()

    pubsub_name = :"vitro_bench_pubsub_#{System.unique_integer([:positive])}"
    {:ok, pubsub} = PubSub.start_link(name: pubsub_name)
    {:ok, async} = Async.start_link()
    {:ok, cache} = Cache.start_link(max_entries: 1_024)
    {:ok, driver} = Memory.start_link(text_cache: cache)

    {:ok, runtime} =
      Runtime.start_link(
        app: HeavyOtpApp,
        app_opts: [notify_pid: self(), pubsub: pubsub_name, component_count: 50],
        driver: driver,
        text_cache: cache,
        viewport: {960.0, 640.0},
        frame_interval_ms: 8
      )

    try do
      # Confirm all 50 supervised ComponentServers mounted
      for _ <- 1..50 do
        receive do
          {:comp_started, _id, _pid} -> :ok
        after
          5_000 -> raise "timeout waiting for initial 50 ComponentServers"
        end
      end

      :ok = Runtime.flush(runtime)
      header_node_id = find_node_id_by_prop(driver, :content, "UI Ticks: 0 | Async OK: 0")
      true = is_integer(header_node_id)

      t_start = System.monotonic_time(:microsecond)
      peak_ref = :atomics.new(1, signed: false)
      :atomics.put(peak_ref, 1, :erlang.memory(:total))

      # Concurrent workload 1: 500 Vitro.Async tasks (150 superseded pairs = 300 + 200 unique = 500)
      async_task =
        Task.async(fn ->
          for k <- 1..150 do
            {:ok, _t1} =
              Async.run(async, {:superseded, k}, runtime, fn ->
                Process.sleep(15)
                :stale
              end)

            {:ok, _t2} =
              Async.run(async, {:superseded, k}, runtime, fn ->
                {:fresh, k}
              end)
          end

          for k <- 1..200 do
            {:ok, _t} =
              Async.run(async, {:unique, k}, runtime, fn ->
                :erlang.phash2({:work, k})
              end)
          end

          :ok
        end)

      # Concurrent workload 2: 500 Vitro.PubSub broadcasts
      pubsub_task =
        Task.async(fn ->
          for seq <- 1..500 do
            PubSub.broadcast(pubsub_name, {:group, rem(seq, 10)}, {:pubsub_msg, seq})
            if rem(seq, 50) == 0, do: Process.sleep(1)
          end

          :ok
        end)

      # Concurrent workload 3: Kill 20 ComponentServers under load & verify recovery
      crash_caller = self()

      crash_task =
        Task.async(fn ->
          for idx <- 1..20 do
            {:ok, old_pid} = Runtime.component_pid(runtime, {:worker, idx})
            Process.exit(old_pid, :kill)
            send(crash_caller, {:killed, idx, old_pid})
            Process.sleep(2)
          end

          :ok
        end)

      # Concurrent workload 4: UI frame loop keeping UI responsive during burst
      ui_timings =
        for _step <- 1..50 do
          t0 = System.monotonic_time(:microsecond)

          :ok =
            Memory.simulate_event(driver, %Event{
              type: :pointer_down,
              node_id: header_node_id,
              data: %{x: 10.0, y: 10.0, button: 1, modifiers: 0}
            })

          :ok = Runtime.flush(runtime)
          t1 = System.monotonic_time(:microsecond)
          sample_peak(peak_ref)
          Process.sleep(1)
          t1 - t0
        end

      :ok = Task.await(async_task, 10_000)
      :ok = Task.await(pubsub_task, 10_000)
      :ok = Task.await(crash_task, 10_000)

      # Drain crash/restart notifications for the 20 killed components
      for _ <- 1..20 do
        receive do
          {:killed, idx, old_pid} ->
            await_component_restart(idx, old_pid)
        after
          5_000 -> raise "missing killed tracker message"
        end
      end

      # Wait for all 350 winning Async tasks (150 superseded winners + 200 unique) to reach app
      await_async_completion(runtime, 350, peak_ref)
      :ok = Runtime.flush(runtime)
      sample_peak(peak_ref)

      t_end = System.monotonic_time(:microsecond)
      elapsed_ms = (t_end - t_start) / 1_000.0

      app_state = Runtime.app_state(runtime)
      true = app_state.stale_violations == 0
      true = app_state.ui_ticks == 50
      true = Process.alive?(runtime)

      for idx <- 1..50 do
        {:ok, pid} = Runtime.component_pid(runtime, {:worker, idx})
        true = Process.alive?(pid)
      end

      ui_stats = latency_stats(ui_timings)
      peak_bytes = :atomics.get(peak_ref, 1)

      # Clean shutdown of all scenario processes
      component_pids =
        for idx <- 1..50,
            {:ok, pid} <- [Runtime.component_pid(runtime, {:worker, idx})],
            do: pid

      stop_and_wait([runtime, driver, cache, async, pubsub] ++ component_pids)
      full_gc()

      ram_post_gc_mb = erlang_total_mb()
      procs_after = length(Process.list())
      ets_after = length(:ets.all())

      %{
        elapsed_ms: elapsed_ms,
        ui_avg_ms: ui_stats.avg_ms,
        ui_p95_ms: ui_stats.p95_ms,
        ram_before_mb: ram_before_mb,
        ram_peak_mb: peak_bytes / @mb,
        ram_post_gc_mb: ram_post_gc_mb,
        procs_delta: procs_after - procs_before,
        ets_delta: ets_after - ets_before,
        async_ok: app_state.async_ok,
        stale_violations: app_state.stale_violations
      }
    after
      safe_stop([runtime, driver, cache, async, pubsub])
    end
  end

  # --- Scenario 5: Real App (VitroShowcaseApp) 4-Tab Stress ---

  defp bench_vitro_showcase_heavy do
    root = Path.expand("..", __DIR__)
    showcase_path = Path.join(root, "examples/vitro_showcase.exs")
    unless Code.ensure_loaded?(VitroShowcaseApp), do: Code.require_file(showcase_path)

    dets_path =
      Path.join(
        System.tmp_dir!(),
        "vitro_showcase_bench_#{System.unique_integer([:positive])}.dets"
      )

    File.rm(dets_path)
    full_gc()
    ram_before_mb = erlang_total_mb()

    {:ok, cache} = Cache.start_link(max_entries: 4_096)
    {:ok, driver} = Memory.start_link(text_cache: cache)

    {:ok, runtime} =
      Runtime.start_link(
        app: VitroShowcaseApp,
        app_opts: [store_path: dets_path, auto_refresh: false, viewport: {1120.0, 720.0}],
        driver: driver,
        text_cache: cache,
        viewport: {1120.0, 720.0},
        frame_interval_ms: 0
      )

    initial_state = Runtime.app_state(runtime)
    store_pid = initial_state.store
    telemetry_handler_id = initial_state.telemetry_handler_id

    try do
      :ok = Runtime.flush(runtime)
      peak_bytes = :erlang.memory(:total)
      initial_nodes = Memory.node_count(driver)

      # Execute 100 realistic UI interactions across all 4 tabs:
      # Live Canvas + 100k DataTable + Form/Pickers/RichText + OTP Lab
      {timings_rev, max_nodes, peak_bytes} =
        Enum.reduce(1..100, {[], initial_nodes, peak_bytes}, fn step, {times, max_n, peak_b} ->
          t0 = System.monotonic_time(:microsecond)
          perform_showcase_interaction(driver, runtime, step)
          :ok = Runtime.flush(runtime)
          t1 = System.monotonic_time(:microsecond)

          n_count = Memory.node_count(driver)
          cur_mem = :erlang.memory(:total)
          {[t1 - t0 | times], max(max_n, n_count), max(peak_b, cur_mem)}
        end)

      final_nodes = Memory.node_count(driver)
      final_app_state = Runtime.app_state(runtime)
      true = final_app_state.gc_count >= 10
      true = final_app_state.crash_recoveries >= 1
      true = final_app_state.rich_link_clicks >= 10
      true = final_app_state.form_submitted != nil
      :live = final_app_state.active_tab
      stats = latency_stats(Enum.reverse(timings_rev))

      worker_pids =
        case Runtime.component_pid(runtime, :resilient_worker) do
          {:ok, pid} -> [pid]
          _ -> []
        end

      _ = Vitro.Telemetry.detach(telemetry_handler_id)
      stop_and_wait([runtime, store_pid, driver, cache] ++ worker_pids)
      File.rm(dets_path)
      full_gc()

      ram_post_gc_mb = erlang_total_mb()
      os_rss_after_mb = os_rss_mb()

      %{
        avg_ms: stats.avg_ms,
        p95_ms: stats.p95_ms,
        final_mounted_nodes: final_nodes,
        max_mounted_nodes: max_nodes,
        ram_before_mb: ram_before_mb,
        ram_peak_mb: peak_bytes / @mb,
        ram_post_gc_mb: ram_post_gc_mb,
        os_rss_mb: os_rss_after_mb
      }
    after
      _ = Vitro.Telemetry.detach(telemetry_handler_id)
      safe_stop([runtime, store_pid, driver, cache])
      File.rm(dets_path)
    end
  end

  defp perform_showcase_interaction(driver, runtime, step) do
    case rem(step, 10) do
      1 ->
        # Tab 1 (Live Canvas): switch to Live Telemetry and push a 1s BEAM sample tick
        click_text(driver, "Live Telemetry")
        :ok = Runtime.flush(runtime)
        :ok = Runtime.send_app_message(runtime, :tick)

      2 ->
        # Tab 1 (Live Canvas): run garbage collection button (animate_ms: 120)
        click_text(driver, "Run Garbage Collect")

      3 ->
        # Tab 2 (100k DataTable): switch tab and sort by Latency
        click_text(driver, "100k Dataset")
        :ok = Runtime.flush(runtime)
        click_text(driver, "Latency (ms)")

      4 ->
        # Tab 2 (100k DataTable): scroll deep across 100,000 virtualized rows
        scroll_y = rem(step * 43_217, 3_300_000) * 1.0
        scroll_first_list(driver, scroll_y)

      5 ->
        # Tab 2 (100k DataTable): filter dataset & restore full 100k view on alternating cycles
        query = if rem(div(step, 10), 2) == 0, do: "canvas", else: ""
        change_first_input(driver, query)

      6 ->
        # Tab 3 (Form + Pickers + RichText): switch tab and validate/submit form
        click_text(driver, "Forms & Controls")
        :ok = Runtime.flush(runtime)
        click_text(driver, "Validate & Submit")

      7 ->
        # Tab 3 (Form + Pickers + RichText): click RichText interactive link
        click_text(driver, "Inspect Live Link")

      8 ->
        # Tab 4 (OTP Lab): switch tab and increment supervised ResilientWorker component
        click_text(driver, "OTP & Store")
        :ok = Runtime.flush(runtime)
        click_text(driver, "+1 Worker")

      9 ->
        # Tab 4 (OTP Lab): test OTP crash recovery on first cycle, persist DETS scratchpad on others
        if step <= 20 do
          prev_recoveries = Runtime.app_state(runtime).crash_recoveries
          click_text(driver, "Kill Component (Test OTP)")
          await_showcase_recovery(runtime, prev_recoveries + 1)
        else
          change_first_input(driver, "Vitro Showcase step #{step}")
          :ok = Runtime.flush(runtime)
          click_text(driver, "Save to DETS")
        end

      0 ->
        # Return to Live Telemetry tab
        click_text(driver, "Live Telemetry")
    end
  end

  defp await_showcase_recovery(runtime, target_count) do
    deadline = System.monotonic_time(:millisecond) + 2_000
    do_await_showcase_recovery(runtime, target_count, deadline)
  end

  defp do_await_showcase_recovery(runtime, target_count, deadline) do
    :ok = Runtime.flush(runtime)

    if Runtime.app_state(runtime).crash_recoveries >= target_count do
      :ok
    else
      if System.monotonic_time(:millisecond) >= deadline do
        raise "timeout waiting for VitroShowcaseApp.ResilientWorker OTP recovery"
      end

      Process.sleep(5)
      do_await_showcase_recovery(runtime, target_count, deadline)
    end
  end

  defp change_first_input(driver, text) do
    case find_node_id_by_primitive(driver, :text_input) do
      nil ->
        :ok

      input_id ->
        :ok =
          Memory.simulate_event(driver, %Event{
            type: :text_change,
            node_id: input_id,
            data: %{text: text}
          })
    end
  end

  # --- Helpers ---

  defp dispatch_scroll(driver, runtime, scroll_view_id, scroll_y) do
    :ok =
      Memory.simulate_event(driver, %Event{
        type: :scroll,
        node_id: scroll_view_id,
        data: %{scroll_x: 0.0, scroll_y: scroll_y}
      })

    :ok = Runtime.flush(runtime)
  end

  defp click_text(driver, label) do
    case find_node_id_by_prop(driver, :content, label) do
      nil ->
        :ok

      node_id ->
        :ok =
          Memory.simulate_event(driver, %Event{
            type: :pointer_down,
            node_id: node_id,
            data: %{x: 4.0, y: 4.0, button: 1, modifiers: 0}
          })
    end
  end

  defp scroll_first_list(driver, scroll_y) do
    case find_node_id_by_primitive(driver, :scroll_view) do
      nil ->
        :ok

      sv_id ->
        :ok =
          Memory.simulate_event(driver, %Event{
            type: :scroll,
            node_id: sv_id,
            data: %{scroll_x: 0.0, scroll_y: scroll_y}
          })
    end
  end

  defp find_node_id_by_prop(driver, key, value) do
    driver
    |> Memory.snapshot()
    |> Map.fetch!(:nodes)
    |> Enum.find_value(fn {id, node} ->
      if Map.get(node.props, key) == value, do: id
    end)
  end

  defp find_node_id_by_primitive(driver, primitive) do
    driver
    |> Memory.snapshot()
    |> Map.fetch!(:nodes)
    |> Enum.find_value(fn {id, node} ->
      if node.primitive == primitive, do: id
    end)
  end

  defp await_component_restart(idx, old_pid) do
    receive do
      {:comp_started, {:worker, ^idx}, new_pid} when new_pid != old_pid ->
        :ok
    after
      5_000 -> raise "timeout waiting for ComponentServer {:worker, #{idx}} restart"
    end
  end

  defp await_async_completion(runtime, expected_count, peak_ref) do
    deadline = System.monotonic_time(:millisecond) + 10_000
    do_await_async(runtime, expected_count, peak_ref, deadline)
  end

  defp do_await_async(runtime, expected_count, peak_ref, deadline) do
    sample_peak(peak_ref)
    state = Runtime.app_state(runtime)

    if state.async_ok + state.async_err >= expected_count do
      :ok
    else
      if System.monotonic_time(:millisecond) >= deadline do
        raise "timeout waiting for async tasks: got #{state.async_ok + state.async_err}/#{expected_count}"
      end

      Process.sleep(5)
      do_await_async(runtime, expected_count, peak_ref, deadline)
    end
  end

  defp sample_peak(peak_ref) do
    cur = :erlang.memory(:total)
    prev = :atomics.get(peak_ref, 1)

    if cur > prev do
      _ = :atomics.compare_exchange(peak_ref, 1, prev, cur)
    end
  end

  defp full_gc do
    Enum.each(Process.list(), &:erlang.garbage_collect/1)
    :erlang.garbage_collect()
    Enum.each(Process.list(), &:erlang.garbage_collect/1)
  end

  defp stop_and_wait(pids) do
    refs =
      for pid <- Enum.uniq(pids), is_pid(pid), Process.alive?(pid) do
        ref = Process.monitor(pid)

        try do
          GenServer.stop(pid, :normal, 10_000)
        catch
          :exit, _ -> :ok
        end

        {pid, ref}
      end

    for {pid, ref} <- refs do
      receive do
        {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
      after
        5_000 ->
          Process.demonitor(ref, [:flush])
      end
    end

    :ok
  end

  defp safe_stop(pids) do
    for pid <- Enum.uniq(pids), is_pid(pid), Process.alive?(pid) do
      try do
        GenServer.stop(pid, :normal, 5_000)
      catch
        :exit, _ -> :ok
      end
    end

    :ok
  end

  defp erlang_total_mb do
    :erlang.memory(:total) / @mb
  end

  defp os_rss_mb do
    {output, 0} = System.cmd("ps", ["-o", "rss=", "-p", System.pid()])

    output
    |> String.trim()
    |> String.to_integer()
    |> Kernel./(@kb)
  end

  defp latency_stats(timings_us) do
    sorted = Enum.sort(timings_us)
    count = length(sorted)
    avg_us = Enum.sum(sorted) / count
    p95_idx = min(count - 1, max(0, ceil(count * 0.95) - 1))
    p95_us = Enum.at(sorted, p95_idx)

    %{
      count: count,
      avg_ms: avg_us / 1_000.0,
      p95_ms: p95_us / 1_000.0,
      min_ms: List.first(sorted) / 1_000.0,
      max_ms: List.last(sorted) / 1_000.0
    }
  end

  # --- Markdown Summary Printer ---

  defp print_markdown_summary(s1, s2, s3, s4, s5) do
    IO.puts("### 1. Native Binary Footprint")
    IO.puts("| Artifact | Status | Size (KB) | Size (Bytes) |")
    IO.puts("| --- | --- | ---: | ---: |")

    Enum.each(s1.files, fn f ->
      if f.exists do
        IO.puts("| `#{f.label}` | present | #{fmt(f.kb, 2)} KB | #{f.bytes} |")
      else
        IO.puts("| `#{f.label}` | not built | N/A | 0 |")
      end
    end)

    IO.puts("")
    IO.puts("### 2. Baseline BEAM + Vitro Memory")
    IO.puts("| Metric | Measured Value |")
    IO.puts("| --- | ---: |")
    IO.puts("| OS RSS | #{fmt(s2.os_rss_mb, 2)} MB |")
    IO.puts("| BEAM Total (`:erlang.memory(:total)`) | #{fmt(s2.total_mb, 2)} MB |")
    IO.puts("| BEAM Processes (`:processes`) | #{fmt(s2.processes_mb, 2)} MB |")
    IO.puts("| BEAM Binary (`:binary`) | #{fmt(s2.binary_mb, 2)} MB |")
    IO.puts("| BEAM ETS (`:ets`) | #{fmt(s2.ets_mb, 2)} MB |")
    IO.puts("| Active Processes | #{s2.process_count} |")
    IO.puts("| ETS Tables | #{s2.ets_count} |")

    IO.puts("")
    IO.puts("### 3–5. Demanding Workload & Memory Summary")

    IO.puts(
      "| Scenario | Avg Frame (ms) | P95 Frame (ms) | Max Nodes | RAM Before / Peak / Post-GC (MB) | Proc / ETS Delta | Extra |"
    )

    IO.puts("| --- | ---: | ---: | ---: | ---: | ---: | --- |")

    IO.puts(
      "| 3. 100k VirtualList Scroll (100 jumps) | #{fmt(s3.avg_ms, 3)} | #{fmt(s3.p95_ms, 3)} | #{s3.max_mounted_nodes} | #{fmt(s3.ram_before_mb, 2)} / #{fmt(s3.ram_peak_mb, 2)} / #{fmt(s3.ram_post_gc_mb, 2)} | #{s3.procs_delta} / #{s3.ets_delta} | O(1) virtualization |"
    )

    IO.puts(
      "| 4. Heavy Concurrent OTP (50 comps, 500 async, 500 PubSub, 20 crashes) | #{fmt(s4.ui_avg_ms, 3)} | #{fmt(s4.ui_p95_ms, 3)} | n/a | #{fmt(s4.ram_before_mb, 2)} / #{fmt(s4.ram_peak_mb, 2)} / #{fmt(s4.ram_post_gc_mb, 2)} | #{s4.procs_delta} / #{s4.ets_delta} | Elapsed #{fmt(s4.elapsed_ms, 2)} ms, Async OK #{s4.async_ok}, Stale #{s4.stale_violations} |"
    )

    IO.puts(
      "| 5. VitroShowcaseApp 4-Tab Stress (Canvas, 100k DataTable, Form, OTP, 100 steps) | #{fmt(s5.avg_ms, 3)} | #{fmt(s5.p95_ms, 3)} | #{s5.max_mounted_nodes} (final #{s5.final_mounted_nodes}) | #{fmt(s5.ram_before_mb, 2)} / #{fmt(s5.ram_peak_mb, 2)} / #{fmt(s5.ram_post_gc_mb, 2)} | clean DETS | OS RSS #{fmt(s5.os_rss_mb, 2)} MB |"
    )

    IO.puts("")
  end

  defp fmt(val, decimals) when is_float(val) do
    :erlang.float_to_binary(val, decimals: decimals)
  end
end

Vitro.Bench.RamAndStress.run()
