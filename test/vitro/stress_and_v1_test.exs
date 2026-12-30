defmodule Vitro.StressAndV1Test do
  use ExUnit.Case, async: false

  alias Vitro.Driver.Memory
  alias Vitro.Layout
  alias Vitro.Node
  alias Vitro.Protocol
  alias Vitro.Reconciler
  alias Vitro.Runtime
  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.Query

  defmodule CrashableComponent do
    use Vitro.Component

    @impl true
    def init(props) do
      if pid = props[:notify_pid], do: send(pid, {:restarted, props[:id], self()})
      %{value: Map.get(props, :initial, 0)}
    end

    @impl true
    def render(state, props) do
      Node.view([key: {:box, props[:id]}], [
        Node.text("Val #{state.value}", key: {:val, props[:id]})
      ])
    end
  end

  defmodule CrashHostApp do
    use Vitro.App

    @impl true
    def init(opts), do: %{notify_pid: Keyword.fetch!(opts, :notify_pid)}

    @impl true
    def render(state) do
      Node.window([title: "Crash Stress"], [
        Node.component(CrashableComponent, :resilient, %{
          id: :resilient,
          initial: 7,
          notify_pid: state.notify_pid
        })
      ])
    end
  end

  describe "v1.0 stress & reliability audit" do
    test "500 rapid mount -> mutate -> reconcile -> layout -> encode -> apply_batch -> destroy cycles" do
      {:ok, driver} = start_supervised(Memory)

      rstate = Reconciler.new()
      lstate = Layout.new()

      {final_r, _final_l} =
        Enum.reduce(1..500, {rstate, lstate}, fn i, {rs, ls} ->
          tree =
            Node.window([title: "Cycle #{i}", width: 800, height: 600], [
              Node.view([key: :panel, padding: 10], [
                Node.text("Iteration #{i}", key: :label),
                if(rem(i, 2) == 0, do: Node.view(key: :extra, height: 20), else: nil)
              ])
            ])

          {rs, ops, dirty, _events} = Reconciler.reconcile(rs, tree)

          {ls, changed} =
            Layout.compute(ls, rs.nodes, rs.root_id, viewport: {800.0, 600.0}, dirty_ids: dirty)

          {batch_id, rs} = Reconciler.next_batch_id(rs)
          all_ops = ops ++ Layout.to_frame_ops(changed) ++ [{:commit_batch, batch_id}]
          {:ok, iodata} = Protocol.encode_batch(all_ops)
          assert :ok = Memory.apply_batch(driver, iodata)
          {rs, ls}
        end)

      assert length(Memory.batch_history(driver)) == 500
      assert Memory.node_count(driver) == map_size(final_r.nodes)
      assert Memory.node_count(driver) in [3, 4]
    end

    test "25 repeated ComponentServer crash-and-recover cycles leak zero processes" do
      {:ok, driver} = start_supervised(Memory)

      {:ok, runtime} =
        start_supervised({
          Runtime,
          app: CrashHostApp, app_opts: [notify_pid: self()], driver: driver
        })

      assert_receive {:restarted, :resilient, initial_pid}, 1_000
      _ = Runtime.render_count(runtime)
      base_proc_count = length(Process.list())

      last_pid =
        Enum.reduce(1..25, initial_pid, fn _cycle, pid ->
          Process.exit(pid, :kill)
          assert_receive {:restarted, :resilient, new_pid}, 1_000
          assert new_pid != pid
          _ = Runtime.render_count(runtime)
          assert {:ok, ^new_pid} = Runtime.component_pid(runtime, :resilient)
          new_pid
        end)

      assert Process.alive?(runtime)
      assert Process.alive?(last_pid)
      final_proc_count = length(Process.list())

      # Allow tiny variance from unrelated test/VM background processes, zero growth from 25 crashes
      assert abs(final_proc_count - base_proc_count) <= 5
    end

    test "5,000 unique TextMetrics.Cache queries stay bounded at max_entries: 256 and clean up ETS on exit" do
      ets_count_before = length(:ets.all())
      cache_name = :"stress_cache_#{System.unique_integer([:positive])}"
      {:ok, cache_pid} = Cache.start_link(name: cache_name, max_entries: 256)

      for chunk <- Enum.chunk_every(1..5_000, 100) do
        queries = Enum.map(chunk, &Query.new(text: "stress query #{&1}"))
        results = Cache.measure_batch(cache_name, queries)
        assert length(results) == 100
      end

      assert Cache.stats(cache_name).size <= 256
      GenServer.stop(cache_pid)
      assert :ets.whereis(cache_name) == :undefined
      assert length(:ets.all()) <= ets_count_before
    end
  end

  describe "Phase 8 v1.0 documentation completeness" do
    test "all v1.0 spec and guide documents exist and are non-empty" do
      root = Path.expand("../..", __DIR__)

      for rel <- [
            "docs/spec/c_abi_v1.md",
            "docs/architecture.md",
            "docs/guides/getting_started.md",
            "docs/guides/components_and_otp.md",
            "docs/guides/writing_a_driver.md",
            "docs/guides/packaging_and_mobile.md",
            "README.md",
            "ROADMAP.md"
          ] do
        path = Path.join(root, rel)
        assert File.regular?(path), "expected #{rel} to exist"
        assert byte_size(File.read!(path)) > 100
      end
    end
  end
end
