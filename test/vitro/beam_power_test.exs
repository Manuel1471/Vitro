defmodule Vitro.BeamPowerTest do
  use ExUnit.Case, async: true

  alias Vitro.Accessibility
  alias Vitro.Async
  alias Vitro.DevTools.Inspector
  alias Vitro.DevTools.Profiler
  alias Vitro.Driver.Memory
  alias Vitro.Layout
  alias Vitro.Node
  alias Vitro.PubSub
  alias Vitro.Reconciler
  alias Vitro.Runtime
  alias Vitro.Store

  defmodule InspectorApp do
    use Vitro.App

    @impl true
    def init(_opts), do: %{n: 1}

    @impl true
    def render(state) do
      Node.window([title: "Inspect", width: 400, height: 300], [
        Node.text("Count #{state.n}", key: :txt)
      ])
    end
  end

  describe "Vitro.DevTools.Inspector and Profiler" do
    test "inspects reconciler/layout tree, ASCII format, runtime summary, and profiler metrics" do
      tree = Node.window([title: "Root", width: 300, height: 200], [Node.text("Hello")])
      {rstate, _ops, dirty, _} = Reconciler.reconcile(Reconciler.new(), tree)

      {lstate, _} =
        Layout.compute(Layout.new(), rstate.nodes, rstate.root_id,
          viewport: {300.0, 200.0},
          dirty_ids: dirty
        )

      inspected = Inspector.inspect_tree(rstate, lstate)
      assert inspected.id == 1
      assert inspected.type == :window
      assert length(inspected.children) == 1

      ascii = Inspector.format_tree(rstate, lstate)
      assert is_binary(ascii)
      assert ascii =~ "window"
      assert ascii =~ "text"

      {:ok, driver} = start_supervised(Memory)
      {:ok, runtime} = start_supervised({Runtime, app: InspectorApp, driver: driver})
      rt_info = Inspector.inspect_runtime(runtime)
      assert rt_info.render_count >= 1
      assert rt_info.memory_bytes > 0
      assert rt_info.component_count == 0

      {dur_us, :ok_val} = Profiler.measure(fn -> :ok_val end)
      assert is_integer(dur_us) and dur_us >= 0

      prof =
        Profiler.new(5)
        |> Profiler.record_frame(%{
          render_us: 100,
          reconcile_us: 100,
          layout_us: 200,
          encode_us: 50,
          driver_us: 50
        })
        |> Profiler.record_frame(%{
          render_us: 2000,
          reconcile_us: 2000,
          layout_us: 5000,
          encode_us: 500,
          driver_us: 500
        })
        |> Profiler.record_frame(%{
          render_us: 5000,
          reconcile_us: 5000,
          layout_us: 7000,
          encode_us: 500,
          driver_us: 500
        })

      summary = Profiler.summary(prof)
      assert summary.count == 3
      assert summary.over_budget_8ms == 2
      assert summary.over_budget_16ms == 1
      assert summary.max_ms >= 18.0

      # Ring buffer capacity enforcement
      capped =
        Enum.reduce(1..8, Profiler.new(5), fn i, acc ->
          Profiler.record_frame(acc, %{render_us: i * 100})
        end)

      assert Profiler.summary(capped).count == 5
    end
  end

  describe "Vitro.PubSub and Vitro.Store" do
    test "PubSub delivers messages and cleans up on process exit; Store persists across DETS restarts" do
      pubsub = :"pubsub_test_#{System.unique_integer([:positive])}"
      {:ok, _} = start_supervised({PubSub, name: pubsub})

      assert :ok = PubSub.subscribe(pubsub, :updates)
      assert :ok = PubSub.broadcast(pubsub, :updates, {:hello, 1})
      assert_receive {:hello, 1}

      parent = self()

      sub =
        spawn(fn ->
          :ok = PubSub.subscribe(pubsub, :updates)
          send(parent, {:subscribed, self()})

          receive do
            :quit -> :ok
          end
        end)

      assert_receive {:subscribed, ^sub}
      ref = Process.monitor(sub)
      send(sub, :quit)
      assert_receive {:DOWN, ^ref, :process, ^sub, :normal}

      assert :ok = PubSub.unsubscribe(pubsub, :updates)
      assert :ok = PubSub.broadcast(pubsub, :updates, {:hello, 2})
      refute_receive {:hello, 2}

      # Store ETS + DETS persistence + PubSub broadcast
      dets_path =
        Path.join(System.tmp_dir!(), "vitro_store_#{System.unique_integer([:positive])}.dets")

      on_exit(fn ->
        File.rm(dets_path)
      end)

      store_name = :"store_test_#{System.unique_integer([:positive])}"
      {:ok, store_pid} = Store.start_link(name: store_name, path: dets_path, pubsub: pubsub)

      assert :ok = PubSub.subscribe(pubsub, :store)
      assert :ok = Store.put(store_name, :theme, :dark)
      assert_receive {:store_changed, :theme, :dark}
      assert :ok = Store.put(store_name, :count, 42)
      assert_receive {:store_changed, :count, 42}
      assert Store.get(store_name, :theme) == :dark
      assert Store.get(store_name, :missing, :fallback) == :fallback
      assert Store.all(store_name) == %{theme: :dark, count: 42}
      assert :ok = Store.sync(store_name)
      GenServer.stop(store_pid)

      # Restart Store pointing at same DETS file -> reloads automatically
      {:ok, store_pid2} = Store.start_link(name: store_name, path: dets_path)
      assert Store.get(store_name, :theme) == :dark
      assert Store.get(store_name, :count) == 42
      assert :ok = Store.delete(store_name, :count)
      assert Store.get(store_name, :count) == nil
      GenServer.stop(store_pid2)
    end
  end

  describe "Vitro.Async" do
    test "runs supervised tasks, suppresses stale tokens, isolates crashes, and supports cancel" do
      {:ok, async} = start_supervised(Async)

      # Race condition test: slow t1 followed immediately by fast t2 on same key
      {:ok, t1} =
        Async.run(async, :search, self(), fn ->
          Process.sleep(80)
          :stale_result
        end)

      {:ok, t2} =
        Async.run(async, :search, self(), fn ->
          :fresh_result
        end)

      assert_receive {:vitro_async, :search, ^t2, {:ok, :fresh_result}}, 1_000
      refute_receive {:vitro_async, :search, ^t1, _}, 150

      # Crash isolation
      {:ok, t_crash} = Async.run(async, :boom, self(), fn -> raise "task error" end)
      assert_receive {:vitro_async, :boom, ^t_crash, {:error, _reason}}, 1_000
      assert Process.alive?(async)

      # Cancel suppresses result
      {:ok, t_cancel} =
        Async.run(async, :cancellable, self(), fn ->
          Process.sleep(80)
          :should_not_arrive
        end)

      assert :ok = Async.cancel(async, :cancellable)
      refute_receive {:vitro_async, :cancellable, ^t_cancel, _}, 150
    end
  end

  describe "Vitro.Accessibility" do
    test "computes exact WCAG 2.1 contrast ratio, extracts semantic tree, and audits warnings" do
      black = {:rgba, 0, 0, 0, 255}
      white = {:rgba, 255, 255, 255, 255}
      gray = {:rgba, 150, 150, 150, 255}

      assert_in_delta Accessibility.contrast_ratio(black, white), 21.0, 1.0e-3
      assert_in_delta Accessibility.contrast_ratio(white, white), 1.0, 1.0e-6
      assert Accessibility.wcag_aa?(black, white)
      refute Accessibility.wcag_aa?(gray, white)

      # Mid-gray with ratio ~3.5 passes large_text AA (>= 3.0) but fails normal AA (>= 4.5)
      mid_gray = {:rgba, 130, 130, 130, 255}
      refute Accessibility.wcag_aa?(mid_gray, white)
      assert Accessibility.wcag_aa?(mid_gray, white, large_text: true)

      tree =
        Node.window([title: "A11y"], [
          Node.text_input(value: "", placeholder: ""),
          Node.view(on_click: :tap),
          Node.text("Low contrast", color: gray, background_color: white)
        ])

      a11y_tree = Accessibility.extract_tree(tree)
      assert a11y_tree.role == :window
      assert Enum.map(a11y_tree.children, & &1.role) == [:textbox, :button, :text]

      {rstate, _, _, _} = Reconciler.reconcile(Reconciler.new(), tree)
      assert Accessibility.extract_tree(rstate).role == :window

      warnings = Accessibility.audit(tree)
      warning_types = Enum.map(warnings, & &1.type)
      assert :missing_label in warning_types
      assert :low_contrast in warning_types
    end
  end
end
