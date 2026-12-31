defmodule Vitro.VisualAndPerfOptTest do
  use ExUnit.Case, async: false

  alias Vitro.Driver.MacOS.NIF
  alias Vitro.Driver.Memory
  alias Vitro.Layout
  alias Vitro.Node
  alias Vitro.Primitive
  alias Vitro.Protocol
  alias Vitro.Reconciler
  alias Vitro.Runtime
  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.MonospaceMeasurer

  defmodule CountingRenderComponent do
    use Vitro.Component

    @impl true
    def init(props) do
      %{counter: props.counter, label: Map.get(props, :label, "Memo")}
    end

    @impl true
    def render(state, _props) do
      :atomics.add(state.counter, 1, 1)
      Node.text(state.label, key: :comp_txt)
    end

    @impl true
    def handle_info({:set_label, label}, state) do
      %{state | label: label}
    end

    def handle_info(_msg, state), do: state
  end

  defmodule MemoHostApp do
    use Vitro.App

    @impl true
    def init(opts), do: %{counter: Keyword.fetch!(opts, :counter), version: 1}

    @impl true
    def render(state) do
      Node.window([title: "Memo Host"], [
        Node.text("Parent v#{state.version}", key: :parent_txt),
        Node.component(CountingRenderComponent, :memo_comp, %{
          counter: state.counter,
          label: "Static"
        })
      ])
    end

    @impl true
    def handle_info(:bump_parent, state), do: %{state | version: state.version + 1}
    def handle_info(_msg, state), do: state
  end

  defmodule CountingBatchMeasurer do
    @behaviour Vitro.TextMetrics.Measurer

    @impl true
    def measure_batch(queries) do
      if pid = :persistent_term.get({__MODULE__, :listener}, nil) do
        send(pid, {:measure_batch_called, length(queries)})
      end

      MonospaceMeasurer.measure_batch(queries)
    end
  end

  describe "new visual props in Primitive, Protocol, and C NIF" do
    test "categorizes all 9 new visual props and round-trips through Protocol + C NIF validate_batch/1" do
      new_props = [
        :vibrancy,
        :symbol,
        :symbol_color,
        :background_gradient,
        :tabular_nums,
        :letter_spacing,
        :text_overflow,
        :focus_ring_color,
        :animate_ms
      ]

      for prop <- new_props do
        assert Primitive.prop_category(prop) == :visual
      end

      ops = [
        {:create_node, 1, :window},
        {:create_node, 2, :view},
        {:create_node, 3, :image},
        {:create_node, 4, :text},
        {:create_node, 5, :text_input},
        {:update_props, 2,
         %{
           vibrancy: "sidebar",
           background_gradient: "linear:90:#38BDF8FF,#6366F1FF",
           animate_ms: 150
         }},
        {:update_props, 3, %{symbol: "sparkles", symbol_color: {:rgba, 56, 189, 248, 255}}},
        {:update_props, 4,
         %{
           content: "123.45",
           tabular_nums: true,
           letter_spacing: 0.5,
           text_overflow: "ellipsis"
         }},
        {:update_props, 5, %{focus_ring_color: {:rgba, 99, 102, 241, 255}}},
        {:commit_batch, 1}
      ]

      bin = Protocol.encode_batch!(ops)
      assert {:ok, decoded} = Protocol.decode_batch(bin)
      assert length(decoded) == length(ops)

      if NIF.loaded?() do
        assert :ok = NIF.validate_batch(bin)
      end
    end
  end

  describe "ComponentServer render memoization" do
    test "skips Component.render/2 when props and component state are unchanged" do
      counter = :atomics.new(1, signed: false)
      {:ok, driver} = start_supervised(Memory)

      {:ok, rt} =
        start_supervised({
          Runtime,
          app: MemoHostApp, app_opts: [counter: counter], driver: driver
        })

      assert :atomics.get(counter, 1) == 1

      # Re-render parent app with unchanged component props & state -> ComponentServer.render memoized!
      for _ <- 1..5 do
        :ok = Runtime.send_app_message(rt, :bump_parent)
      end

      assert Runtime.app_state(rt).version == 6
      assert :atomics.get(counter, 1) == 1

      # Changing component state invalidates memoized render
      {:ok, comp_pid} = Runtime.component_pid(rt, :memo_comp)
      send(comp_pid, {:set_label, "Updated"})
      _ = Vitro.Runtime.ComponentServer.get_state(comp_pid)
      _ = Runtime.render_count(rt)
      assert :atomics.get(counter, 1) == 2
    end
  end

  describe "Single-batch TextMetrics pre-warming in Vitro.Layout" do
    test "measures 50 :text nodes in at most 1 measure_batch/1 call per frame" do
      :persistent_term.put({CountingBatchMeasurer, :listener}, self())

      on_exit(fn ->
        :persistent_term.erase({CountingBatchMeasurer, :listener})
      end)

      tree =
        Node.window([align: :start, width: 800, height: 2000], [
          for i <- 1..50 do
            Node.text("Prewarm item #{i}", key: {:t, i})
          end
        ])

      {rstate, _ops, dirty, _events} = Reconciler.reconcile(Reconciler.new(), tree)

      # 1) Direct measurer path
      {_lstate, _changed} =
        Layout.compute(Layout.new(), rstate.nodes, rstate.root_id,
          viewport: {800.0, 2000.0},
          dirty_ids: dirty,
          measurer: CountingBatchMeasurer
        )

      assert_receive {:measure_batch_called, 50}
      refute_receive {:measure_batch_called, _}

      # 2) Cache-backed path on cold start
      cache_name = :"prewarm_cache_#{System.unique_integer([:positive])}"
      {:ok, _} = start_supervised({Cache, name: cache_name, measurer: CountingBatchMeasurer})

      {_lstate2, _changed2} =
        Layout.compute(Layout.new(), rstate.nodes, rstate.root_id,
          viewport: {800.0, 2000.0},
          dirty_ids: dirty,
          text_cache: cache_name
        )

      assert_receive {:measure_batch_called, 50}
      refute_receive {:measure_batch_called, _}
    end
  end
end
