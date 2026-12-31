defmodule Vitro.RamAndStressTest do
  use ExUnit.Case, async: false

  alias Vitro.Async
  alias Vitro.Driver.MacOS.NIF
  alias Vitro.Driver.Memory
  alias Vitro.Node
  alias Vitro.Protocol
  alias Vitro.Protocol.Event
  alias Vitro.PubSub
  alias Vitro.Runtime
  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result
  alias Vitro.VirtualList

  defmodule VirtualScrollApp do
    use Vitro.App

    @impl true
    def init(_opts) do
      %{
        scroll_y: 0.0,
        source: {100_000, fn idx -> "Virtual row ##{idx}" end}
      }
    end

    @impl true
    def render(state) do
      Node.window([key: :win, title: "100k VirtualList", width: 800, height: 600], [
        VirtualList.render(
          state.source,
          [
            key: :vlist,
            item_height: 36.0,
            scroll_y: state.scroll_y,
            viewport_height: 600.0,
            overscan: 3,
            flex_grow: 1.0,
            on_scroll: :scrolled
          ],
          fn label, idx ->
            Node.view([key: {:row, idx}, direction: :row, height: 36.0], [
              Node.text(label, key: {:txt, idx})
            ])
          end
        )
      ])
    end

    @impl true
    def handle_event(:scrolled, %Event{data: %{scroll_y: sy}}, state) do
      %{state | scroll_y: sy}
    end

    def handle_event(_tag, _ev, state), do: state
  end

  defmodule StressComponent do
    use Vitro.Component

    @impl true
    def init(props) do
      if pid = props[:notify_pid] do
        send(pid, {:comp_started, props[:id], self()})
      end

      %{id: props[:id], count: 0}
    end

    @impl true
    def render(state, props) do
      Node.view([key: {:comp, props[:id]}, height: 24.0], [
        Node.text("C#{props[:id]}:#{state.count}", key: {:comp_txt, props[:id]})
      ])
    end

    @impl true
    def handle_event(:inc, _ev, state) do
      %{state | count: state.count + 1}
    end

    def handle_event(_tag, _ev, state), do: state

    @impl true
    def handle_info({:set_count, n}, state) do
      %{state | count: n}
    end

    def handle_info(_msg, state), do: state
  end

  defmodule HeavyOtpApp do
    use Vitro.App

    @impl true
    def init(opts) do
      %{
        count: Keyword.get(opts, :count, 30),
        notify_pid: Keyword.fetch!(opts, :notify_pid),
        pubsub_hits: 0
      }
    end

    @impl true
    def render(state) do
      children =
        for id <- 1..state.count do
          Node.component(StressComponent, id, %{id: id, notify_pid: state.notify_pid})
        end

      Node.window([key: :heavy_win, title: "Heavy OTP", width: 800, height: 600], [
        Node.text("PubSub: #{state.pubsub_hits}", key: :pubsub_counter) | children
      ])
    end

    @impl true
    def handle_info({:pubsub_msg, _n}, state) do
      %{state | pubsub_hits: state.pubsub_hits + 1}
    end

    def handle_info(_msg, state), do: state
  end

  defp gc_all do
    Enum.each(Process.list(), fn pid ->
      :erlang.garbage_collect(pid)
    end)

    :erlang.garbage_collect()
  end

  defp find_scroll_view_id(driver) do
    driver
    |> Memory.snapshot()
    |> Map.fetch!(:nodes)
    |> Enum.find_value(fn {id, node} ->
      if node.primitive == :scroll_view, do: id
    end)
  end

  describe "RAM and demanding-process regression suite" do
    test "100,000-item VirtualList scroll memory, < 60 node bound, < 5.0 ms avg frame, zero leaks" do
      gc_all()
      procs_before = length(Process.list())
      ets_before = length(:ets.all())

      cache = start_supervised!(Cache)
      driver = start_supervised!({Memory, text_cache: cache})

      runtime =
        start_supervised!(
          {Runtime,
           app: VirtualScrollApp, driver: driver, text_cache: cache, viewport: {800.0, 600.0}}
        )

      assert Memory.node_count(driver) < 60
      sv_id = find_scroll_view_id(driver)
      assert is_integer(sv_id)

      max_scroll_y = 100_000 * 36.0 - 600.0

      frame_times_us =
        for i <- 1..50 do
          sy = Float.round(max_scroll_y * (i / 50.0), 1)
          t0 = System.monotonic_time(:microsecond)

          :ok =
            Memory.simulate_event(driver, %Event{
              type: :scroll,
              node_id: sv_id,
              data: %{scroll_x: 0.0, scroll_y: sy}
            })

          # Sync runtime mailbox so layout + driver batch commit completes
          _ = Runtime.render_count(runtime)
          dt_us = System.monotonic_time(:microsecond) - t0

          assert Memory.node_count(driver) < 60
          dt_us
        end

      avg_ms = Enum.sum(frame_times_us) / length(frame_times_us) / 1_000.0
      assert avg_ms < 5.0, "expected avg scroll frame < 5.0 ms, got #{Float.round(avg_ms, 3)} ms"

      :ok = stop_supervised(Runtime)
      :ok = stop_supervised(Memory)
      :ok = stop_supervised(Cache)
      gc_all()

      assert length(Process.list()) <= procs_before + 2
      assert length(:ets.all()) <= ets_before
    end

    test "heavy concurrent OTP stress: 30 components + 300 Async tasks + PubSub burst + 15 crashes" do
      gc_all()
      procs_before = length(Process.list())
      ets_before = length(:ets.all())
      mem_before = :erlang.memory(:total)

      pubsub = :"stress_pubsub_#{System.unique_integer([:positive])}"
      _pubsub_pid = start_supervised!({PubSub, name: pubsub})
      async_pid = start_supervised!(Async)
      driver = start_supervised!(Memory)

      runtime =
        start_supervised!(
          {Runtime, app: HeavyOtpApp, app_opts: [count: 30, notify_pid: self()], driver: driver}
        )

      # Wait for all 30 supervised components to report ready
      comp_pids =
        Map.new(1..30, fn _ ->
          assert_receive {:comp_started, id, pid}, 2_000
          {id, pid}
        end)

      assert map_size(comp_pids) == 30
      _ = Runtime.render_count(runtime)

      # Subscribe runtime and self to PubSub burst
      :ok = PubSub.subscribe(pubsub, :burst)

      # 1) Launch 300 Async tasks across 30 keys (10 per key, rapid superseding)
      latest_tokens =
        for key <- 1..30, into: %{} do
          tokens =
            for seq <- 1..10 do
              {:ok, tok} =
                Async.run(async_pid, {:job, key}, self(), fn ->
                  if seq < 10, do: Process.sleep(15)
                  {:done, key, seq}
                end)

              tok
            end

          {key, List.last(tokens)}
        end

      # 2) PubSub burst (300 messages)
      for n <- 1..300 do
        :ok = PubSub.broadcast(pubsub, :burst, {:pubsub_msg, n})
        send(runtime, {:pubsub_msg, n})
      end

      # 3) Crash 15 ComponentServers concurrently and verify all 15 recover
      for id <- 1..15 do
        Process.exit(Map.fetch!(comp_pids, id), :kill)
      end

      recovered_pids =
        Map.new(1..15, fn _ ->
          assert_receive {:comp_started, id, new_pid}, 2_000
          assert new_pid != Map.fetch!(comp_pids, id)
          {id, new_pid}
        end)

      assert map_size(recovered_pids) == 15

      # Verify only the 30 latest Async tokens deliver results (stale tokens suppressed)
      received_async =
        for _ <- 1..30, into: %{} do
          assert_receive {:vitro_async, {:job, key}, tok, {:ok, {:done, key, 10}}}, 2_000
          {key, tok}
        end

      assert received_async == latest_tokens
      refute_receive {:vitro_async, _, _, _}, 80

      # Drain our own PubSub mailbox cleanly
      for _ <- 1..300 do
        assert_receive {:pubsub_msg, _}, 1_000
      end

      assert Process.alive?(runtime)
      assert Runtime.app_state(runtime).pubsub_hits == 300

      for id <- 1..15 do
        expected_pid = Map.fetch!(recovered_pids, id)
        assert {:ok, ^expected_pid} = Runtime.component_pid(runtime, id)
      end

      :ok = PubSub.unsubscribe(pubsub, :burst)
      :ok = stop_supervised(Runtime)
      :ok = stop_supervised(Memory)
      :ok = stop_supervised(Async)
      :ok = stop_supervised(pubsub)
      gc_all()

      procs_after = length(Process.list())
      ets_after = length(:ets.all())
      mem_after = :erlang.memory(:total)

      assert abs(procs_after - procs_before) <= 2
      assert ets_after <= ets_before
      assert mem_after - mem_before < 15 * 1024 * 1024
    end

    test "sustained Protocol + CoreText NIF load: 2,000 calls across 20 concurrent tasks" do
      gc_all()
      mem_before = :erlang.memory(:total)

      queries = [
        Query.new(text: "Sustained CoreText NIF load test", font_size: 14.0),
        Query.new(text: "Line 1\nLine 2 wrapping check", font_size: 16.0, max_width: 120.0)
      ]

      ops = [
        {:create_node, 1, :window},
        {:update_props, 1, %{title: "Stress", width: 800, height: 600}},
        {:set_frame, 1, 0.0, 0.0, 800.0, 600.0},
        {:commit_batch, 1}
      ]

      nif_loaded? = NIF.loaded?()
      measurer = if nif_loaded?, do: NIF, else: Vitro.TextMetrics.MonospaceMeasurer

      tasks =
        for task_idx <- 1..20 do
          Task.async(fn ->
            for iter <- 1..100 do
              bin = Protocol.encode_batch!(ops)
              if nif_loaded?, do: assert(:ok = NIF.validate_batch(bin))
              assert {:ok, decoded} = Protocol.decode_batch(bin)
              assert length(decoded) == 4

              assert [%Result{} = r1, %Result{} = r2] = measurer.measure_batch(queries)
              assert r1.width > 0.0
              assert r2.line_count >= 2
              {task_idx, iter}
            end

            :ok
          end)
        end

      assert Enum.all?(Task.await_many(tasks, 15_000), &(&1 == :ok))

      gc_all()
      mem_after = :erlang.memory(:total)
      assert mem_after - mem_before < 15 * 1024 * 1024
    end
  end
end
